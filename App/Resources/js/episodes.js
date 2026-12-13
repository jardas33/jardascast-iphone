(function(DIR){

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
  var here = location.href.split('#')[0];
  function abs(h){ try { return new URL(h, here).href.split('#')[0]; } catch(e) { return null; } }
  function norm(u){ return u.replace(/\/index\.(html?|php)$/i, '').replace(/\/$/, ''); }
  function step(a, b){
    a = norm(a); b = norm(b);
    var x = a.split(/(\d+)/), y = b.split(/(\d+)/);
    if (x.length !== y.length) return false;
    var diff = 0;
    for (var i = 0; i < x.length; i++) {
      if (x[i] === y[i]) continue;
      if (i % 2 === 0) return false;
      if (parseInt(y[i], 10) !== parseInt(x[i], 10) + DIR) return false;
      diff++;
    }
    return diff === 1;
  }
  function epNum(t){
    if (!t) return 0;
    var re = /(?:episode|episodio|épisode|capitulo|capítulo|folge|\bep)[\s\-_.:#/]*0*(\d{1,4})(?!\d)/gi, m, n = 0;
    while ((m = re.exec(t))) n = parseInt(m[1], 10);
    if (!n) { // S01E05, 第5話 / 第5集, 5화 / 5회, "?e=5"
      m = /s\d{1,2}[\s._-]?e(\d{1,4})(?!\d)/i.exec(t) || /第\s*(\d{1,4})\s*[話话集回]/.exec(t) ||
          /(\d{1,4})\s*[화회](?![가-힣])/.exec(t) || /[?&](?:e|ep|episode|eps|chapter)=(\d{1,4})(?!\d)/i.exec(t);
      if (m) n = parseInt(m[1], 10);
    }
    return n;
  }
  var NEXTW = /next|nxt|forward|weiter|volgende|prossimo|kế tiếp|sonraki|seterusnya|selanjutnya|下一|pr[oó]ximo|siguiente|suivant|n[aä]chste|seguinte|successivo|次|다음|следующ/;
  var PREVW = /prev|previous|vorige|precedente|trước|önceki|sebelum|上一|anterior|précédent|precedent|vorherige|zurück|前|이전|предыдущ/;
  var want = DIR > 0 ? NEXTW : PREVW, avoid = DIR > 0 ? PREVW : NEXTW;
  var bodyText = '';
  try { bodyText = (document.body.innerText || '').slice(0, 20000); } catch(e) {}
  var watching = /(?:watching|now playing)[^\n]{0,20}?episode\s*(\d{1,4})/i.exec(bodyText);
  var cur = activeEp() || epNum(here) || epNum(document.title) || (watching ? parseInt(watching[1], 10) : 0);
  var best = '', score = 0;
  var as = document.querySelectorAll('a[href]');
  // Episode grids: the closest number past the current one (works even when one is missing).
  var grid = null, gridNum = DIR > 0 ? 1e9 : -1;
  if (cur > 0) for (var g = 0; g < as.length && g < 3000; g++) {
    var gt = (as[g].textContent || '').trim();
    if (!/^(?:ep\.?\s*)?\d{1,4}$/i.test(gt)) continue;
    var gn = parseInt(gt.replace(/\D/g, ''), 10);
    if (DIR > 0 ? (gn > cur && gn < gridNum) : (gn < cur && gn > gridNum)) { gridNum = gn; grid = as[g]; }
  }
  for (var i = 0; i < as.length && i < 3000; i++) {
    var a = as[i], h = abs(a.getAttribute('href'));
    if (!h || h === here || h.indexOf('http') !== 0) continue;
    var txt = (a.textContent || '').trim();
    var t = (txt + ' ' + (a.getAttribute('title') || '') + ' ' + (a.getAttribute('aria-label') || '') + ' ' +
             (typeof a.className === 'string' ? a.className : '') + ' ' + (a.id || '')).toLowerCase();
    if (avoid.test(t) || (DIR > 0 && /\bback\b/.test(t))) continue;
    var s = 0;
    if ((a.getAttribute('rel') || '').toLowerCase().indexOf(DIR > 0 ? 'next' : 'prev') >= 0) s += 3;
    if (want.test(t)) s += 3;
    if (/epis[oó]d|\bep\b|\bep\.|capitulo|capítulo|folge|odcinek|エピソード|화/.test(t)) s += 2;
    if (DIR > 0 ? /[›»→]\s*$|>>\s*$/.test(txt) : /^\s*[‹«←]|^\s*<</.test(txt)) s += 1;
    if (step(here, h)) s += 5;
    if (cur > 0) {
      var n = epNum(h) || epNum(txt);
      if (n === cur + DIR) s += 6;
      else if (n > 0 && (DIR > 0 ? n <= cur : n >= cur)) s -= 6;
    }
    if (a === grid) s += 5;
    if (s > 0) { var k = 0; while (k < h.length && h[k] === here[k]) k++; s += k / 1000; } // same series wins ties
    if (s > score) { score = s; best = h; }
  }
  if (score >= 5) return best;
  // No link to follow: the episode list may switch episodes by clicking (no new page).
  if (cur > 0 && cur + DIR > 0 && epElement(cur + DIR)) return here + '#lumaclick=' + (cur + DIR);
  return '';
})
