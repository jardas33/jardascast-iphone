(function(){
  // Sites that switch episodes without loading a new page: the highlighted entry in the episode list.
  function epText(t){ return /^(?:ep(?:isode)?\.?\s*)?(\d{1,4})(?!\d)(?:\s*[-:·|]?\s*(?:episode|ep)\.?\s*\d{1,4})?/i.exec(t); }
  function inEpList(el){
    var par = el.parentElement;
    for (var up = 0; up < 3 && par; up++) {
      var sib = 0;
      for (var c = par.firstElementChild; c && sib < 3; c = c.nextElementSibling)
        if (c !== el && !c.contains(el) && epText((c.textContent || '').trim())) sib++;
      if (sib >= 3) return true;
      par = par.parentElement;
    }
    return false;
  }
  function activeEp(){
    var els = document.querySelectorAll('[class*="active"],[class*="current"],[class*="selected"],[class*="playing"],[aria-current="true"],[aria-current="page"],[aria-selected="true"]');
    for (var i = 0; i < els.length && i < 600; i++) {
      var t = (els[i].textContent || '').trim().replace(/\s+/g, ' ');
      if (!t || t.length > 40) continue;
      var m = epText(t);
      if (m && inEpList(els[i])) return parseInt(m[1], 10);
    }
    return 0;
  }
  // The clickable entry for episode N in such a list (buttons and items without a link).
  function epElement(n){
    var els = document.querySelectorAll('[data-number],[data-ep],[data-episode],[data-num],a,button,li,[role=button],div,span');
    var best = null;
    for (var i = 0; i < els.length && i < 5000; i++) {
      var el = els[i];
      var dn = el.getAttribute('data-number') || el.getAttribute('data-ep') || el.getAttribute('data-episode') || el.getAttribute('data-num');
      var t = (el.textContent || '').trim().replace(/\s+/g, ' ');
      var m = t.length <= 40 ? epText(t) : null;
      if ((dn && parseInt(dn, 10) === n) || (m && parseInt(m[1], 10) === n && el.childElementCount <= 4)) {
        if (!inEpList(el) && !dn) continue;
        best = el; // keep going: the outermost list item comes first, a later inner match is the same entry
        if (/^(A|BUTTON|LI)$/.test(el.tagName) || el.getAttribute('role') === 'button' || dn) return el;
      }
    }
    return best;
  }

  var el = epElement(__N__); if (!el) return '';
  try { el.scrollIntoView({block:'center'}); } catch(e) {}
  var a = el.tagName === 'A' ? el : (el.querySelector('a,button,[role=button]') || el);
  try { a.click(); } catch(e) { return ''; }
  return 'ok';
})()
