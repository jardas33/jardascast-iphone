(function(){
  if (window.__lumaInjected) { window.__lumaScan && window.__lumaScan(); return; }
  window.__lumaInjected = true;
  var seen = {};
  // hint: '' (guess from the address), 'hls', 'dash' or 'video' (the server said so).
  function report(src, poster, hint){
    if (!src || typeof src !== 'string' || src.indexOf('blob:') === 0 || src.indexOf('data:') === 0) return;
    try { src = new URL(src, location.href).href; } catch(e) { return; }
    if (src.indexOf('http') !== 0 || seen[src]) return; seen[src] = 1;
    var t = ''; try { t = (window.top.document.title) || document.title || ''; } catch(e) { t = document.title || ''; }
    try { LumaBridge.onMedia(src, t, poster || '', location.href, hint || ''); } catch(e) {}
  }
  window.__lumaReport = report;
  var sniffs = 0;
  var MEDIA = /\.(m3u8|mpd|mp4|m4v|webm|mkv|mov|flv|ogv|mp3|m4a)(?:[?#]|$)/i;
  // 1. Watch the page's own network calls: catches playlists hidden behind odd addresses
  //    (no extension, ".txt", ".jpg", API endpoints) by looking at what actually comes back.
  function sniffText(url, txt){
    if (!txt) return;
    var head = txt.slice(0, 400).replace(/^\uFEFF/, '').trim();
    if (head.indexOf('#EXTM3U') === 0) {
      // Masters first; a per-quality list only if the page never fetched a master.
      if (txt.indexOf('#EXT-X-STREAM-INF') >= 0) { window.__lumaMaster = 1; report(url, '', 'hls'); }
      else setTimeout(function(){ if (!window.__lumaMaster) report(url, '', 'hls'); }, 1500);
    } else if (/^<\?xml[^>]*>\s*<MPD|^<MPD/i.test(head)) report(url, '', 'dash');
    else if (head.charAt(0) === '{' || head.charAt(0) === '[') {
      // Many anime players get the intro's exact time with the video: {"intro":{"start":31,"end":121}}
      try {
        var body = txt.slice(0, 300000);
        var im = /"(?:intro|opening|op)"\s*:\s*\{[^{}]*?"start"\s*:\s*"?(\d+(?:\.\d+)?)"?[^{}]*?"end"\s*:\s*"?(\d+(?:\.\d+)?)"?/i.exec(body)
              || /"startTime"\s*:\s*(\d+(?:\.\d+)?)\s*,\s*"endTime"\s*:\s*(\d+(?:\.\d+)?)[^{}]*\}\s*,\s*"skipType"\s*:\s*"op"/i.exec(body);
        if (im && +im[2] > +im[1] && +im[2] - +im[1] >= 10 && +im[2] < 900) LumaBridge.onIntro(+im[1], +im[2]);
        var om = /"(?:outro|ending|ed)"\s*:\s*\{[^{}]*?"start"\s*:\s*"?(\d+(?:\.\d+)?)"?/i.exec(body)
              || /"startTime"\s*:\s*(\d+(?:\.\d+)?)\s*,\s*"endTime"\s*:\s*(?:\d+(?:\.\d+)?)[^{}]*\}\s*,\s*"skipType"\s*:\s*"ed"/i.exec(body);
        if (om && +om[1] > 300) LumaBridge.onOutro(+om[1]);
      } catch(e) {}
      // JSON APIs that hand the player its sources: {"file":"…m3u8"} / {"sources":[{"src":…}]}
      var re = /"(?:file|src|url|source|hls|dash|playlist|stream|video_url|videoUrl|mp4|m3u8)"\s*:\s*"((?:https?:)?(?:\\?\/){2}[^"]+?)"/g, m, n = 0;
      while ((m = re.exec(txt.slice(0, 200000))) && n++ < 20) {
        var u = m[1].replace(/\\\//g, '/');
        if (MEDIA.test(u)) report(u, '', '');
      }
    }
  }
  function typeHint(ct){
    ct = (ct || '').toLowerCase();
    if (ct.indexOf('mpegurl') >= 0) return 'hls';
    if (ct.indexOf('dash+xml') >= 0) return 'dash';
    return '';
  }
  try {
    var of = window.fetch;
    if (of) window.fetch = function(input, init){
      var p = of.apply(this, arguments);
      try {
        var url = typeof input === 'string' ? input : (input && input.url) || String(input);
        p.then(function(r){
          try {
            var ct = r.headers.get('content-type') || '', len = parseInt(r.headers.get('content-length') || '0', 10);
            var h = typeHint(ct);
            if (h) { report(r.url || url, '', h); return; }
            if (/^(video|audio)\//i.test(ct) && !/\.(ts|m4s|aac)(\?|$)/i.test(url)) return; // segments; full files show up in <video>
            if (sniffs > 400) return;
            // Playlists are small: read small text/JSON answers, and tiny "binary" ones (disguised playlists).
            var small = /text|json|xml|javascript/i.test(ct) ? (len < 400000) : (len > 0 && len < 60000);
            if (small && sniffs++ < 400)
              r.clone().text().then(function(t){ sniffText(r.url || url, t); }).catch(function(){});
          } catch(e) {}
        }).catch(function(){});
      } catch(e) {}
      return p;
    };
  } catch(e) {}
  try {
    var oo = XMLHttpRequest.prototype.open, os = XMLHttpRequest.prototype.send;
    XMLHttpRequest.prototype.open = function(m, u){ this.__lumaUrl = u; return oo.apply(this, arguments); };
    XMLHttpRequest.prototype.send = function(){
      var x = this;
      try { x.addEventListener('load', function(){
        try {
          var url = x.responseURL || x.__lumaUrl, h = typeHint(x.getResponseHeader('content-type'));
          if (h) { report(url, '', h); return; }
          if ((x.responseType === '' || x.responseType === 'text') && sniffs++ < 400 && (x.responseText || '').length < 400000) sniffText(url, x.responseText);
          else if (x.responseType === 'json' && x.response) sniffText(url, JSON.stringify(x.response));
        } catch(e) {}
      }); } catch(e) {}
      return os.apply(this, arguments);
    };
  } catch(e) {}
  // 2. Ask the common web players what they are playing.
  function players(){
    try { if (window.jwplayer) { var j = jwplayer(); var it = j && j.getPlaylistItem && j.getPlaylistItem();
      if (it) { report(it.file, it.image); (it.sources || []).forEach(function(s){ report(s.file, it.image); }); } } } catch(e) {}
    try { if (window.videojs && videojs.getPlayers) { var ps = videojs.getPlayers();
      for (var k in ps) { var v = ps[k]; if (v && v.currentSrc) report(v.currentSrc(), v.poster && v.poster()); } } } catch(e) {}
  }
  // 3. Addresses written into the page itself (player setup scripts, data-* attributes).
  var scannedScripts = 0;
  function pageText(){
    try {
      var ss = document.scripts, re = /((?:https?:)?\/\/[^\s"'<>\\]+?\.(?:m3u8|mpd|mp4)(?:\?[^\s"'<>\\]*)?)["'\\]/gi;
      for (; scannedScripts < ss.length && scannedScripts < 200; scannedScripts++) {
        var tx = ss[scannedScripts].text; if (!tx || tx.length > 300000) continue;
        var m, n = 0; while ((m = re.exec(tx)) && n++ < 20) report(m[1].replace(/\\\//g, '/'), '');
      }
      var ds = document.querySelectorAll('[data-src],[data-video],[data-file],[data-url],[data-hls],[data-stream],[data-video-src]');
      for (var i = 0; i < ds.length && i < 300; i++) {
        var at = ds[i].attributes;
        for (var a = 0; a < at.length; a++) if (at[a].name.indexOf('data-') === 0 && MEDIA.test(at[a].value)) report(at[a].value, '');
      }
    } catch(e) {}
  }
  // Ads, hover previews and looping background clips: still listed, but tucked away.
  var ADWORD = /(^|[\s_-])(ad|ads|adv|advert|advertisement|adbox|adslot|sponsor|sponsored|preroll|midroll|vast|vpaid|ima-ad|jw-ads|vjs-ad-playing|outstream)([\s_-]|$)/i;
  function junkOf(v){
    try {
      // walk up from the video: an ad word before we reach the page's player box means it's an ad
      var e = v, k = 0;
      while (e && e !== document.body && k++ < 8) {
        var name = (e.id || '') + ' ' + (typeof e.className === 'string' ? e.className : '') + ' ' + (e.getAttribute('aria-label') || '');
        // the page's own player box (it gets "ad playing" flags during ads, but its own video is the real one)
        if (e !== v && /(^|[\s_-])(player|video-js|jwplayer|plyr|art-video-player)([\s_-]|$)/i.test(name)) break;
        if (ADWORD.test(name)) return 'ad';
        e = e.parentElement;
      }
      if (v.loop && v.muted && !v.controls && v.tagName === 'VIDEO') return 'deco';
      var r = v.getBoundingClientRect();
      if (r.width > 0 && r.height > 0 && r.width < 160 && r.height < 100 && window.top === window) return 'tiny';
    } catch(e) {}
    return '';
  }
  function scan(){
    var els = document.querySelectorAll('video, audio');
    for (var i=0;i<els.length;i++){
      var v = els[i];
      var jk = junkOf(v);
      report(v.currentSrc || v.src, v.poster, jk);
      var s = v.querySelectorAll('source');
      for (var j=0;j<s.length;j++) report(s[j].src, v.poster, (/mpegurl/i.test(s[j].type) ? 'hls' : /dash/i.test(s[j].type) ? 'dash' : '') + (jk ? ',' + jk : ''));
      if (!v.__lumaHook) {
        v.__lumaHook = true;
        v.addEventListener('play', function(e){ report(e.target.currentSrc || e.target.src, e.target.poster); players(); try { LumaBridge.onPlay(); } catch(x) {} });
        v.addEventListener('loadedmetadata', function(e){ var t = e.target; report(t.currentSrc || t.src, t.poster); try { LumaBridge.onDuration(t.currentSrc || t.src, t.duration); } catch(x) {} });
      }
    }
    players();
    pageText();
  }
  // iOS: the browser can't show us its network requests, so read the page's own resource list.
  var SUB = /\.(vtt|srt|ass|ssa)(?:[?#]|$)/i, SEGSUB = /(seg|segment|chunk|fileSequence)[-_]?\d+|\/\d+\.vtt/i;
  var SKIP = /\.(ts|m4s|aac|key|jpg|jpeg|png|gif|webp|js|css|woff2?|json|html?)(?:[?#]|$)/i;
  function resource(u){
    try {
      if (!u || u.indexOf('http') !== 0) return;
      var path = u.split('#')[0].split('?')[0];
      if (SUB.test(path)) { if (!SEGSUB.test(path)) { try { LumaBridge.onSubtitle(u, location.href); } catch(e) {} } return; }
      if (SKIP.test(path)) return;
      var low = u.toLowerCase();
      if (/\.(m3u8|mpd)$/i.test(path) || /[.%]2?e?m3u8|type=m3u8|format=m3u8|type=hls|format=hls/.test(low)) report(u, '', /mpd/.test(path) ? 'dash' : 'hls');
      else if (/\.(mp4|m4v|webm|mkv|mov|flv|ogv|mp3|m4a)$/i.test(path) || (low.indexOf('videoplayback') >= 0 && low.indexOf('mime=video') >= 0)) report(u, '', '');
    } catch(e) {}
  }
  try {
    (performance.getEntriesByType('resource') || []).forEach(function(e){ resource(e.name); });
    new PerformanceObserver(function(l){ l.getEntries().forEach(function(e){ resource(e.name); }); }).observe({type:'resource', buffered:true});
  } catch(e) {}
  try { if (performance.setResourceTimingBufferSize) performance.setResourceTimingBufferSize(2000); } catch(e) {}
  window.__lumaScan = scan;
  function start(){
    scan();
    try { new MutationObserver(function(){ clearTimeout(window.__lumaVs); window.__lumaVs = setTimeout(scan, 300); })
          .observe(document.documentElement, {childList:true, subtree:true}); } catch(e) {}
    var runs = 0; var iv = setInterval(function(){ scan(); if (++runs > 20) clearInterval(iv); }, 3000);
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', start); else start();
})();
