(function(){
  if (window.__lumaZap) return; window.__lumaZap = true;
  var hl = document.createElement('div');
  hl.style.cssText = 'position:fixed;pointer-events:none;z-index:2147483647;border:3px solid #2BD4B4;background:rgba(43,212,180,.15);transition:all .1s';
  document.documentElement.appendChild(hl);
  function pick(el){
    while (el && el.parentElement && el.parentElement !== document.body) {
      var a = el.getBoundingClientRect(), b = el.parentElement.getBoundingClientRect();
      if (Math.abs(a.width - b.width) < 8 && Math.abs(a.height - b.height) < 8) el = el.parentElement; else break;
    }
    return el;
  }
  function sel(el){
    if (el.id && !/\d{3,}/.test(el.id)) return '#' + CSS.escape(el.id);
    var parts = [];
    for (var n = el; n && n !== document.body && parts.length < 4; n = n.parentElement) {
      var p = n.tagName.toLowerCase();
      var cls = (typeof n.className === 'string' ? n.className : '').trim().split(/\s+/).filter(function(c){ return c && !/\d{3,}/.test(c); }).slice(0, 2);
      if (cls.length) p += '.' + cls.map(CSS.escape).join('.');
      else if (n.parentElement) { var i = 1, s = n; while ((s = s.previousElementSibling)) if (s.tagName === n.tagName) i++; p += ':nth-of-type(' + i + ')'; }
      parts.unshift(p);
      if (n.id && !/\d{3,}/.test(n.id)) { parts[0] = '#' + CSS.escape(n.id); break; }
    }
    return parts.join(' > ');
  }
  function move(e){ var t = e.touches ? e.touches[0] : e; var el = pick(document.elementFromPoint(t.clientX, t.clientY)); if (!el) return;
    var r = el.getBoundingClientRect(); hl.style.left = r.left+'px'; hl.style.top = r.top+'px'; hl.style.width = r.width+'px'; hl.style.height = r.height+'px'; }
  function done(e){
    e.preventDefault(); e.stopPropagation(); e.stopImmediatePropagation();
    var t = e.changedTouches ? e.changedTouches[0] : e;
    var el = pick(document.elementFromPoint(t.clientX, t.clientY));
    cleanup();
    if (!el || el === document.body || el === document.documentElement) return;
    if (el.tagName === 'VIDEO' || (el.querySelector && el.querySelector('video'))) { try { LumaBridge.onZap(''); } catch(x){} return; } // never hide the player
    var s = sel(el); el.style.setProperty('display', 'none', 'important');
    try { LumaBridge.onZap(s); } catch(x){}
  }
  function block(e){ e.preventDefault(); e.stopPropagation(); e.stopImmediatePropagation(); }
  function cleanup(){
    window.__lumaZap = false; hl.remove();
    document.removeEventListener('touchstart', move, true); document.removeEventListener('touchmove', move, true);
    document.removeEventListener('touchend', done, true); document.removeEventListener('click', block, true);
  }
  document.addEventListener('touchstart', move, true); document.addEventListener('touchmove', move, true);
  document.addEventListener('touchend', done, {capture:true, passive:false}); document.addEventListener('click', block, true);
})();
