(function(){
  if (window.__lumaAb) return; window.__lumaAb = true;
  try {
    var fake = { closed:false, focus:function(){}, blur:function(){}, close:function(){ this.closed = true; },
                 postMessage:function(){}, location:{ href:'', replace:function(){}, assign:function(){} },
                 document:{ write:function(){}, writeln:function(){}, close:function(){}, open:function(){} } };
    var realOpen = window.open;
    window.open = function(u){ try { LumaBridge.onPopup(String(u||''), !!(window.event && window.event.isTrusted)); } catch(e){} return fake; };
  } catch(e){}
  var css = 'ins.adsbygoogle,[id^="google_ads_"],[id^="div-gpt-ad"],iframe[id^="google_ads_iframe"],iframe[src*="googlesyndication"],iframe[src*="doubleclick"],'
    + '[data-ad-slot],[data-ad-client],[data-google-query-id],div[id^="taboola"],.OUTBRAIN,.adsbygoogle,.adsbox,.ad-banner,.ad-container,.ad-wrapper,.ad-slot,'
    + '[id^="ad-slot"],[class^="ad-slot"],.banner-ads,#banner-ad,.sponsored-ads,[id*="ScriptRoot"],[class*="sticky-ad"],[id*="sticky-ad"],'
    + 'div[id^="pop"][style*="z-index: 2147483647"],a[href*="/aff_c?"],iframe[src*="/ads/"],iframe[data-src*="/ads/"]'
    + '{display:none !important;visibility:hidden !important;height:0 !important;min-height:0 !important;}';
  function addCss(){ try { var s = document.createElement('style'); s.textContent = css; (document.head||document.documentElement).appendChild(s); } catch(e){} }
  addCss();
  // Sites' own "Get premium / disable your ad blocker / install our app" pop-ups: press THEIR close button.
  var PROMO = /get premium|go premium|upgrade to premium|premium now|remove ads|subscribe now|disable (your )?ad ?block|turn off (your )?ad ?block|whitelist|allow notifications|install (our|the) app|download (our|the) app|join (us on |our )?(telegram|discord)/i;
  var CLOSE = /^(close|×|✕|✖|x|no thanks|not now|maybe later|dismiss|skip|later|continue to site)$/i;
  function closeIn(el){
    var c = el.querySelectorAll('button,a,span,div,i,[role=button]');
    for (var j=0;j<c.length && j<200;j++){
      var t = (c[j].innerText||'').trim(), meta = ((c[j].getAttribute('aria-label')||'') + ' ' + (c[j].getAttribute('title')||'') + ' ' + (typeof c[j].className === 'string' ? c[j].className : '')).toLowerCase();
      if (CLOSE.test(t) || (t.length <= 1 && /close|dismiss/.test(meta))) return c[j];
    }
    return null;
  }
  function promos(){
    if (window.top !== window) return;
    try {
      var vw = innerWidth, vh = innerHeight;
      var cand = document.body ? document.body.querySelectorAll('div,section,aside,dialog') : [];
      for (var i=0;i<cand.length && i<4000;i++){
        var el = cand[i]; if (el.__lumaPromo) continue;
        var st = getComputedStyle(el);
        if (st.position !== 'fixed' && st.position !== 'absolute' && el.tagName !== 'DIALOG') continue;
        var r = el.getBoundingClientRect();
        if (r.width < vw*0.5 || r.height < vh*0.2 || st.display === 'none' || st.visibility === 'hidden') continue;
        var txt = (el.innerText||'').slice(0, 600);
        if (!PROMO.test(txt) || el.querySelector('video')) continue;
        var b = closeIn(el);
        if (b) { el.__lumaPromo = true; try { b.click(); } catch(e){} }
      }
    } catch(e){}
  }
  // Leftover ad boxes the lists can't catch (self-hosted or same-site banners):
  //  - anything labelled "Ad", "Advertisement", "Sponsored", "Ads served by …";
  //  - "please use an ad blocker / install uBlock" boxes;
  //  - sticky strips glued to the top or bottom edge that hold an ad.
  var ADLABEL = /^(ad|ads|advert|advertisement|advertisements|sponsored|sponsored links?|ads? (served|by) .{1,30}|ad choices|adchoices|publicit[eé]|anzeige|werbung|publicidad)$/i;
  var NAG = /ublock|adblock|ad blocker|ad-blocker|brave browser|using an ad ?block/i;
  function safeToHide(el){
    if (!el || el === document.body || el === document.documentElement) return false;
    if (el.querySelector('video,input,textarea,select,form')) return false;
    var r = el.getBoundingClientRect();
    return r.height < innerHeight * 0.5 && r.height < 700;
  }
  function hide(el){ el.__lumaHid = true; el.style.setProperty('display', 'none', 'important'); }
  function boxOf(el){
    // climb to the ad's frame: stop before something that also holds real page content
    var b = el;
    for (var k = 0; k < 4 && b.parentElement && b.parentElement !== document.body; k++) {
      var up = b.parentElement;
      if (!safeToHide(up) || (up.innerText || '').length > 400 || up.querySelectorAll('a[href]').length > 6) break;
      b = up;
    }
    return b;
  }
  function leftovers(){
    if (!document.body) return;
    var vh = innerHeight, vw = innerWidth;
    var all = document.body.querySelectorAll('div,span,p,small,a,aside,section,iframe,ins');
    for (var i = 0; i < all.length && i < 6000; i++){
      var el = all[i]; if (el.__lumaHid || el.__lumaSeen) continue;
      var tag = el.tagName;
      if (tag !== 'IFRAME' && el.childElementCount <= 2) {
        var own = (el.innerText || '').trim();
        if (own.length && own.length < 40 && ADLABEL.test(own.replace(/[\s·•|×✕]+$/, ''))) {
          var b = boxOf(el); if (safeToHide(b)) { hide(b); continue; }
        }
      }
      var st = getComputedStyle(el);
      if (st.position === 'fixed' || st.position === 'sticky') {
        var r = el.getBoundingClientRect();
        var edge = r.bottom >= vh - 4 || r.top <= 4;
        if (edge && r.height > 20 && r.height < vh * 0.35 && r.width > vw * 0.5 && safeToHide(el)) {
          var t = (el.innerText || '').slice(0, 300);
          var ad = /\b(ad|ads|sponsored|advertisement|shop now)\b|ads served by/i.test(t)
                || el.querySelector('iframe:not([src*="player"]):not([src*="embed"]),a[href*="tag="][href*="amazon."],a[href*="/aff"],a[href*="utm_medium=display"]');
          if (ad && !el.querySelector('nav,[role=navigation]')) { hide(el); continue; }
        }
      }
      if ((tag === 'DIV' || tag === 'SECTION' || tag === 'ASIDE') && el.childElementCount <= 12) {
        var tx = (el.innerText || '');
        if (tx.length > 20 && tx.length < 400 && NAG.test(tx) && !el.querySelector('video,iframe') && safeToHide(el)) {
          // hide the smallest box that holds the whole message
          var inner = el.querySelector('div,section,aside');
          if (!inner || !NAG.test(inner.innerText || '')) { hide(el); continue; }
        }
      }
    }
  }
  function sweep(){
    try { leftovers(); } catch(e){}
    promos();
    try {
      var vw = innerWidth, vh = innerHeight;
      var all = document.body ? document.body.querySelectorAll('div,a,span,iframe') : [];
      for (var i=0;i<all.length;i++){
        var el = all[i]; var st = getComputedStyle(el);
        if (st.position !== 'fixed' && st.position !== 'absolute') continue;
        var z = parseInt(st.zIndex) || 0; if (z < 1000) continue;
        var r = el.getBoundingClientRect();
        if (r.width < vw*0.6 || r.height < vh*0.6) continue;
        if (el.querySelector('video,input,button,form,img[src*="captcha"]')) continue;
        var txt = (el.innerText||'').trim();
        var clear = parseFloat(st.opacity) < 0.1 || st.backgroundColor === 'rgba(0, 0, 0, 0)' || st.backgroundColor === 'transparent';
        if (txt.length < 3 && clear) el.remove();
        else if (el.tagName === 'IFRAME' && !/player|embed|video|stream/i.test(el.src||'')) el.remove();
      }
    } catch(e){}
  }
  sweep(); var n = 0; var t = setInterval(function(){ sweep(); if (++n > 20) clearInterval(t); }, 1500);
  try { new MutationObserver(function(){ clearTimeout(window.__lumaSw); window.__lumaSw = setTimeout(sweep, 400); })
        .observe(document.documentElement, {childList:true, subtree:true}); } catch(e){}
  document.addEventListener('DOMContentLoaded', addCss);
})();
