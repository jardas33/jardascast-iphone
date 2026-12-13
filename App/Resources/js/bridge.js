(function(){
  if (window.LumaBridge && window.LumaBridge.__ios) return;
  function post(o){ try { window.webkit.messageHandlers.luma.postMessage(o); } catch(e) {} }
  var b = {
    __ios: true,
    onMedia: function(src, title, poster, frame, hint){ post({t:'media', src:String(src), title:String(title||''), poster:String(poster||''), frame:String(frame||''), hint:String(hint||'')}); },
    onSubtitle: function(src, frame){ post({t:'sub', src:String(src), frame:String(frame||'')}); },
    onPlay: function(){ post({t:'play'}); },
    onDuration: function(src, d){ post({t:'dur', src:String(src), d:Number(d)}); },
    onPopup: function(u, trusted){ post({t:'popup', url:String(u||''), trusted:!!trusted}); },
    onZap: function(s){ post({t:'zap', sel:String(s||'')}); },
    onIntro: function(a, b){ post({t:'intro', a:Number(a), b:Number(b)}); },
    onOutro: function(a){ post({t:'outro', a:Number(a)}); }
  };
  try { Object.defineProperty(window, 'LumaBridge', {value: b, writable: false, configurable: false}); } catch(e) { window.LumaBridge = b; }
})();
