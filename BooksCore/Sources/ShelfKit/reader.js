// Shelf EPUB pagination + highlights. Config comes from window.__shelfCfg (set by a user script before this one).
window.shelf = (function () {
  let cfg = window.__shelfCfg || {};
  let page = 0;
  const post = (m) => window.webkit.messageHandlers.shelf.postMessage(m);
  const W = () => window.innerWidth, H = () => window.innerHeight;
  const scroll = () => cfg.layout === 'scroll';

  function css() {
    let s = document.getElementById('shelf-style');
    if (!s) { s = document.createElement('style'); s.id = 'shelf-style'; (document.head || document.documentElement).appendChild(s); }
    const v = cfg.vmargin, cols = cfg.layout === 'spread' ? 2 : 1;
    let m = cfg.margin;
    // Big screens (iPad): widen the side margins until each column is at most maxCol (scaled with the text size), so
    // lines keep a comfortable length. The gap stays 2 × margin: a page (columns + gaps) must be exactly the window wide.
    if (cfg.maxCol && !scroll()) {
      const maxCol = cfg.maxCol * (cfg.size || 19) / 19;
      m = Math.max(m, (W() - cols * maxCol) / (2 * cols));
    }
    const gap = 2 * m;
    const colW = (W() - 2 * m - (cols - 1) * gap) / cols;
    const font = cfg.font ? `font-family:${cfg.font}!important;` : '';
    const paged = scroll() ? `html{overflow-y:auto!important;overflow-x:hidden!important}
      body{padding:${v}px ${m}px!important;max-width:${Math.min(W(), 760)}px;margin:0 auto!important}` :
      `html{height:${H()}px!important;overflow:hidden!important}
      body{height:${H()}px!important;padding:${v}px ${m}px!important;column-width:${colW}px!important;column-gap:${gap}px!important;column-fill:auto!important;overflow:visible!important}`;
    s.textContent = `html{background:${cfg.bg}!important;margin:0!important;padding:0!important;-webkit-text-size-adjust:none!important}
      body{color:${cfg.fg}!important;background:${cfg.bg}!important;margin:0!important;box-sizing:border-box!important;
        font-size:${cfg.size}px!important;line-height:${cfg.lh}!important;${font}text-align:${cfg.justify ? 'justify' : 'start'}!important;
        overflow-wrap:break-word;-webkit-hyphens:${cfg.justify ? 'auto' : 'manual'};width:auto!important}
      ${paged}
      body *{${cfg.font ? 'font-family:inherit!important;' : ''}color:inherit!important;background-color:transparent!important;max-width:100%}
      p,li,blockquote,div{line-height:inherit!important}
      p{text-align:inherit!important}
      img,svg,video,image{max-width:100%!important;max-height:${H() - 2 * v}px!important;height:auto;object-fit:contain;break-inside:avoid}
      a{color:${cfg.accent}!important}
      ::selection{background:${cfg.sel}}
      mark.shelf-hl{color:inherit!important;border-radius:2px;padding:0 1px}
      mark.shelf-hl.yellow{background-color:rgba(255,214,10,.42)!important} mark.shelf-hl.green{background-color:rgba(48,209,88,.38)!important}
      mark.shelf-hl.blue{background-color:rgba(10,132,255,.36)!important} mark.shelf-hl.pink{background-color:rgba(255,55,95,.34)!important}
      mark.shelf-hl.purple{background-color:rgba(191,90,242,.36)!important}`;
  }

  function diag() {
    const b = getComputedStyle(document.body);
    post({ type: 'log', text: `W=${W()} H=${H()} ns=${document.getElementById('shelf-style') && document.getElementById('shelf-style').namespaceURI} cw=${b.columnWidth} color=${b.color} sheets=${document.styleSheets.length} sw=${document.documentElement.scrollWidth} ct=${document.contentType}` });
  }
  function pages() {
    if (scroll()) return 1;
    return Math.max(1, Math.round(document.documentElement.scrollWidth / W()));
  }
  function progression() {
    if (scroll()) { const max = document.documentElement.scrollHeight - H(); return max > 0 ? window.scrollY / max : 0; }
    const n = pages(); return n <= 1 ? 0 : page / (n - 1);
  }
  function report(type) { post({ type: type || 'page', page: page, pages: pages(), progression: progression() }); }
  function goPage(n) {
    if (scroll()) return;
    page = Math.max(0, Math.min(n, pages() - 1));
    document.documentElement.scrollLeft = page * W();
    document.body.scrollLeft = 0;
    window.scrollTo(page * W(), 0);
    report();
  }
  function goProgression(p) {
    if (scroll()) { window.scrollTo(0, p * (document.documentElement.scrollHeight - H())); report(); return; }
    const n = pages(); goPage(p >= 1 ? n - 1 : Math.floor(p * n + 0.0001));
  }
  function next() { if (scroll()) { window.scrollBy(0, H() * 0.9); setTimeout(report, 50); return 'ok'; } if (page + 1 >= pages()) return 'end'; goPage(page + 1); return 'ok'; }
  function prev() { if (scroll()) { if (window.scrollY <= 0) return 'start'; window.scrollBy(0, -H() * 0.9); setTimeout(report, 50); return 'ok'; } if (page <= 0) return 'start'; goPage(page - 1); return 'ok'; }
  function goFragment(id) {
    const el = document.getElementById(id) || document.getElementsByName(id)[0];
    if (!el) return;
    if (scroll()) { el.scrollIntoView(); report(); return; }
    const x = el.getBoundingClientRect().left + window.scrollX;
    goPage(Math.floor(x / W()));
  }

  // Highlights: wrap every text node piece inside a range with <mark>.
  function wrapRange(range, color, id) {
    const nodes = [];
    const walker = document.createTreeWalker(range.commonAncestorContainer.nodeType === 3 ? range.commonAncestorContainer.parentNode : range.commonAncestorContainer, NodeFilter.SHOW_TEXT);
    while (walker.nextNode()) { const n = walker.currentNode; if (range.intersectsNode(n) && n.textContent.trim().length) nodes.push(n); }
    nodes.forEach(n => {
      let start = n === range.startContainer ? range.startOffset : 0;
      let end = n === range.endContainer ? range.endOffset : n.textContent.length;
      if (end <= start) return;
      const mid = n.splitText(start); mid.splitText(end - start);
      const mark = document.createElement('mark'); mark.className = 'shelf-hl ' + color; mark.dataset.id = id;
      mid.parentNode.insertBefore(mark, mid); mark.appendChild(mid);
    });
  }
  function highlightSelection(color, id) {
    const sel = window.getSelection(); if (!sel || sel.rangeCount === 0 || sel.isCollapsed) return '';
    const text = sel.toString(); wrapRange(sel.getRangeAt(0), color, id); sel.removeAllRanges(); return text;
  }
  function findRange(text) {
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    const nodes = []; let all = '';
    while (walker.nextNode()) { nodes.push([walker.currentNode, all.length]); all += walker.currentNode.textContent; }
    const norm = (s) => s.replace(/\s+/g, ' ');
    let idx = all.indexOf(text);
    if (idx < 0) { const a = norm(all), t = norm(text); if (a.indexOf(t) < 0) return null; idx = all.indexOf(text.trim().split(/\s+/)[0]); if (idx < 0) return null; }
    const end = idx + text.length;
    const range = document.createRange(); let started = false;
    for (const [n, off] of nodes) {
      const len = n.textContent.length;
      if (!started && idx < off + len) { range.setStart(n, idx - off); started = true; }
      if (started && end <= off + len) { range.setEnd(n, end - off); return range; }
    }
    return null;
  }
  // In-book search: go to the nth occurrence of `text` (case-insensitive) and flash it.
  function goText(text, nth) {
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    const q = text.toLowerCase(); let seen = 0;
    while (walker.nextNode()) {
      const n = walker.currentNode, t = n.textContent.toLowerCase(); let i = t.indexOf(q);
      while (i >= 0) {
        if (seen === nth) {
          const r = document.createRange(); r.setStart(n, i); r.setEnd(n, i + q.length);
          document.querySelectorAll('mark.shelf-find').forEach(m => m.replaceWith(...m.childNodes));
          const mark = document.createElement('mark'); mark.className = 'shelf-hl yellow shelf-find'; r.surroundContents(mark);
          if (scroll()) mark.scrollIntoView({ block: 'center' }); else goPage(Math.floor((mark.getBoundingClientRect().left + window.scrollX) / W()));
          setTimeout(() => { if (mark.parentNode) mark.replaceWith(...mark.childNodes); }, 2500);
          return 'ok';
        }
        seen++; i = t.indexOf(q, i + q.length);
      }
    }
    return 'missing';
  }
  function restore(list) { (list || []).forEach(h => { if (document.querySelector(`mark[data-id="${h.id}"]`)) return; const r = findRange(h.text); if (r) wrapRange(r, h.color, h.id); }); }
  function remove(id) { document.querySelectorAll(`mark[data-id="${id}"]`).forEach(m => { m.replaceWith(...m.childNodes); }); }
  function goHighlight(id) { const m = document.querySelector(`mark[data-id="${id}"]`); if (!m) return; if (scroll()) { m.scrollIntoView(); return; } goPage(Math.floor((m.getBoundingClientRect().left + window.scrollX) / W())); }
  function selectionText() { const s = window.getSelection(); return s && !s.isCollapsed ? s.toString() : ''; }
  function clearSelection() { const s = window.getSelection(); if (s) s.removeAllRanges(); }

  let selTimer = null;
  document.addEventListener('selectionchange', () => {
    clearTimeout(selTimer);
    selTimer = setTimeout(() => {
      const s = window.getSelection(); const t = s && !s.isCollapsed ? s.toString() : '';
      let rect = null;
      if (t) { const r = s.getRangeAt(0).getBoundingClientRect(); rect = { x: r.left, y: r.top, w: r.width, h: r.height }; }
      post({ type: 'selection', text: t, rect: rect });
    }, 250);
  });
  document.addEventListener('click', (e) => {
    if (e.target.closest && e.target.closest('a')) return;
    if (selectionText()) return;
    const m = e.target.closest && e.target.closest('mark.shelf-hl');
    post({ type: 'tap', x: e.clientX / W(), y: e.clientY / H(), highlight: m ? m.dataset.id : null });
  });
  window.addEventListener('scroll', () => { if (scroll()) { clearTimeout(window.__st); window.__st = setTimeout(() => report(), 150); } });
  window.addEventListener('resize', () => { const p = progression(); css(); setTimeout(() => goProgression(p), 60); });

  function apply(c) { const p = progression(); cfg = c; window.__shelfCfg = c; css(); setTimeout(() => goProgression(p), 60); }
  function viewport() {
    if (document.querySelector('meta[name="viewport"]')) return;
    const m = document.createElement('meta');
    m.setAttribute('name', 'viewport');
    m.setAttribute('content', 'width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no');
    (document.head || document.documentElement).appendChild(m);
  }
  function start(progressionValue, fragment, list) {
    cfg = window.__shelfCfg || cfg;
    viewport();
    css();
    restore(list);
    const go = () => { if (fragment) goFragment(fragment); else goProgression(progressionValue); report('ready'); };
    // Wait for fonts and images so the column count is right.
    // Capped at 600 ms so a slow image or font never holds the page (was the ~5 s first open); a late
    // layout change is picked up by the ResizeObserver below.
    const imgs = Array.from(document.images).filter(i => !i.complete);
    const wait = Promise.all([document.fonts ? document.fonts.ready : Promise.resolve(), ...imgs.map(i => new Promise(r => { i.onload = i.onerror = r; }))]);
    Promise.race([wait, new Promise(r => setTimeout(r, 600))]).then(() => requestAnimationFrame(go));
    wait.then(() => { if (!scroll()) { const p = progression(); setTimeout(() => goProgression(p), 30); } });
  }
  return { start, apply, next, prev, goPage, goProgression, goFragment, highlightSelection, restore, remove, goText, goHighlight, selectionText, clearSelection, pages, progression };
})();
