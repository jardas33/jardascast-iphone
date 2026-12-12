(function(){
  var tries = 0;
  function go(){
    try {
      var vs = document.querySelectorAll('video');
      for (var i = 0; i < vs.length; i++) { var v = vs[i]; v.muted = true; var p = v.play(); if (p && p.catch) p.catch(function(){}); }
      if (tries < 4) {
        var b = document.querySelector('.vjs-big-play-button, .jw-display-icon-display, .jw-icon-display, .plyr__control--overlaid, .ytp-large-play-button, [aria-label="Play"], .play-button, .btn-play, #play-button');
        if (b) b.click();
      }
    } catch(e) {}
    if (++tries < 15) setTimeout(go, 2000);
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', go); else go();
})();
