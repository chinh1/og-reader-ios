(function () {
  var CFG = __OG_CFG__;
  var html = document.documentElement;
  var vp = document.getElementById('vp') || document.getElementById('book');
  var book = document.getElementById('book');
  var content = document.getElementById('content');
  var bar = document.getElementById('hlbar');
  var paged = CFG.paged;
  var animate = CFG.animate;
  var turn = CFG.animate === false ? 'none' : (CFG.turn || 'slide');
  var padL = CFG.padLeft, padR = CFG.padRight;
  var pendingTurn = null, turnTimer = 0, turnY = 0.5;   /* turnY: where the turn was started (0 top .. 1 bottom) */
  var page = 0, total = 1, cols = 1;
  /* 112/116, set by layout(): the extra side margin of facing pages; 대역 on facing pages (original
     left, translation right: one column a screen, each .og-pair split in two), its half's width and
     the gap between the halves; the width laid out for */
  var edge = 0, pairspread = false, half = 0, middle = 0, laidW = 0;
  var padTop = CFG.padTop, padBottom = CFG.padBottom;
  var noop = function () {};
  /* 110: this page is shown translated */
  var TR = !!CFG.tr;
  /* 116 대역: each translation is put under its paragraph (.og-tr). Whatever counts or reads the
     book's words (highlights, search, read aloud) leaves those out, so places are the original's. */
  var TRP = TR && !!CFG.pair;
  function inTr(n) {
    if (!TRP) return false;
    var el = n.nodeType === 1 ? n : n.parentNode;
    return !!(el && el.closest && el.closest('.og-tr'));
  }
  /* a range's text, as in its text nodes, without the translations */
  function origString(r) {
    if (!TRP) return r.toString();
    var f = r.cloneContents();
    f.querySelectorAll('.og-tr').forEach(function (x) { x.remove(); });
    return f.textContent;
  }
  var bridge = window.Oasis || { page: noop, progress: noop, tap: noop, addHighlight: noop, tapHighlight: noop, openImage: noop, edge: noop, link: noop, turn: noop, lookup: noop };
  var dark = html.classList.contains('dark');

  html.style.setProperty('--fs', CFG.fontPx + 'px');
  html.style.setProperty('--lh', String(CFG.lineHeight));
  html.style.setProperty('--font', CFG.fontFamily);
  html.setAttribute('data-w', String(CFG.weight || 0));

  document.getElementById('rhead').textContent = CFG.head || '';
  if (CFG.headShow === false) document.getElementById('rhead').style.display = 'none';
  var cprev = document.getElementById('cprev'), cnext = document.getElementById('cnext');
  if (!CFG.hasPrev) cprev.style.visibility = 'hidden';
  if (!CFG.hasNext) cnext.textContent = '마지막 장입니다';
  cprev.addEventListener('click', function (e) { e.preventDefault(); if (CFG.hasPrev) bridge.edge(-1, 0.5); });
  cnext.addEventListener('click', function (e) { e.preventDefault(); if (CFG.hasNext) bridge.edge(1, 0.5); });

  /* images: never lazy (columns off-screen would never load) */
  var imgs = document.images;
  for (var i = 0; i < imgs.length; i++) { imgs[i].loading = 'eager'; imgs[i].decoding = 'async'; }

  var spread = CFG.spread;
  /* exact (fractional) viewport width: Android WebView widths like 373.33px would
     otherwise make every page turn drift a little to the right */
  function W() { return html.getBoundingClientRect().width || window.innerWidth; }

  function fraction() {
    if (paged) return total > 1 ? page / (total - 1) : 1;
    var max = document.documentElement.scrollHeight - window.innerHeight;
    return max > 0 ? Math.min(1, window.scrollY / max) : 1;
  }

  function report() {
    var f = fraction();
    if (paged) bridge.page(page + 1, total);
    bridge.progress(f, f >= 0.999);
  }

  function applyInsets() {
    html.style.setProperty('--pad-top', padTop + 'px');
    html.style.setProperty('--pad-bottom', padBottom + 'px');
    html.style.setProperty('--pad-l', padL + 'px');
    html.style.setProperty('--pad-r', padR + 'px');
  }

  /* element to open at: toc entry / link target */
  var anchorId = CFG.anchor || null;
  function anchorEl() {
    if (!anchorId) return null;
    var el = document.getElementById(anchorId);
    if (!el) { var named = document.getElementsByName(anchorId); el = named.length ? named[0] : null; }
    return el;
  }
  function goAnchor() {
    var el = anchorEl();
    if (!el) { anchorId = null; return false; }
    var r = el.getBoundingClientRect();
    if (paged) {
      go(Math.floor((r.left + vp.scrollLeft + 1) / W()));
    } else {
      window.scrollTo(0, Math.max(0, window.scrollY + r.top - padTop - 12));
      report();
    }
    return true;
  }

  function layout(keepFraction) {
    var f = (keepFraction === undefined) ? fraction() : keepFraction;
    applyInsets();
    pairspread = paged && spread && TRP;
    html.classList.toggle('pairspread', pairspread);
    edge = paged && spread ? 4 : 0;
    if (paged) {
      cols = spread && !pairspread ? 2 : 1;
      /* gutter must be left + right margin so one page step is exactly one screen */
      var L = padL + edge, R = padR + edge;
      var gap = L + R;
      laidW = W();
      if (pairspread) {
        /* the halves are as wide, and as far apart, as the two columns of facing pages */
        middle = gap; half = (laidW - L - R - gap) / 2;
        html.style.setProperty('--pair-half', half + 'px');
        html.style.setProperty('--pair-gap', middle + 'px');
      }
      book.style.width = '';
      book.style.padding = padTop + 'px ' + R + 'px ' + padBottom + 'px ' + L + 'px';
      book.style.columnGap = gap + 'px';
      var colW = (W() - L - R - (cols - 1) * gap) / cols;
      book.style.columnWidth = colW + 'px';
      var blocks = content.querySelectorAll('div, p, section, article, blockquote');
      for (var bi = 0; bi < blocks.length; bi++) {
        var b = blocks[bi];
        var cs = getComputedStyle(b);
        var ml = parseFloat(cs.marginLeft) || 0;
        var mr = parseFloat(cs.marginRight) || 0;
        var bw = parseFloat(cs.width) || 0;
        if (ml + bw + mr > colW + 2 && bw > colW * 0.6) {
          b.style.width = 'auto';
          b.style.maxWidth = '100%';
        }
      }
      var h = book.clientHeight - padTop - padBottom - 24;
      html.style.setProperty('--img-max', h > 80 ? h + 'px' : 'none');
      vp.scrollLeft = 0;
      total = Math.max(1, Math.round((book.scrollWidth - 2) / W() + 0.49));
      book.style.width = (total * W()) + 'px';
      if (!focusMark() && !goAnchor()) go(Math.round(f * (total - 1)));
    } else {
      book.style.cssText = '';
      html.style.setProperty('--img-max', 'none');
      if (!focusMark() && !goAnchor()) {
        var max = document.documentElement.scrollHeight - window.innerHeight;
        window.scrollTo(0, Math.round(f * Math.max(0, max)));
        report();
      }
    }
  }

  /* jump to page p; animated only for user page turns */
  function go(p, animated) {
    p = Math.max(0, Math.min(total - 1, p));
    /* curl / cover: the app takes a picture of this page first, then calls commitTurn() */
    if (animated && (turn === 'curl' || turn === 'cover') && Math.abs(p - page) === 1 && window.Oasis && window.Oasis.turn) {
      if (pendingTurn !== null) return;
      pendingTurn = p;
      window.Oasis.turn(p > page ? 1 : -1, turnY);
      turnY = 0.5;
      turnTimer = setTimeout(commitTurn, 600);   /* never stuck if the app does not answer */
      return;
    }
    page = p;
    var x = page * W();
    if (animated && turn === 'slide' && Math.abs(vp.scrollLeft - x) <= W() + 2) {
      slideTo(x);
    } else {
      stopSlide();
      vp.scrollLeft = x;
    }
    report();
  }

  function commitTurn() {
    clearTimeout(turnTimer);
    if (pendingTurn === null) return;
    page = pendingTurn; pendingTurn = null;
    stopSlide();
    vp.scrollLeft = page * W();
    report();
  }

  /* page-turn slide: responsive cubic ease-out */
  var SLIDE_MS = 260, slideRaf = 0;
  function stopSlide() { if (slideRaf) { cancelAnimationFrame(slideRaf); slideRaf = 0; } }
  function slideTo(x) {
    stopSlide();
    var from = vp.scrollLeft, dist = x - from, t0 = 0;
    if (Math.abs(dist) < 1) { vp.scrollLeft = x; return; }
    function step(ts) {
      if (!t0) t0 = ts;
      var k = Math.min(1, (ts - t0) / SLIDE_MS);
      var e = 1 - Math.pow(1 - k, 3);
      vp.scrollLeft = from + dist * e;
      slideRaf = k < 1 ? requestAnimationFrame(step) : 0;
    }
    slideRaf = requestAnimationFrame(step);
  }

  /* 112: a selection dragged past the page's edge makes the web view scroll #book to show where it
     went, and leaves it between two pages: put the page back (the selection is not touched).
     Not while a turn is moving the page. */
  function holdPage() {
    if (!paged || slideRaf !== 0 || pendingTurn !== null || slideDrag) return;
    var x = page * W();
    if (Math.abs(vp.scrollLeft - x) > 1) vp.scrollLeft = x;
  }
  vp.addEventListener('scroll', holdPage);

  /* opened from the highlights list: keep that highlight in view until the reader interacts */
  var focusId = CFG.focus || null, flashed = false;
  function focusMark() {
    if (!focusId) return false;
    var m = content.querySelector('mark[data-hl="' + focusId + '"]');
    if (!m) { focusId = null; return false; }
    var r = m.getBoundingClientRect();
    if (paged) {
      go(Math.floor((r.left + vp.scrollLeft) / W()));
    } else {
      window.scrollTo(0, Math.max(0, window.scrollY + r.top - padTop - 48));
      report();
    }
    if (!flashed) {
      flashed = true;
      var all = content.querySelectorAll('mark[data-hl="' + focusId + '"]');
      for (var i = 0; i < all.length; i++) all[i].classList.add('flash');
    }
    return true;
  }

  /* ── highlights ─────────────────────────────────────────── */
  function hlColor(c) {
    var m = /^#([0-9a-f]{6})/i.exec(c || '');
    var hex = m ? m[1] : 'fff176';
    var r = parseInt(hex.substr(0, 2), 16), g = parseInt(hex.substr(2, 2), 16), b = parseInt(hex.substr(4, 2), 16);
    return 'rgba(' + r + ',' + g + ',' + b + ',' + (dark ? 0.42 : 0.85) + ')';
  }

  function textIndex() {
    var nodes = [], full = '';
    var w = document.createTreeWalker(content, NodeFilter.SHOW_TEXT, null);
    var n;
    while ((n = w.nextNode())) { if (inTr(n)) continue; nodes.push({ node: n, start: full.length }); full += n.nodeValue; }
    return { nodes: nodes, full: full };
  }

  /* whitespace-collapsed copy of s with a map back to original offsets */
  function collapse(s) {
    var out = '', map = [], prevSpace = true;
    for (var i = 0; i < s.length; i++) {
      var c = s.charAt(i), sp = /\s/.test(c);
      if (sp) { if (prevSpace) continue; out += ' '; map.push(i); prevSpace = true; }
      else { out += c; map.push(i); prevSpace = false; }
    }
    return { s: out, map: map };
  }

  /* the same with the whitespace taken out altogether */
  function squeeze(s) {
    var out = '', map = [];
    for (var i = 0; i < s.length; i++) {
      var c = s.charAt(i);
      if (!/\s/.test(c)) { out += c; map.push(i); }
    }
    return { s: out, map: map };
  }

  function wrapRange(idx, start, end, id, color) {
    var nodes = idx.nodes;
    for (var k = nodes.length - 1; k >= 0; k--) {
      var t = nodes[k], ns = t.start, ne = t.start + t.node.nodeValue.length;
      if (ne <= start || ns >= end) continue;
      var a = Math.max(start, ns) - ns, b = Math.min(end, ne) - ns;
      var node = t.node;
      if (b < node.nodeValue.length) node.splitText(b);
      var mid = a > 0 ? node.splitText(a) : node;
      if (!mid.nodeValue.trim()) continue;
      var mark = document.createElement('mark');
      mark.className = 'hl';
      mark.setAttribute('data-hl', id);
      mark.style.setProperty('background-color', hlColor(color), 'important');
      mid.parentNode.insertBefore(mark, mid);
      mark.appendChild(mid);
    }
  }

  function applyHighlight(h) {
    if (!h || !h.text || h.text.trim().length < 2) return false;
    if (content.querySelector('mark[data-hl="' + h.id + '"]')) return true;
    var idx = textIndex();
    /* where h.text is in the chapter, the text, it and the anchor all made [flat]; null: nowhere */
    function find(flat) {
      var F = flat(idx.full);
      var T = flat(h.text.trim()).s.trim();
      if (!T) return null;
      var tail = h.anchor ? flat(h.anchor).s.trim().slice(-20) : '';
      var at = -1, from = 0, first = -1;
      while (true) {
        var p = F.s.indexOf(T, from);
        if (p < 0) break;
        if (first < 0) first = p;
        if (!tail) { at = p; break; }
        var upto = F.s.slice(0, p + T.length).trim();
        if (upto.slice(-tail.length) === tail) { at = p; break; }
        from = p + 1;
      }
      if (at < 0) at = first;
      return at < 0 ? null : { start: F.map[at], end: F.map[at + T.length - 1] + 1 };
    }
    /* 114: a selection's text has a line break between two paragraphs; a book with no space between
       their tags has none there, so when that fails, compare with no whitespace at all */
    var found = find(collapse) || find(squeeze);
    if (!found) return false;
    wrapRange(idx, found.start, found.end, h.id, h.color);
    return true;
  }

  function removeHighlight(id) {
    var marks = content.querySelectorAll('mark[data-hl="' + id + '"]');
    for (var i = 0; i < marks.length; i++) {
      var m = marks[i], parent = m.parentNode;
      while (m.firstChild) parent.insertBefore(m.firstChild, m);
      parent.removeChild(m);
      parent.normalize();
    }
  }

  /* palette over a selection; with a start kept ("여기서 시작") it reads "N쪽부터 ● ● ● ● ● ×" */
  var cachedSel = null;
  bar.addEventListener('mousedown', function (e) { e.preventDefault(); });
  bar.addEventListener('touchstart', function (e) { e.stopPropagation(); }, { passive: true });
  var fromLbl = document.createElement('span');
  fromLbl.className = 'from';
  fromLbl.style.display = 'none';
  bar.appendChild(fromLbl);
  var colorBtns = [];
  CFG.colors.forEach(function (c) {
    var btn = document.createElement('button');
    colorBtns.push(btn);
    btn.style.background = c;
    btn.addEventListener('click', function (e) { e.preventDefault(); createFromSelection(c); });
    bar.appendChild(btn);
  });
  var startBtn = document.createElement('button');
  startBtn.className = 'start';
  startBtn.textContent = '여기서 시작';
  startBtn.addEventListener('click', function (e) { e.preventDefault(); startHere(); });
  bar.appendChild(startBtn);
  var cancelBtn = document.createElement('button');
  cancelBtn.className = 'cancel';
  cancelBtn.textContent = '✕';
  cancelBtn.setAttribute('aria-label', '취소');
  cancelBtn.style.display = 'none';
  cancelBtn.addEventListener('click', function (e) {
    e.preventDefault();
    window.getSelection().removeAllRanges();
    bar.style.display = 'none';
    clearStart();
  });
  bar.appendChild(cancelBtn);
  var rowBreak = document.createElement('div');
  rowBreak.className = 'hlbreak';
  bar.appendChild(rowBreak);
  /* look the selection up in Apple dictionary / web lookup */
  var lookBtn = document.createElement('button');
  lookBtn.className = 'look';
  lookBtn.textContent = '사전';
  lookBtn.addEventListener('click', function (e) {
    e.preventDefault();
    keepOnPage();
    var s = currentSelection() || noteSelection() || cachedSel;
    if (!s) return;
    var t = (inTr(s.range.commonAncestorContainer) ? s.text : origSelection(s.range, s.text)).trim();
    window.getSelection().removeAllRanges();
    bar.style.display = 'none';
    if (bridge.lookup) bridge.lookup(t);
  });
  bar.appendChild(lookBtn);
  var trBtn = document.createElement('button');
  trBtn.className = 'look';
  trBtn.textContent = '번역';
  trBtn.addEventListener('click', function (e) {
    e.preventDefault();
    keepOnPage();
    var s = noteSelection() || currentSelection() || cachedSel;
    if (!s) return;
    var t = (inTr(s.range.commonAncestorContainer) ? s.text : origSelection(s.range, s.text)).trim();
    window.getSelection().removeAllRanges();
    bar.style.display = 'none';
    if (bridge.translate) bridge.translate(t);
  });
  bar.appendChild(trBtn);
  var shareBtn = document.createElement('button');
  shareBtn.className = 'look';
  shareBtn.textContent = '공유';
  shareBtn.addEventListener('click', function (e) {
    e.preventDefault();
    keepOnPage();
    var s = noteSelection() || currentSelection() || cachedSel;
    if (!s) return;
    var t = (inTr(s.range.commonAncestorContainer) ? s.text : origSelection(s.range, s.text)).trim();
    window.getSelection().removeAllRanges();
    bar.style.display = 'none';
    if (bridge.share) bridge.share(t);
  });
  bar.appendChild(shareBtn);
  /* 115: the whole page on screen (the scroll view: the screen) */
  var allBtn = document.createElement('button');
  allBtn.className = 'look';
  allBtn.textContent = paged ? '쪽 전체' : '화면 전체';
  allBtn.addEventListener('click', function (e) {
    e.preventDefault();
    var a = pageStart(false), z = pageEnd(false);
    /* 116: facing 대역 takes the original's side; the translation's when only it runs onto this page */
    if (pairspread && (!a || !z)) { a = pageStart(true); z = pageEnd(true); }
    if (!a || !z || a.compareBoundaryPoints(Range.START_TO_START, z) >= 0) return;
    window.getSelection().setBaseAndExtent(a.startContainer, a.startOffset, z.startContainer, z.startOffset);
  });
  bar.appendChild(allBtn);
  var copyBtn = document.createElement('button');
  copyBtn.className = 'look';
  copyBtn.textContent = '복사';
  copyBtn.style.display = 'none';
  copyBtn.addEventListener('click', function (e) {
    e.preventDefault();
    keepOnPage();
    var s = noteSelection() || currentSelection() || cachedSel;
    if (!s) return;
    var t = s.text.trim();
    window.getSelection().removeAllRanges();
    bar.style.display = 'none';
    if (bridge.copy) bridge.copy(t);
    else if (navigator.clipboard) navigator.clipboard.writeText(t).catch(noop);
  });
  bar.appendChild(copyBtn);
  /* inside a footnote: for an address, open */
  var openBtn = document.createElement('button');
  openBtn.className = 'start';
  openBtn.textContent = '열기';
  openBtn.style.display = 'none';
  openBtn.addEventListener('click', function (e) {
    e.preventDefault();
    var s = noteSelection() || currentSelection() || cachedSel;
    var u = s ? looseUrl(s.text) : null;
    window.getSelection().removeAllRanges();
    bar.style.display = 'none';
    if (u) bridge.link(u);
  });
  bar.appendChild(openBtn);
  bar.style.display = 'none';

  function currentSelection() {
    var sel = window.getSelection();
    if (!sel || sel.rangeCount === 0 || sel.isCollapsed) return null;
    var r = sel.getRangeAt(0);
    if (!content.contains(r.commonAncestorContainer)) return null;
    var text = sel.toString();
    if (text.trim().length < 1) return null;
    return { range: r, text: text };
  }

  /* 116: the selected text without the translations: each stretch of original between them as the
     web view gives a selection's text (line breaks between paragraphs). It moves the selection to
     do that: the caller lets the selection go. */
  function origSelection(r, text) {
    if (!TRP) return text;
    var trs = [].filter.call(content.querySelectorAll('.og-tr'), function (x) { return r.intersectsNode(x); });
    if (!trs.length) return text;
    var sel = window.getSelection(), whole = r.cloneRange(), out = '', gap = '';
    for (var i = 0; i <= trs.length; i++) {
      var part = document.createRange();   /* an end set before the start leaves it empty */
      if (i === 0) part.setStart(whole.startContainer, whole.startOffset); else part.setStartAfter(trs[i - 1]);
      if (i === trs.length) part.setEnd(whole.endContainer, whole.endOffset); else part.setEndBefore(trs[i]);
      if (part.collapsed) continue;
      sel.removeAllRanges(); sel.addRange(part);
      var s = sel.toString().trim();
      if (!s) continue;
      out += gap + s;
      /* the web view leaves an empty line after a paragraph or a heading, else a line break */
      gap = i < trs.length && /^(P|H[1-6])$/.test(trs[i].tagName) ? '\n\n' : '\n';
    }
    sel.removeAllRanges();
    return out;
  }

  /* a selection inside the footnote popup (no highlight there: the note lives elsewhere in the book) */
  function noteSelection() {
    if (!popOpen()) return null;
    var sel = window.getSelection();
    if (!sel || sel.rangeCount === 0 || sel.isCollapsed) return null;
    var r = sel.getRangeAt(0);
    if (!popBody.contains(r.commonAncestorContainer)) return null;
    var text = sel.toString();
    if (!text.trim()) return null;
    return { range: r, text: text };
  }

  /* ── addresses in notes. Strict (drawn as links without selecting): http(s)://…, www.…,
     doi:10.…, or name.known-ending followed by a path (doi.org/…, bit.ly/…, x.co.kr/…).
     Loose (the 열기 button on a selection the reader picked): any word.word without spaces. ── */
  var URL_TLD = '(?:com|net|org|edu|gov|mil|int|info|biz|io|co|me|ly|ai|app|dev|tv|us|uk|ca|au|eu|de|fr|jp|cn|kr|ac\\.kr|go\\.kr|or\\.kr|co\\.kr|ne\\.kr|re\\.kr|co\\.jp|ac\\.jp|co\\.uk|ac\\.uk)';
  var URL_CH = "[A-Za-z0-9\\-._~:/?#\\[\\]@!&'()*+,;=%]";
  var URL_RE = new RegExp('(^|[^A-Za-z0-9.@/_-])(' +
    'https?://' + URL_CH + '+' +
    '|www\\.' + URL_CH + '+' +
    '|doi:\\s?10\\.[0-9]{4,9}/' + URL_CH + '+' +
    '|(?:[A-Za-z0-9-]+\\.)+' + URL_TLD + '/' + URL_CH + '*' +
    ')', 'gi');
  function trimUrl(u) { return u.replace(/[.,;:!?'")\]]+$/, ''); }
  function hrefOf(u) {
    if (/^https?:\/\//i.test(u)) return u;
    if (/^doi:/i.test(u)) return 'https://doi.org/' + u.replace(/^doi:\s?/i, '');
    return 'https://' + u;
  }
  function looseUrl(t) {
    t = trimUrl((t || '').trim());
    if (!t || /\s/.test(t) || t.length > 2000) return null;
    if (/^doi:\s?10\./i.test(t)) return hrefOf(t);
    if (/^https?:\/\/[^/]+\.[^/]+/i.test(t)) return t;
    var host = t.split(/[/?#]/)[0];
    if (host === t && /\.(jpe?g|png|gif|webp|svg|pdf|epub|txt|md|x?html?|css|js|zip)$/i.test(host)) return null;   /* a file name */
    if (/^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}$/.test(host)) return 'https://' + t;
    return null;
  }
  function linkify(root) {
    var w = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, null), n, list = [];
    while ((n = w.nextNode())) { if (!n.parentNode.closest('a')) list.push(n); }
    list.forEach(function (node) {
      var t = node.nodeValue, m, last = 0, frag = null;
      URL_RE.lastIndex = 0;
      while ((m = URL_RE.exec(t))) {
        var u = trimUrl(m[2]);
        if (!u) continue;
        var at = m.index + m[1].length;
        if (!frag) frag = document.createDocumentFragment();
        frag.appendChild(document.createTextNode(t.slice(last, at)));
        var a = document.createElement('a');
        a.setAttribute('data-url', hrefOf(u));
        a.textContent = u;
        frag.appendChild(a);
        last = at + u.length;
        URL_RE.lastIndex = last;
      }
      if (!frag) return;
      frag.appendChild(document.createTextNode(t.slice(last)));
      node.parentNode.replaceChild(frag, node);
    });
  }

  function showBar() {
    document.documentElement.classList.remove('selecting');
    holdPage();   /* 112: once more before the palette is placed */
    var s = currentSelection();
    var note = s ? null : noteSelection();
    if (!s && !note) { cachedSel = null; bar.style.display = 'none'; if (hlStart) refreshStrip(); return; }
    if (note) s = note;
    cachedSel = s;
    /* 110: a translated page has no highlights (they are kept on the original's words);
       116: on a 대역 page only the translations are like that */
    var ro = TR && !note && (!TRP || inTr(s.range.commonAncestorContainer));
    var ending = !note && !ro && !!hlStart;
    for (var ci = 0; ci < colorBtns.length; ci++) colorBtns[ci].style.display = (note || ro) ? 'none' : '';
    fromLbl.style.display = ending ? '' : 'none';
    cancelBtn.style.display = ending ? '' : 'none';
    lookBtn.style.display = ending ? 'none' : '';
    startBtn.style.display = (note || ending || ro) ? 'none' : '';
    allBtn.style.display = (note || ending) ? 'none' : '';
    rowBreak.style.display = ending ? 'none' : '';
    copyBtn.style.display = ending ? 'none' : '';
    trBtn.style.display = ending ? 'none' : '';
    shareBtn.style.display = ending ? 'none' : '';
    openBtn.style.display = note && looseUrl(note.text) ? '' : 'none';
    if (ending) { fromLbl.textContent = startLabel() + '부터'; setStrip(false); }
    /* away from the end that is being moved (112: a drag that meets the bar flashes). A selection
       dragged downward: above its first line (below only when there is no room above). One dragged
       upward (its focus is its start): below it, at the screen's bottom edge at the lowest. */
    var sel = window.getSelection(), g = sel.rangeCount && !sel.isCollapsed ? sel.getRangeAt(0) : null;
    var up = !!g && sel.focusNode === g.startContainer && sel.focusOffset === g.startOffset;
    var rawRects = s.range.getClientRects(), visRects = [];
    for (var ri = 0; ri < rawRects.length; ri++) {
      var rr = rawRects[ri];
      if (rr.width > 0.5 && rr.height > 0.5 && rr.right > 0 && rr.left < W()) visRects.push(rr);
    }
    var fallbackRect = s.range.getBoundingClientRect();
    var rect = visRects.length ? visRects[0] : fallbackRect;
    var topEdge = rect.top, bottomEdge = rect.bottom;
    for (var vi = 1; vi < visRects.length; vi++) {
      if (visRects[vi].top < topEdge) topEdge = visRects[vi].top;
      if (visRects[vi].bottom > bottomEdge) bottomEdge = visRects[vi].bottom;
    }
    bar.style.display = 'flex';
    var bw = bar.offsetWidth, bh = bar.offsetHeight;
    var safeTop = Math.max(58, (typeof padTop === 'number' ? padTop - 4 : 58));
    var safeBottom = window.innerHeight - 24;
    var x = Math.max(8, Math.min(W() - bw - 8, rect.left + rect.width / 2 - bw / 2));
    var y = topEdge - bh - 24;
    if (up || y < safeTop) {
      var belowY = bottomEdge + 24;
      y = (belowY + bh <= safeBottom) ? belowY : Math.max(safeTop, Math.min(safeBottom - bh, belowY));
    }
    bar.style.left = x + 'px';
    bar.style.top = y + 'px';
  }

  function createFromSelection(color) {
    keepOnPage();
    var s = currentSelection() || cachedSel;
    if (!s) return;
    var range = s.range, text, from = -1, to = -1;
    if (hlStart) {
      /* from the kept start to this selection (or from this selection to the kept one, if it is earlier) */
      range = document.createRange();
      if (hlStart.start.compareBoundaryPoints(Range.START_TO_START, s.range) <= 0) {
        range.setStart(hlStart.start.startContainer, hlStart.start.startOffset);
        range.setEnd(s.range.endContainer, s.range.endOffset);
      } else {
        range.setStart(s.range.startContainer, s.range.startOffset);
        range.setEnd(hlStart.end.startContainer, hlStart.end.startOffset);
      }
      if (range.compareBoundaryPoints(Range.END_TO_END, s.range) < 0) range.setEnd(s.range.endContainer, s.range.endOffset);
      if (range.compareBoundaryPoints(Range.END_TO_END, hlStart.end) < 0) range.setEnd(hlStart.end.startContainer, hlStart.end.startOffset);
      text = origString(range);
      from = hlStart.page; to = selPage(s.range);
    } else text = origSelection(range, s.text);
    var pre = document.createRange();
    pre.setStart(content, 0);
    pre.setEnd(range.endContainer, range.endOffset);
    var anchor = origString(pre).slice(-50);
    var id = String(Date.now());
    if (text.trim().length < 1) return;
    var h = { id: id, text: text.trim(), color: color, anchor: anchor };
    window.getSelection().removeAllRanges();
    bar.style.display = 'none';
    var across = hlStart && paged && from >= 0 && to >= 0 && from !== to;
    clearStart();
    if (applyHighlight(h)) {
      bridge.addHighlight(h.id, h.text, h.color, h.anchor);
      if (across) toast(Math.min(from, to) + 1 + '–' + (Math.max(from, to) + 1) + '쪽에 걸쳐 하이라이트를 남겼어요');
    }
  }

  /* ── a highlight across pages: "여기서 시작" keeps where the selection began and lets go of it,
     so taps, swipes and the volume keys turn pages as usual; the next selection is the end.
     A new chapter is a new page, so a start never outlives its chapter. ── */
  var hlStart = null;   /* { start, end: collapsed live Ranges, page, snippet } */
  var strip = document.getElementById('hlstrip'), startMark = document.getElementById('hlstart');
  var stripTimer = 0;
  document.getElementById('hlcancel').addEventListener('click', function (e) { e.preventDefault(); clearStart(); });

  function selPage(r) {
    if (!paged) return -1;
    var rs = r.getClientRects(), rc = rs.length ? rs[0] : r.getBoundingClientRect();
    return Math.max(0, Math.min(total - 1, Math.floor((rc.left + vp.scrollLeft + 1) / W())));
  }
  /* the strip sits over the page number: the app hides its number while the strip is up */
  var stripUp = false;
  function setStrip(on) {
    strip.style.display = on ? 'flex' : 'none';
    if (stripUp !== !!on) { stripUp = !!on; if (bridge.cover) bridge.cover(stripUp); }
  }
  function startLabel() { return hlStart && hlStart.page >= 0 ? (hlStart.page + 1) + '쪽' : '시작점'; }

  function startHere() {
    keepOnPage();
    var s = currentSelection() || cachedSel;
    if (!s) return;
    var a = document.createRange(); a.setStart(s.range.startContainer, s.range.startOffset); a.collapse(true);
    var b = document.createRange(); b.setStart(s.range.endContainer, s.range.endOffset); b.collapse(true);
    var after = document.createRange();
    after.setStart(s.range.startContainer, s.range.startOffset);
    after.setEnd(content, content.childNodes.length);
    var snip = origString(after).replace(/\s+/g, ' ').trim();
    hlStart = { start: a, end: b, page: selPage(s.range), snippet: snip.length > 14 ? snip.slice(0, 14) + '…' : snip };
    window.getSelection().removeAllRanges();
    bar.style.display = 'none';
    clearTimeout(stripTimer);
    refreshStrip();
    requestAnimationFrame(tickStart);
  }
  function clearStart() {
    hlStart = null;
    startMark.style.display = 'none';
    if (!stripTimer) setStrip(false);
  }
  function refreshStrip() {
    if (!hlStart) return;
    var here = !paged || hlStart.page === page;
    strip.querySelector('.st').textContent = here ? '시작점을 잡았어요' : startLabel() + '에서 시작';
    strip.querySelector('.ss').textContent = (here ? '' : '“' + hlStart.snippet + '” · ') +
      (here ? '쪽을 넘겨 끝낼 글자를 길게 누르세요' : '끝낼 글자를 길게 누르세요');
    document.getElementById('hlcancel').style.display = '';
    strip.querySelector('.sm').style.display = '';
    if (bar.style.display !== 'flex') setStrip(true);
  }
  function toast(msg) {
    strip.querySelector('.st').textContent = msg;
    strip.querySelector('.ss').textContent = '';
    document.getElementById('hlcancel').style.display = 'none';
    strip.querySelector('.sm').style.display = 'none';
    setStrip(true);
    clearTimeout(stripTimer);
    stripTimer = setTimeout(function () { stripTimer = 0; if (hlStart) refreshStrip(); else setStrip(false); }, 2500);
  }
  /* the mark before the first kept letter follows the page while it turns */
  function startRect() {
    var r = hlStart.start, rs = r.getClientRects();
    if (rs.length && (rs[0].height || rs[0].width)) return rs[0];
    try {
      var n = r.startContainer;
      if (n.nodeType === 3 && r.startOffset < n.nodeValue.length) {
        var x = document.createRange(); x.setStart(n, r.startOffset); x.setEnd(n, r.startOffset + 1);
        rs = x.getClientRects();
        if (rs.length) return rs[0];
      }
    } catch (e) {}
    return null;
  }
  var lastStripPage = -2;
  function tickStart() {
    if (!hlStart) return;
    var rc = startRect();
    if (!rc || rc.right < 0 || rc.left > W() || rc.bottom < 0 || rc.top > window.innerHeight) {
      startMark.style.display = 'none';
    } else {
      startMark.style.display = 'block';
      startMark.style.left = (rc.left - 4) + 'px';
      startMark.style.top = rc.top + 'px';
      startMark.style.height = Math.max(12, rc.height) + 'px';
    }
    if (paged && page !== lastStripPage && !stripTimer) { lastStripPage = page; refreshStrip(); }
    requestAnimationFrame(tickStart);
  }

  /* 112: …nor may what is done with a selection reach into the next page, where it can not be seen:
     its end comes back to the last letter here. Only a selection that starts on this page and was
     made forward. Called when the selection is used (a colour, 찾아보기, 여기서 시작, 복사), never
     while it is being made: the page can not tell whether a handle is still held, and changing the
     selection under it pulls against the web view (the page itself is held by holdPage). */
  /* a letter of the book under a point. Facing 대역: only one on this screen and on the side asked
     for ([tr]: the translation's) — over a blank half the web view answers with some other place */
  function pageLetter(r, tr) {
    if (!r || r.startContainer.nodeType !== 3 || !content.contains(r.startContainer)) return false;
    if (!pairspread) return true;
    var n = r.startContainer, g = document.createRange();
    if (inTr(n) !== tr) return false;
    /* by the letters beside it: a caret at a column's first line may be boxed at the one before */
    for (var i = Math.max(0, r.startOffset - 1); i <= r.startOffset && i < n.nodeValue.length; i++) {
      g.setStart(n, i); g.setEnd(n, i + 1);
      var at = g.getClientRects()[0];
      if (at && at.width > 0 && at.left >= -1 && at.left < W()) return true;
    }
    return false;
  }
  function pageEnd(tr) {
    var x = (pairspread && !tr ? padL + edge + half : W() - padR - edge) - 1, found = null;
    bar.style.visibility = strip.style.visibility = 'hidden';   /* they lie over the last lines */
    for (var y = window.innerHeight - padBottom - 1; y > padTop && !found; y -= 8) {
      var r = document.caretRangeFromPoint(x, y);
      if (pageLetter(r, tr)) found = r;
    }
    bar.style.visibility = strip.style.visibility = '';
    return found;
  }
  /* 115: the first letter on screen (the counterpart of pageEnd, from the top left) */
  function pageStart(tr) {
    var x = (pairspread ? padL + edge + (tr ? half + middle : 0) : padL) + 1, h = window.innerHeight - padBottom, found = null;
    bar.style.visibility = strip.style.visibility = 'hidden';
    for (var y = padTop + 1; y < h && !found; y += 8) {
      var r = document.caretRangeFromPoint(x, y);
      if (pageLetter(r, tr)) found = r;
    }
    bar.style.visibility = strip.style.visibility = '';
    return found;
  }
  function keepOnPage() {
    if (!paged || slideRaf !== 0 || pendingTurn !== null) return;
    var s = currentSelection() || cachedSel;
    if (!s) return;
    holdPage();   /* the rects below are of the page on screen */
    var sel = window.getSelection(), r = s.range;
    if (sel.anchorNode !== r.startContainer || sel.anchorOffset !== r.startOffset) return;
    var rs = r.getClientRects(), w = W(), past = false;
    if (!rs.length || rs[0].left < 0 || rs[0].left >= w - 0.5) return;
    for (var i = 1; i < rs.length && !past; i++) past = rs[i].width > 0.5 && rs[i].left >= w - 0.5;
    if (!past) return;
    var end = pageEnd(inTr(r.startContainer));
    if (!end || r.comparePoint(end.startContainer, end.startOffset) < 0) return;
    if (sel.focusNode === end.startContainer && sel.focusOffset === end.startOffset) return;
    sel.extend(end.startContainer, end.startOffset);
  }

  /* 112: they lie over the text. A drag whose point lands on one takes it for the chapter's start
     or end, and the selection flashes there: so while a selection is changing they are out of the
     way (html.selecting), and showBar brings them back once it rests. The page gets no touch events
     from a handle, so "resting" is all it can know. */
  /* 112: dragging upward on the phone, the selection's moving end lands for a frame or two far above
     (the page's top): a flash. The page can not stop the web view doing that, and putting the
     selection back would break the drag. So the book view paints the selection itself (CSS Custom
     Highlight, the web view's own paint is clear) and holds back a move to another line until it
     has stood for HOLD_MS (what stays beside it counts as the same): a flash is gone by then. */
  /*sel-paint*/
  var ownSel = !!(window.CSS && CSS.highlights && window.Highlight);
  var HOLD_MS = 40, painted = null, waiting = null, holdTimer = 0;
  if (ownSel) html.classList.add('ownsel');
  function selEnds(r) {   /* where it starts and ends on screen */
    var rs = r.getClientRects();
    return rs.length ? { left: rs[0].left, top: rs[0].top, bottom: rs[rs.length - 1].bottom } : null;
  }
  function farFrom(a, b) {
    var far = (parseFloat(getComputedStyle(content).lineHeight) || 32) * 0.5;
    return b.left < -1 || Math.abs(a.top - b.top) > far || Math.abs(a.bottom - b.bottom) > far;
  }
  function dropPaint() { clearTimeout(holdTimer); holdTimer = 0; waiting = null; }
  function paintNow(r, at) {
    dropPaint();
    painted = at;
    CSS.highlights.set('sel', new Highlight(r));
  }
  function paintSelection() {
    var s = window.getSelection(), r = s && s.rangeCount && !s.isCollapsed ? s.getRangeAt(0) : null;
    /* none, the scroll view, or one wholly outside the text (the footnote popup): the web view's */
    if (!paged || !r || !r.intersectsNode(content)) { dropPaint(); painted = null; CSS.highlights.delete('sel'); return; }
    var at = selEnds(r), copy = r.cloneRange();
    if (!at) return;
    if (painted && (!content.contains(r.commonAncestorContainer) || farFrom(painted, at))) {
      var same = waiting && !farFrom(waiting.at, at);
      waiting = { r: copy, at: at };
      if (!same) {
        clearTimeout(holdTimer);
        holdTimer = setTimeout(function () { holdTimer = 0; if (waiting) paintNow(waiting.r, waiting.at); }, HOLD_MS);
      }
    } else paintNow(copy, at);
  }
  /*sel-paint end*/

  var selTimer = null;
  document.addEventListener('selectionchange', function () {
    if (ownSel) paintSelection();
    var s = window.getSelection();
    var hasSel = !!s && !s.isCollapsed;
    document.documentElement.classList.toggle('selecting', hasSel);
    if (bridge.selState) bridge.selState(hasSel ? 1 : 0);
    clearTimeout(selTimer);
    selTimer = setTimeout(showBar, 250);
  });

  function atEnd() {
    if (paged) return page >= total - 1;
    return window.scrollY + window.innerHeight >= document.documentElement.scrollHeight - 4;
  }
  function atStart() {
    if (paged) return page <= 0;
    return window.scrollY <= 2;
  }

  /* ── read aloud: the chapter as sentences (live Ranges, so highlights added later do not break them) ── */
  var tts = null;
  var TTS_BLOCK = 'p, li, h1, h2, h3, h4, h5, h6, blockquote, dd, dt, td, th, figcaption, caption, pre, div, section, article, aside, header, footer, table';
  __OG_TTS_DECL__
  /* a sentence also ends with no space before a Korean letter or an opening quote (텍본 EPUBs);
     invisible spaces count as spaces; a long sentence is cut again at a comma or a space */
  /* headings (85): <br> inside joins the lines; a first line that is only the chapter's number
     (제3장 · 3장 · PART 1 · ⑥ …, same as ReadAloudText.LABEL) stays apart; the heading's last
     sentence ends with TTS_HEAD (not spoken, a longer pause after it) */
  var TTS_HEAD = '\u2063', TTS_H = 'h1, h2, h3, h4, h5, h6';
  function ttsLabel(t) {
    t = t.replace(/\s+/g, ' ').trim();
    var m = t.match(TTS_LABEL);
    return !!m && m.index === 0 && m[0].length === t.length;
  }
  function ttsSpace(c) { return /\s/.test(c) || /[\u200B-\u200D\u2060\uFEFF]/.test(c); }
  function ttsAfter(c) { return ttsSpace(c) || TTS_OPEN.indexOf(c) >= 0 || /[\uAC00-\uD7A3\u3131-\u318E]/.test(c); }
  /* note references are not read: a note link (any form), or a small raised number / mark */
  var skipCache = new Map();
  function ttsSkip(el) {
    if (skipCache.has(el)) return skipCache.get(el);
    var skip = false;
    var a = el.closest('a[href]');
    if (a && (isNoteRef(a) || /^[\[\(]?[0-9]{1,3}[\]\)]?$/.test((a.textContent || '').trim()))) skip = true;
    if (!skip) {
      var up = el.closest('sup') || el;
      var txt = (up.textContent || '').trim();
      if (txt.length <= 4 && /^[\[\(]?[0-9*†‡§¶a-z]{1,3}[\]\)]?$/i.test(txt)) {
        if (up.tagName === 'SUP') skip = true;
        else if (up !== content && up.parentNode) {
          /* raised or shrunk inline marks (books that style a span instead of using <sup>) */
          var cs = getComputedStyle(up), va = cs.verticalAlign;
          var small = parseFloat(cs.fontSize) < parseFloat(getComputedStyle(up.parentNode).fontSize) * 0.85;
          var lone = (up.parentNode.textContent || '').trim().length > txt.length;
          if (lone && (va === 'super' || va === 'top' || va === 'text-top' || (small && cs.display.indexOf('inline') === 0))) skip = true;
        }
      }
    }
    skipCache.set(el, skip);
    return skip;
  }
  function ttsBuild() {
    skipCache = new Map();
    var out = [], seg = null, shown = new Map(), labelBlk = null;
    function visible(el) {
      if (shown.has(el)) return shown.get(el);
      var v = el.getClientRects().length > 0;
      shown.set(el, v); return v;
    }
    function flush() {
      if (!seg) return;
      var s = seg.text, a = 0, before = out.length;
      function push(x, y) {
        while (x < y && ttsSpace(s.charAt(x))) x++;
        while (y > x && ttsSpace(s.charAt(y - 1))) y--;
        if (y <= x) return;
        var t = s.slice(x, y).replace(/[\u200B-\u200D\u2060\uFEFF]/g, '').replace(/\s+/g, ' ').trim();
        if (!/[0-9A-Za-z\u00C0-\u024F\u0370-\u03FF\u0400-\u04FF\u3040-\u30FF\u3400-\u9FFF\uAC00-\uD7A3\u2160-\u217B\u2460-\u249B\u3260-\u327B]/.test(t)) return;
        var r = document.createRange();
        var A = at(x, false), B = at(y, true);
        r.setStart(A.node, A.off); r.setEnd(B.node, B.off);
        out.push({ text: t, range: r });
      }
      function at(o, end) {
        var ns = seg.nodes;
        for (var k = 0; k < ns.length; k++) {
          var n = ns[k], len = n.node.nodeValue.length;
          if (o < n.start + len || (end && o === n.start + len)) return { node: n.node, off: Math.max(0, o - n.start) };
        }
        var last = ns[ns.length - 1];
        return { node: last.node, off: last.node.nodeValue.length };
      }
      /* a long sentence: cut at the last comma before TTS_LONG letters; at a space only past
         TTS_HARD with no comma (text with no sentence ends) — 2.9 */
      function piece(x, y) {
        while (y - x > TTS_LONG) {
          var lim = x + TTS_LONG, cut = -1, k;
          for (k = lim; k > x + TTS_MIN; k--) if (TTS_COMMA.indexOf(s.charAt(k - 1)) >= 0 && ttsSpace(s.charAt(k))) { cut = k; break; }
          if (cut < 0) {
            if (y - x <= TTS_HARD) break;
            for (k = lim; k > x + TTS_MIN; k--) if (ttsSpace(s.charAt(k))) { cut = k; break; }
          }
          if (cut < 0) cut = lim;
          if (y - cut < TTS_MIN) break;
          push(x, cut); x = cut;
        }
        push(x, y);
      }
      /* 89: "4장 목표에 미칠 때" — the number apart, with a heading's pause */
      if (seg.head) {
        var x0 = 0;
        while (x0 < s.length && ttsSpace(s.charAt(x0))) x0++;
        var lm = s.slice(x0).match(TTS_LEAD);
        if (lm && lm.index === 0) {
          var n0 = out.length;
          push(x0, x0 + lm[0].length);
          if (out.length > n0) out[out.length - 1].text += TTS_HEAD;
          a = x0 + lm[0].length;
        }
      }
      for (var i = a; i < s.length; i++) {
        if (TTS_END.indexOf(s.charAt(i)) < 0) continue;
        var j = i + 1;
        while (j < s.length && TTS_CLOSE.indexOf(s.charAt(j)) >= 0) j++;
        /* ‘네가 바로 그것이다.’와 · “…했다.”라고: a quoted sentence the line goes on from is not an end (2.10.x) */
        var quoted = false;
        for (var q = i + 1; q < j; q++) if (TTS_QEND.indexOf(s.charAt(q)) >= 0) quoted = true;
        if (quoted && j < s.length && /[\uAC00-\uD7A3]/.test(s.charAt(j))) continue;
        if (j >= s.length || ttsAfter(s.charAt(j))) { piece(a, j); a = j; i = j - 1; }
      }
      piece(a, s.length);
      if (seg.head && out.length > before) out[out.length - 1].text += TTS_HEAD;
      seg = null;
    }
    var w = document.createTreeWalker(content, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT, null), n;
    while ((n = w.nextNode())) {
      /* <br> ends a sentence (텍본 EPUBs put whole chapters in one <p> split by <br>) */
      if (n.nodeType === 1) {
        if (n.tagName !== 'BR') continue;
        /* in a heading: join, unless what came before is only a chapter number (85) */
        if (seg && seg.head && n.closest(TTS_H) && !(seg.lines === 0 && ttsLabel(seg.text))) { seg.text += ' '; seg.lines++; }
        else { if (seg && seg.head && n.closest(TTS_H)) labelBlk = seg.block; flush(); }
        continue;
      }
      var par = n.parentNode;
      if (!par || !par.closest) continue;
      if (par.closest('rt, rp, script, style, noscript')) continue;
      if (inTr(par)) continue;         /* 116: only the original is read */
      if (ttsSkip(par)) continue;      /* note numbers */
      if (!visible(par)) continue;
      var blk = par.closest(TTS_BLOCK) || content;
      if (!seg || seg.block !== blk) { flush(); seg = { block: blk, text: '', nodes: [], head: !!par.closest(TTS_H), lines: labelBlk === blk ? 1 : 0 }; }
      seg.nodes.push({ node: n, start: seg.text.length });
      seg.text += n.nodeValue;
    }
    flush();
    return out;
  }
  /* boxes behind sentence i, inside #book so they turn with the page (it scrolls sideways) */
  var ttsLayer = null;
  function ttsPaint(i) {
    if (!ttsLayer || ttsLayer.parentNode !== book) {
      ttsLayer = document.createElement('div'); ttsLayer.id = 'ttsbg'; book.appendChild(ttsLayer);
    }
    ttsLayer.innerHTML = '';
    var rs = tts[i].range.getClientRects(), bb = book.getBoundingClientRect(), prev = null;
    for (var k = 0; k < rs.length; k++) {
      var r = rs[k];
      if (r.width < 1 || r.height < 1) continue;
      /* a rect inside the one before (nested inline nodes) would darken the spot */
      if (prev && r.left >= prev.left - 0.5 && r.right <= prev.right + 0.5 && r.top >= prev.top - 0.5 && r.bottom <= prev.bottom + 0.5) continue;
      prev = r;
      var d = document.createElement('div');
      d.style.left = (r.left - bb.left + vp.scrollLeft) + 'px';
      d.style.top = (r.top - bb.top + book.scrollTop) + 'px';
      d.style.width = r.width + 'px';
      d.style.height = r.height + 'px';
      ttsLayer.appendChild(d);
    }
  }
  function ttsRect(i, last) {
    var rs = tts && tts[i] ? tts[i].range.getClientRects() : [];
    if (!rs.length) return null;
    return last ? rs[rs.length - 1] : rs[0];
  }
  function ttsShow(i) {
    var r = ttsRect(i, false);
    if (!r) return;
    if (paged) {
      /* the page the sentence starts on (same rule as links / highlights) */
      var p = Math.max(0, Math.min(total - 1, Math.floor((r.left + vp.scrollLeft + 1) / W())));
      var want = pendingTurn !== null ? pendingTurn : page;
      if (p !== want) {
        focusId = null; anchorId = null;
        /* hidden (screen off / another app): no animation, nothing would draw it */
        if (pendingTurn !== null) commitTurn();
        go(p, document.visibilityState !== 'hidden' && Math.abs(p - page) === 1);
      }
    } else {
      /* 105: the running head covers the top of the screen — with a small top margin a sentence
         under it (or under its fade) is out of view too */
      var head = document.getElementById('rhead').offsetHeight;
      var top = Math.max(padTop, head ? head + 8 : 0);
      var bottom = window.innerHeight - padBottom - 24;
      /* the last sentence on the screen — it runs off the bottom, or the next one would — goes up
         as it starts, so that what is read is always followed by what comes next */
      var end = ttsRect(i, true), next = ttsRect(i + 1, false);
      var last = end.bottom > bottom || (next !== null && next.bottom > bottom);
      if (r.top < top || (last && r.top > top + 48)) {
        window.scrollTo({ top: Math.max(0, window.scrollY + r.top - top - 40), behavior: 'smooth' });
      }
    }
  }

  /* ── 106: the same place when the view changes ────────────── */
  var ttsNow = -1, ttsAt = null;   /* the sentence marked; its range stays after reading ends */
  function headHeight() { return document.getElementById('rhead').offsetHeight; }
  /* on this screen or after it / on this screen */
  /* scroll: clear of the top line (the page's own, or the app's status line, as tall) */
  function fromScreen(r) { return paged ? r.left >= 0 : r.top >= Math.max(headHeight(), 30) - 2; }
  function onScreen(r) {
    return fromScreen(r) && (paged ? r.left < W() - 1 : r.top < window.innerHeight - padBottom);
  }
  /* the first letter at or after i that is drawn: { i, r } (spaces at a line's end are not) */
  function letter(node, i) {
    var g = document.createRange(), s = node.nodeValue;
    for (; i < s.length; i++) {
      if (/\s/.test(s.charAt(i))) continue;
      g.setStart(node, i); g.setEnd(node, i + 1);
      var rs = g.getClientRects();
      if (rs.length && rs[0].width > 0) return { i: i, r: rs[0] };
    }
    return null;
  }
  /* the sentence being read if its start is on screen, else the first letter on screen */
  function placeRange() {
    if (ttsAt) { var now = ttsAt.getClientRects(); if (now.length && onScreen(now[0])) return ttsAt; }
    var w = document.createTreeWalker(content, NodeFilter.SHOW_TEXT, null), n;
    while ((n = w.nextNode())) {
      if (!/\S/.test(n.nodeValue)) continue;
      var all = document.createRange(); all.selectNodeContents(n);
      var rs = all.getClientRects();
      if (!rs.length || !fromScreen(rs[rs.length - 1])) continue;   /* ends before the screen */
      var lo = 0, hi = n.nodeValue.length - 1;
      while (lo < hi) {
        var mid = (lo + hi) >> 1, c = letter(n, mid);
        if (c && !fromScreen(c.r)) lo = mid + 1; else hi = mid;
      }
      var first = letter(n, lo);
      if (!first) continue;
      if (!onScreen(first.r)) return null;      /* a picture fills the screen: keep the fraction */
      /* scroll view: the end of that line — where pages wrap a little differently, a line cut
         by a page break then opens the later page, where the rest of the screen is */
      var use = first;
      while (!paged) {
        var next = letter(n, use.i + 1);
        if (!next || next.r.top > first.r.top + first.r.height / 2) break;
        use = next;
      }
      var at = document.createRange(); at.setStart(n, use.i); at.setEnd(n, use.i + 1);
      return at;
    }
    return null;
  }

  var kept = null;   /* 116: { at, page }: the words the view was last changed at, until the page turns */
  function jumpToPlaceRange(at, fallbackFrac) {
    layout(fallbackFrac);
    var r = at ? at.getClientRects()[0] : null;
    if (r) {
      if (paged) go(Math.floor((r.left + vp.scrollLeft + 1) / W()));
      else {
        var head = headHeight();
        window.scrollTo(0, Math.max(0, window.scrollY + r.top - Math.max(padTop, head ? head + 8 : 0)));
        report();
      }
    }
  }
  window.Reader = {
    next: function () {
      if (atEnd()) { if (CFG.hasNext) bridge.edge(1, turnY); turnY = 0.5; return; }
      if (paged) go(page + 1, true); else window.scrollBy({ top: window.innerHeight * 0.9, behavior: 'smooth' });
    },
    prev: function () {
      if (atStart()) { if (CFG.hasPrev) bridge.edge(-1, turnY); turnY = 0.5; return; }
      if (paged) go(page - 1, true); else window.scrollBy({ top: -window.innerHeight * 0.9, behavior: 'smooth' });
    },
    setAnimate: function (on) { animate = !!on; turn = on ? 'slide' : 'none'; },
    setTurn: function (t) { turn = t; },
    jumpBy: function (k) { stopSlide(); page = Math.max(0, Math.min(total - 1, page + k)); vp.scrollLeft = page * W(); report(); },
    clearTtsHighlight: function () {
      var el = document.getElementById('og-tts-hl');
      if (el) el.innerHTML = '';
    },
    followText: function (sentence, fallbackFrac, shouldFollow) {
      var follow = shouldFollow !== false;
      var hl = document.getElementById('og-tts-hl');
      if (!hl && document.body) {
        hl = document.createElement('div');
        hl.id = 'og-tts-hl';
        hl.style.cssText = 'position:absolute;left:0;top:0;width:0;height:0;pointer-events:none;z-index:2;';
        document.body.appendChild(hl);
      }
      if (hl) hl.innerHTML = '';

      var full = (sentence || '').replace(/\s+/g, ' ').trim();
      var anchor = full.slice(0, 18);
      var range = null;
      if (anchor.length >= 3 && document.body) {
        var w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, null);
        var nodes = [];
        var n;
        while ((n = w.nextNode())) {
          if (n.parentElement && n.parentElement.closest('#og-tts-hl')) continue;
          nodes.push(n);
        }
        for (var i = 0; i < nodes.length; i++) {
          var raw = nodes[i].nodeValue || '';
          var norm = raw.replace(/\s+/g, ' ');
          var pos = norm.indexOf(anchor);
          if (pos >= 0) {
            var rawStart = raw.indexOf(anchor.slice(0, 6));
            if (rawStart < 0) rawStart = 0;
            range = document.createRange();
            range.setStart(nodes[i], Math.min(rawStart, raw.length));
            var rem = full.length - (norm.length - pos);
            var endNode = nodes[i];
            var endOff = raw.length;
            if (rem <= 0) {
              endOff = Math.min(raw.length, rawStart + full.length);
            } else {
              for (var j = i + 1; j < nodes.length && rem > 0; j++) {
                var nr = nodes[j].nodeValue || '';
                endNode = nodes[j];
                if (nr.length >= rem) { endOff = rem; rem = 0; }
                else { endOff = nr.length; rem -= nr.length; }
              }
            }
            range.setEnd(endNode, Math.min(endOff, (endNode.nodeValue || '').length));
            break;
          }
        }
      }

      function paintRange(r) {
        if (!hl || !r) return;
        hl.innerHTML = '';
        var rects = r.getClientRects();
        var ox = paged ? vp.scrollLeft : window.scrollX;
        var oy = paged ? vp.scrollTop : window.scrollY;
        var bg = dark ? 'rgba(245, 180, 40, 0.36)' : 'rgba(255, 196, 45, 0.45)';
        for (var k = 0; k < rects.length; k++) {
          var rc = rects[k];
          if (rc.width < 1 || rc.height < 1) continue;
          var box = document.createElement('div');
          box.style.cssText = 'position:absolute;left:' + (rc.left + ox - 2) + 'px;top:' + (rc.top + oy - 1) + 'px;width:' + (rc.width + 4) + 'px;height:' + (rc.height + 2) + 'px;background:' + bg + ';border-radius:4px;pointer-events:none;';
          hl.appendChild(box);
        }
      }

      if (range) {
        var firstRect = range.getClientRects()[0];
        if (firstRect && follow) {
          if (paged) {
            var tp = Math.max(0, Math.min(total - 1, Math.floor((firstRect.left + vp.scrollLeft + 1) / W())));
            if (tp !== page) {
              go(tp, true);
              setTimeout(function () { paintRange(range); }, 340);
              return;
            }
          } else {
            var head = headHeight();
            window.scrollTo({ top: Math.max(0, window.scrollY + firstRect.top - Math.max(padTop, head ? head + 8 : 0) - 40), behavior: 'smooth' });
            report();
          }
        }
        paintRange(range);
        return;
      }

      if (follow && typeof fallbackFrac === 'number' && isFinite(fallbackFrac)) {
        if (paged) {
          var fp = Math.max(0, Math.min(total - 1, Math.round(fallbackFrac * Math.max(0, total - 1))));
          if (fp !== page) go(fp, true);
        } else {
          var maxY = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
          window.scrollTo({ top: Math.round(fallbackFrac * maxY), behavior: 'smooth' });
          report();
        }
      }
    },
    setTheme: function (vars, d) {
      for (var k in vars) html.style.setProperty(k, vars[k]);
      var bg = vars['--bg'] || '';
      var fg = vars['--fg'] || '';
      html.style.backgroundColor = bg;
      if (document.body) {
        document.body.style.backgroundColor = bg;
        document.body.style.color = fg;
      }
      html.classList.toggle('dark', !!d); dark = !!d;
    },
    commitTurn: function () { commitTurn(); },
    cancelTurn: function () { clearTimeout(turnTimer); pendingTurn = null; },
    stepTurn: function (d) { clearTimeout(turnTimer); pendingTurn = null; go(page + d, false); },
    revertTurn: function (d) { clearTimeout(turnTimer); if (pendingTurn !== null) { pendingTurn = null; } else { go(page - d, false); } },
    /* 104: back, full screen, closes only what lies on the page — a selection, else the note popup
       (a highlight's kept start stays: pages are being turned to find its end) */
    back: function () {
      if (currentSelection() || noteSelection()) {
        window.getSelection().removeAllRanges(); bar.style.display = 'none';
        if (hlStart) refreshStrip();
      } else if (popOpen()) closePop();
    },
    setWeight: function (w) { html.setAttribute('data-w', String(w || 0)); },
    setSpread: function (on) {
      if (spread === !!on) return;
      /* 116: facing 대역 and the one-page one differ in length: open at the same words (by the
         fraction, as ever, when the window itself is changing size: nothing can be measured then) */
      var words = TRP && paged && Math.abs(W() - laidW) < 0.5;
      if (words) { if (pendingTurn !== null) commitTurn(); stopSlide(); }
      var at = words ? (kept && kept.page === page ? kept.at : placeRange()) : null, f = fraction();
      if (at) { focusId = null; anchorId = null; }
      spread = !!on; layout(f);
      var r = at ? at.getClientRects()[0] : null;
      if (r) { go(Math.floor((r.left + vp.scrollLeft + 1) / W())); kept = { at: at, page: page }; }
      if (tts && tts[ttsNow]) ttsPaint(ttsNow);
    },
    setFontFamily: function (stack, href) {
      var at = placeRange(), f = fraction();
      if (href && !document.querySelector('link[data-font="' + href + '"]')) {
        var l = document.createElement('link');
        l.rel = 'stylesheet'; l.href = href; l.setAttribute('data-font', href);
        document.head.appendChild(l);
      }
      html.style.setProperty('--font', stack);
      jumpToPlaceRange(at, f);
      /* web fonts arrive asynchronously and change the flow */
      setTimeout(function () { jumpToPlaceRange(at, f); }, 350);
      setTimeout(function () { jumpToPlaceRange(at, f); }, 1200);
      if (document.fonts && document.fonts.ready) document.fonts.ready.then(function () { jumpToPlaceRange(at, f); });
    },
    setFont: function (px) {
      var at = placeRange(), f = fraction();
      html.style.setProperty('--fs', px + 'px');
      jumpToPlaceRange(at, f);
    },
    setLineHeight: function (lh) {
      var at = placeRange(), f = fraction();
      html.style.setProperty('--lh', String(lh));
      jumpToPlaceRange(at, f);
    },
    setMode: function (m) {
      var at = placeRange(), f = fraction();
      paged = (m === 'page');
      html.classList.toggle('paged', paged);
      jumpToPlaceRange(at, f);
    },
    /* 106: read aloud's scroll view and back — unlike setMode, opens at the same words */
    setView: function (m) {
      if ((m === 'page') === paged) return;
      if (pendingTurn !== null) commitTurn();
      stopSlide();
      var at = placeRange(), f = fraction();
      focusId = null; anchorId = null;
      paged = (m === 'page');
      html.classList.toggle('paged', paged);
      jumpToPlaceRange(at, f);
      if (tts && tts[ttsNow]) ttsPaint(ttsNow); else ttsAt = null;
    },
    setInsets: function (t, b, l, r) {
      var at = placeRange(), f = fraction();
      padTop = t; padBottom = b;
      if (l !== undefined) { padL = l; padR = r; }
      jumpToPlaceRange(at, f);
    },
    goFraction: function (f) { layout(f); },
    setHead: function (v) { document.getElementById('rhead').style.display = v ? '' : 'none'; },
    goAnchor: function (id) { anchorId = id; if (!goAnchor()) report(); },
    /* read aloud: this chapter's sentences and the first one on the page on screen */
    ttsList: function (matchText, frac) {
      tts = ttsBuild();
      ttsNow = -1; ttsAt = null;
      var start = tts.length;
      if (typeof matchText === 'string' && matchText) {
        /* after reading on from the file (screen off): the same sentence, nearest that place */
        var norm = function (t) { return t.replace(/\s+/g, ' ').trim(); };
        var want = norm(matchText), best = -1, bestD = 2, n = tts.length || 1;
        for (var k = 0; k < tts.length; k++) {
          if (norm(tts[k].text) !== want) continue;
          var d = Math.abs(k / n - (frac || 0));
          if (d < bestD) { bestD = d; best = k; }
        }
        if (best < 0) best = Math.min(tts.length - 1, Math.max(0, Math.round((frac || 0) * tts.length)));
        if (best >= 0) { ttsShow(best); return { start: best, items: tts.map(function (x) { return x.text; }) }; }
      }
      for (var i = 0; i < tts.length; i++) {
        var r = ttsRect(i, true);
        if (!r) continue;
        if (paged ? r.right > 1 : r.bottom > padTop) { start = i; break; }
      }
      return { start: start, items: tts.map(function (x) { return x.text; }) };
    },
    ttsMark: function (i) {
      if (!tts || !tts[i]) return;
      ttsNow = i; ttsAt = tts[i].range;
      ttsPaint(i);
      ttsShow(i);
    },
    ttsClear: function () {
      if (ttsLayer) ttsLayer.innerHTML = '';
      tts = null; ttsNow = -1;
    },
    /* 지금 소제목 (2.9): of these anchor ids (in 목차 order; '' = the file's start), the last one
       already on or before the page on screen; -1 if none */
    sectionAt: function (ids) {
      var last = -1;
      for (var i = 0; i < ids.length; i++) {
        if (!ids[i]) { last = i; continue; }
        var el = document.getElementById(ids[i]);
        if (!el) continue;
        var r = el.getBoundingClientRect();
        if (paged ? r.left < window.innerWidth - 1 : r.top < window.innerHeight * 0.5) last = i;
      }
      return last;
    },
    /* a few words from the top of the page on screen (bookmark label) */
    pageText: function () {
      try {
        /* 116: facing 대역 names it by the original's words */
        var r = pairspread ? pageStart(false) || pageStart(true) : document.caretRangeFromPoint(padL + 6, padTop + 14);
        var start = r && content.contains(r.startContainer) ? r.startContainer : null;
        var origOnly = pairspread && !!start && !inTr(start);
        var w = document.createTreeWalker(content, NodeFilter.SHOW_TEXT, null), n, out = '';
        if (start) { w.currentNode = start; out = (start.nodeType === 3 ? start.nodeValue.slice(r.startOffset) : ''); }
        while (out.replace(/\s+/g, ' ').trim().length < 70 && (n = w.nextNode())) if (!(origOnly && inTr(n))) out += n.nodeValue;
        return out.replace(/\s+/g, ' ').trim().slice(0, 70);
      } catch (e) { return ''; }
    },
    removeHighlight: function (id) { var f = fraction(); removeHighlight(id); if (paged) layout(f); }
  };

  /* links: same-chapter anchors jump here, everything else goes to the app */
  function followLink(abs) {
    var hash = abs.indexOf('#') >= 0 ? abs.slice(abs.indexOf('#') + 1) : '';
    if (abs.split('#')[0] === CFG.docUrl.split('#')[0]) {
      /* the app keeps where we were, to offer the way back */
      if (hash) { bridge.jump(); window.Reader.goAnchor(decodeURIComponent(hash)); }
      return;
    }
    bridge.link(abs);
  }

  /* ── footnotes: a note reference opens a popup instead of jumping away ── */
  var pop = document.getElementById('notepop'), popBody = pop.querySelector('.nbody'), popHref = null;
  function popOpen() { return pop.style.display === 'block'; }
  function closePop() { pop.style.display = 'none'; popHref = null; if (bridge.popState) bridge.popState(0); }
  document.getElementById('nclose').addEventListener('click', function (e) { e.preventDefault(); closePop(); });
  document.getElementById('ngo').addEventListener('click', function (e) {
    e.preventDefault(); var h = popHref; closePop(); if (h) followLink(h);
  });
  function typeOf(el) { return ((el.getAttribute('epub:type') || '') + ' ' + (el.getAttribute('role') || '')).toLowerCase(); }
  /* 110: the paragraph's words for matching: a line break counts as a space */
  function trText(b) {
    var out = '', w = document.createTreeWalker(b, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT, null), n;
    while ((n = w.nextNode())) {
      if (n.nodeType === 3) out += n.nodeValue;
      else if (n.nodeName === 'BR') out += ' ';
    }
    return out;
  }
  function trKey(t) {
    return (t || '').replace(/[\u200B-\u200D\u2060\uFEFF]/g, '').replace(/[\s\u00A0\u3000]+/g, ' ').trim();
  }
  function trPut(b, t) {
    var pics = [], notes = [], seenText = false;
    var w = document.createTreeWalker(b, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT, null), n;
    while ((n = w.nextNode())) {
      if (n.nodeType === 3) { if (n.nodeValue.trim()) seenText = true; continue; }
      if (/^(IMG|SVG|IMAGE|VIDEO|svg)$/.test(n.nodeName)) pics.push({ el: n, before: !seenText });
      else if (n.nodeName === 'A' && isNoteRef(n)) notes.push(n);
    }
    pics = pics.filter(function (p) { return !pics.some(function (q) { return q !== p && q.el.contains(p.el); }); });
    pics.forEach(function (p) { if (p.el.parentNode) p.el.parentNode.removeChild(p.el); });
    notes.forEach(function (a) { if (a.parentNode) a.parentNode.removeChild(a); });
    while (b.firstChild) b.removeChild(b.firstChild);
    trSpeaks(b);
    pics.forEach(function (p) { if (p.before) b.appendChild(p.el); });
    var at = 0;
    notes.forEach(function (a) {
      var mark = trKey(a.textContent), hit = -1;
      if (mark && !/\p{L}/u.test(mark)) {
        var esc = mark.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
        var m = new RegExp('(?<![0-9])' + esc + '(?![0-9])').exec(t.slice(at));
        if (m) hit = at + m.index;
      }
      if (hit < 0) return;
      b.appendChild(document.createTextNode(t.slice(at, hit)));
      b.appendChild(a);
      at = hit + mark.length;
      a.__placed = true;
    });
    b.appendChild(document.createTextNode(t.slice(at)));
    notes.forEach(function (a) { if (!a.__placed) b.appendChild(a); });
    pics.forEach(function (p) { if (!p.before) b.appendChild(p.el); });
  }
  /* 116 대역: the translation under [b], as the same kind of block (the book's look for it), without
     its id; pictures and note links stay in the original, a note's number is plain text here */
  function trUnder(b, t) {
    var c = b.cloneNode(false);
    c.removeAttribute('id');
    c.classList.add('og-tr');
    c.textContent = t;
    trSpeaks(c);
    b.parentNode.insertBefore(c, b.nextSibling);
  }
  /* a translated block is in the translation's language (letter shapes, where lines may break) */
  function trSpeaks(el) { if (CFG.trLang) el.setAttribute('lang', CFG.trLang); }
  function isNoteRef(a) {
    if (/noteref/.test(typeOf(a))) return true;
    var href = a.getAttribute('href') || '';
    if (href.indexOf('#') < 0) return false;
    var txt = (a.textContent || '').trim();
    if ((a.closest('sup') || a.querySelector('sup')) && txt.length <= 6) return true;
    return /^[\[\(（〔]?(\d{1,3}|[a-z]|[*†‡§¶]+|주\s?\d{0,3})[\]\)）〕]?$/i.test(txt);
  }
  /* the text of a note: the element with that id, or the paragraph / list item around an empty anchor */
  function noteHtml(doc, id) {
    var el = doc.getElementById(id) || doc.getElementsByName(id)[0];
    if (!el) return null;
    var box = el;
    var blocks = 'aside, li, p, dd, div, section, blockquote, td';
    if (!el.matches(blocks) || (el.textContent || '').trim().length < 2) box = el.closest(blocks) || el.parentNode || el;
    if (box.classList.contains('og-pair')) box = box.firstChild;   /* 116: the original, not the pair */
    if ((box.textContent || '').trim().length < 2) return null;
    var c = box.cloneNode(true);
    c.querySelectorAll('script, style').forEach(function (x) { x.remove(); });
    c.querySelectorAll('a').forEach(function (x) {
      var t = typeOf(x), s = (x.textContent || '').trim();
      var href = x.getAttribute('href') || '';
      if (/backlink/.test(t) || /^[↩↑⤴︎]/.test(s) || /^(돌아가기|back)$/i.test(s)) x.remove();
      else {
        if (/^(https?:|mailto:)/i.test(href)) x.setAttribute('data-url', href);
        x.removeAttribute('href');
      }
    });
    c.querySelectorAll('[id], [class], [style]').forEach(function (x) {
      x.removeAttribute('id'); x.removeAttribute('class'); x.removeAttribute('style');
    });
    return c.innerHTML.trim();
  }
  function showNote(html, href) {
    popBody.innerHTML = html; popHref = href;
    try { linkify(popBody); } catch (e) {}
    /* sizes in px from the window: 52vh can resolve to 0 in a WebView laid out late,
       which squeezed the popup to its padding (one cut line, no buttons) */
    var vh = window.innerHeight || document.documentElement.clientHeight || 600;
    var bottom = Math.max(72, padBottom + 24);
    pop.style.bottom = bottom + 'px';
    pop.style.setProperty('max-height', Math.max(160, Math.min(vh * 0.6, vh - bottom - Math.max(72, padTop))) + 'px', 'important');
    pop.style.setProperty('height', 'auto', 'important');
    pop.style.display = 'block'; pop.scrollTop = 0;
    if (bridge.popState) bridge.popState(1);
  }
  function tryNote(a, abs) {
    var hash = abs.indexOf('#') >= 0 ? decodeURIComponent(abs.slice(abs.indexOf('#') + 1)) : '';
    if (!hash) return false;
    if (abs.split('#')[0] === CFG.docUrl.split('#')[0]) {
      var h = noteHtml(document, hash);
      if (!h) return false;
      showNote(h, abs); return true;
    }
    /* a note in another file of the book: read it without leaving the page */
    fetch(abs.split('#')[0]).then(function (r) { return r.text(); }).then(function (t) {
      var d = new DOMParser().parseFromString(t, 'text/html');
      var h = noteHtml(d, hash);
      if (h) showNote(h, abs); else followLink(abs);
    }).catch(function () { followLink(abs); });
    return true;
  }

  document.addEventListener('click', function (e) {
    if (popOpen() && pop.contains(e.target)) {
      var u = e.target.closest && e.target.closest('#notepop a[data-url]');
      if (u && !noteSelection()) { e.preventDefault(); bridge.link(u.getAttribute('data-url')); }
      return;
    }
    var a = e.target.closest && e.target.closest('a[href]');
    if (!a || !content.contains(a)) return;
    e.preventDefault();
    var abs = a.href || '';
    if (isNoteRef(a) && tryNote(a, abs)) return;
    followLink(abs);
  }, true);

  /* taps and swipes */
  var sx = 0, sy = 0, st = 0;
  var dragTurn = null, dragAxis = 'x';   /* a curl/cover being dragged with the finger */
  var slideDrag = false, slideStartScroll = 0;
  /* pictures open in the zoom viewer on a long press; a short tap on them pages / shows the bar like anywhere else */
  var pressTimer = null, pressOpened = false;
  function imageAt(target) {
    return target && target.closest && (target.closest('#content img') || target.closest('#content image'));
  }
  function openImage(img) {
    var src = img.currentSrc || img.src || '';
    if (!src && img.href && img.href.baseVal !== undefined) src = new URL(img.href.baseVal, document.baseURI).href;
    if (!src) src = new URL(img.getAttribute('xlink:href') || img.getAttribute('href') || '', document.baseURI).href;
    bridge.openImage(src);
  }
  document.addEventListener('contextmenu', function (e) { if (imageAt(e.target)) e.preventDefault(); });
  document.addEventListener('touchstart', function (e) {
    focusId = null; anchorId = null;
    var t = e.touches[0]; sx = t.clientX; sy = t.clientY; st = Date.now();
    slideDrag = false;
    slideStartScroll = page * W();
    pressOpened = false;
    clearTimeout(pressTimer);
    var img = e.touches.length === 1 ? imageAt(e.target) : null;
    if (img) pressTimer = setTimeout(function () {
      if (dragTurn !== null || slideDrag || currentSelection()) return;
      pressOpened = true;
      openImage(img);
    }, 500);
  }, { passive: true });
  document.addEventListener('touchmove', function (e) {
    var m = e.touches[0];
    if (Math.abs(m.clientX - sx) > 10 || Math.abs(m.clientY - sy) > 10) clearTimeout(pressTimer);
    if (popOpen()) return;
    var dx = m.clientX - sx, dy = m.clientY - sy;
    if (paged && turn === 'slide') {
      if (!slideDrag) {
        if (Math.abs(dx) < 10 || Math.abs(dx) < Math.abs(dy) * 1.15 || currentSelection()) return;
        slideDrag = true;
        stopSlide();
      }
      var maxScroll = Math.max(0, (total - 1) * W());
      var raw = slideStartScroll - dx;
      if (raw < 0) raw = raw * 0.25;
      else if (raw > maxScroll) raw = maxScroll + (raw - maxScroll) * 0.25;
      vp.scrollLeft = Math.max(0, Math.min(maxScroll, raw));
      return;
    }
    if (!paged || turn === 'curl' || turn === 'cover' || !window.Oasis || !window.Oasis.dragStart) return;
    if (!dragTurn) {
      var vh = window.innerHeight || H();
      if (sy > vh - 32) return;
      var horiz = Math.abs(dx) >= 6 && Math.abs(dx) >= Math.abs(dy) * 1.15;
      var vert = sy >= 36 && sy <= vh - 48 && Math.abs(dy) >= 6 && Math.abs(dy) >= Math.abs(dx) * 1.15;
      if ((!horiz && !vert) || currentSelection()) return;
      dragAxis = vert ? 'y' : 'x';
      var dir = (vert ? dy : dx) < 0 ? 1 : -1;
      var p = page + dir;
      var isEdge = (p < 0 && CFG.hasPrev) || (p > total - 1 && CFG.hasNext);
      if ((!isEdge && (p < 0 || p > total - 1)) || pendingTurn !== null) return;
      dragTurn = dir;
      pendingTurn = isEdge ? -1 : p;
      clearTimeout(turnTimer);
      window.Oasis.dragStart(
        dir,
        sy / window.innerHeight,
        vert ? (window.innerHeight || H()) : W(),
        isEdge ? 1 : 0,
        vert ? sy : sx,
        vert ? 1 : 0
      );
    }
    window.Oasis.dragMove(m.clientX, m.clientY);
  }, { passive: true });
  document.addEventListener('touchend', function (e) {
    var t = e.changedTouches[0];
    clearTimeout(pressTimer);
    if (pressOpened) { pressOpened = false; return; }   /* the long press already opened the picture */
    if (popOpen()) {
      if (!pop.contains(e.target) && !bar.contains(e.target) && dragTurn === null) closePop();
      if (dragTurn === null) return;
    }
    if (dragTurn !== null) {
      var delta = dragAxis === 'y' ? (t.clientY - sy) : (t.clientX - sx);
      dragTurn = null;
      dragAxis = 'x';
      if (pendingTurn === -1) pendingTurn = null;
      window.Oasis.dragEnd(delta, delta / Math.max(1, Date.now() - st));
      return;
    }
    var dx = t.clientX - sx, dy = t.clientY - sy;
    turnY = Math.max(0, Math.min(1, ((sy + t.clientY) / 2) / window.innerHeight));
    if (slideDrag) {
      slideDrag = false;
      var vx = dx / Math.max(1, Date.now() - st);
      var w = W();
      if (dx < -w * 0.22 || vx < -0.35) {
        if (page < total - 1) go(page + 1, true);
        else { slideTo(page * w); if (CFG.hasNext) bridge.edge(1, turnY); }
      } else if (dx > w * 0.22 || vx > 0.35) {
        if (page > 0) go(page - 1, true);
        else { slideTo(page * w); if (CFG.hasPrev) bridge.edge(-1, turnY); }
      } else {
        slideTo(page * w);
      }
      return;
    }
    var target = e.target;
    if (target.closest && target.closest('#hlbar')) return;
    if (target.closest && target.closest('#hlstrip')) return;
    if (target.closest && target.closest('#chapnav')) return;
    if (currentSelection()) return;                 /* selecting text: don't page */
    var isTap = Math.abs(dx) < 10 && Math.abs(dy) < 10 && Date.now() - st < 400;
    /* the strip with the chapter title at the top always brings up the bar */
    if (isTap && sy < Math.max(padTop, 44)) { bridge.tap(); return; }
    var mark = target.closest && target.closest('mark.hl');
    if (mark && isTap) { bridge.tapHighlight(mark.getAttribute('data-hl')); return; }
    if (target.closest && target.closest('a')) return;
    turnY = Math.max(0, Math.min(1, ((sy + t.clientY) / 2) / window.innerHeight));
    if (paged && turn !== 'cover' && turn !== 'curl' && Math.abs(dx) > 50 && Math.abs(dx) > Math.abs(dy) * 1.5) {
      if (dx < 0) window.Reader.next(); else window.Reader.prev();
      return;
    }
    if (paged && turn !== 'cover' && turn !== 'curl' && Math.abs(dy) > 45 && Math.abs(dy) > Math.abs(dx) * 1.3 && sy >= 36 && sy <= (window.innerHeight || H()) - 48) {
      if (dy < 0) window.Reader.next(); else window.Reader.prev();
      return;
    }
    if (isTap) {
      var x = t.clientX / W();
      if (paged && x < 0.3) window.Reader.prev();
      else if (paged && x > 0.7) window.Reader.next();
      else bridge.tap();
    }
  });
  function cancelActiveTouch() {
    clearTimeout(pressTimer);
    pressOpened = false;
    if (dragTurn !== null) {
      dragTurn = null;
      dragAxis = 'x';
      if (pendingTurn === -1) pendingTurn = null;
      if (window.Oasis && window.Oasis.dragEnd) window.Oasis.dragEnd(0, 0);
    }
    if (slideDrag) {
      slideDrag = false;
      slideTo(page * W());
    }
  }
  document.addEventListener('touchcancel', cancelActiveTouch);
  window.addEventListener('blur', cancelActiveTouch);

  /* 102: a mouse. The WebView gives a mouse no touch events, only pointer/mouse ones, so a click
     is judged here with the same zones as a finger tap (edges 30% turn, middle or top strip bring
     the bars). A drag selects text (no page turn). Fingers keep the touch path above. */
  var mx = 0, my = 0, mdown = false;
  document.addEventListener('pointerdown', function (e) {
    if (e.pointerType !== 'mouse' || e.button !== 0) return;
    mdown = true; mx = e.clientX; my = e.clientY;
  }, true);
  document.addEventListener('pointerup', function (e) {
    if (e.pointerType !== 'mouse' || e.button !== 0 || !mdown) return;
    mdown = false;
    var target = e.target;
    if (popOpen()) {
      if (!pop.contains(target) && !bar.contains(target)) closePop();
      return;
    }
    if (target.closest && (target.closest('#hlbar') || target.closest('#hlstrip') || target.closest('#chapnav'))) return;
    if (Math.abs(e.clientX - mx) > 6 || Math.abs(e.clientY - my) > 6) return;   /* dragged: selecting text */
    if (currentSelection()) return;
    if (my < Math.max(padTop, 44)) { bridge.tap(); return; }
    var mark = target.closest && target.closest('mark.hl');
    if (mark) { bridge.tapHighlight(mark.getAttribute('data-hl')); return; }
    if (target.closest && target.closest('a')) return;
    turnY = Math.max(0, Math.min(1, my / window.innerHeight));
    var x = e.clientX / W();
    if (paged && x < 0.3) window.Reader.prev();
    else if (paged && x > 0.7) window.Reader.next();
    else bridge.tap();
  });

  /* 102: the mouse wheel — book view turns one page per wheel move (a trackpad's long fling
     counts once: it must rest 250ms before the next turn); scroll view scrolls. Inside the note
     popup the popup scrolls by itself. */
  var wheelLast = 0;
  document.addEventListener('wheel', function (e) {
    if (popOpen() && pop.contains(e.target)) return;
    var d = Math.abs(e.deltaY) >= Math.abs(e.deltaX) ? e.deltaY : e.deltaX;
    var unit = e.deltaMode === 1 ? 40 : e.deltaMode === 2 ? window.innerHeight : 1;
    e.preventDefault();
    if (!paged) { window.scrollBy(0, e.deltaY * unit); return; }
    var now = Date.now(), idle = now - wheelLast;
    wheelLast = now;
    if (idle < 250 || Math.abs(d) < 1) return;
    turnY = 0.5;
    if (d > 0) window.Reader.next(); else window.Reader.prev();
  }, { passive: false });

  var scrollTimer = null;
  window.addEventListener('scroll', function () {
    if (paged) return;
    clearTimeout(scrollTimer);
    scrollTimer = setTimeout(report, 150);
  });

  var resizeTimer = null;
  window.addEventListener('resize', function () {
    var f = fraction();
    clearTimeout(resizeTimer);
    resizeTimer = setTimeout(function () { layout(f); }, 120);
  });

  /* 110 번역해서 읽기: each leaf block whose words are in CFG.tr gets the translation. The words
     are matched as ChapterTranslator.key matches them (trKey), so this must stay the same rule.
     Pictures stay where they were (before or after the words); a note number goes back where its
     number is in the translation, or at the end. Blocks not found are told to the app, which
     leaves out those already in the book's language and translates the rest.
     116 대역: the block stays as it is and the translation goes under it. */
  (function translatePage() {
    if (!TR) return;
    var leaf = TTS_BLOCK, missing = [], bs = content.querySelectorAll(leaf);
    for (var i = 0; i < bs.length; i++) {
      var b = bs[i];
      if (b.querySelector(leaf) || b.closest('pre, svg, table')) continue;
      var k = trKey(trText(b));
      if (!k) continue;
      var t = CFG.tr[k];
      if (t == null) { if (/\p{L}/u.test(k) && missing.length < 300) missing.push(k); continue; }
      if (TRP) trUnder(b, t); else trPut(b, t);
    }
    if (missing.length && bridge.trMissing) bridge.trMissing(JSON.stringify(missing));
  })();

  /* long unbroken tokens (URLs, emails) may break anywhere; otherwise justify
     stretches the previous line into a big gap */
  (function breakLongTokens() {
    var re = /[^\s]{24,}/g, w = document.createTreeWalker(content, NodeFilter.SHOW_TEXT, null), list = [], n;
    while ((n = w.nextNode())) {
      re.lastIndex = 0;
      if (n.parentNode && n.parentNode.closest && n.parentNode.closest('svg, pre, code')) continue;
      if (re.test(n.nodeValue)) list.push(n);
    }
    list.forEach(function (node) {
      var text = node.nodeValue, frag = document.createDocumentFragment(), last = 0, m;
      re.lastIndex = 0;
      while ((m = re.exec(text))) {
        if (m.index > last) frag.appendChild(document.createTextNode(text.slice(last, m.index)));
        var sp = document.createElement('span'); sp.className = 'brk'; sp.textContent = m[0];
        frag.appendChild(sp);
        last = m.index + m[0].length;
      }
      if (last < text.length) frag.appendChild(document.createTextNode(text.slice(last)));
      node.parentNode.replaceChild(frag, node);
    });
  })();

  /* existing highlights, first layout, re-layout as images and fonts load */
  CFG.highlights.forEach(applyHighlight);
  /* opened from search: mark the match, open at it (like a highlight from the list), clear it later */
  if (CFG.find) (function markFind() {
    var idx = textIndex();
    var F = collapse(idx.full), low = F.s.toLowerCase();
    var q = collapse(CFG.find).s.trim().toLowerCase();
    if (!q) return;
    var at = -1, from = 0;
    for (var n = 0; n <= CFG.findNth; n++) { at = low.indexOf(q, from); if (at < 0) break; from = at + 1; }
    if (at < 0) at = low.indexOf(q);
    if (at < 0) return;
    wrapRange(idx, F.map[at], F.map[at + q.length - 1] + 1, '__find', '#ffca28');
    var marks = content.querySelectorAll('mark[data-hl="__find"]');
    for (var i = 0; i < marks.length; i++) marks[i].className = 'find';
    focusId = '__find';
    setTimeout(function () {
      var f = fraction();
      var ms = content.querySelectorAll('mark[data-hl="__find"]');
      for (var j = 0; j < ms.length; j++) {
        var m = ms[j], par = m.parentNode;
        while (m.firstChild) par.insertBefore(m.firstChild, m);
        par.removeChild(m); par.normalize();
      }
      if (focusId === '__find') focusId = null;
      if (paged) layout(f);
    }, 8000);
  })();
  /* 94: a book that sets its sub-headings or list items smaller than the text (▶ 소제목, ⑥ …):
     blocks at 75~95% of the text's size go up to it, whatever their length (#2.10: an 80-letter
     limit left the long ▶ items small). Smaller still is fine print (copyright, sources) and stays;
     so do notes, tables, captions, small and ruby. */
  (function liftHeads() {
    if (!CFG.liftHeads) return;
    var base = parseFloat(getComputedStyle(content).fontSize) || 16;
    var bs = content.querySelectorAll('h1, h2, h3, h4, h5, h6, p, div, li, dt');
    for (var i = 0; i < bs.length; i++) {
      var b = bs[i];
      if (b.closest('aside, table, figure, figcaption, small, sup, sub, rt, nav, [epub\\:type~="footnote"], [epub\\:type~="endnote"], .footnote, .note')) continue;
      if (b.querySelector('p, div, li, table, img, svg')) continue;
      if (!(b.textContent || '').trim()) continue;
      var fs = parseFloat(getComputedStyle(b).fontSize);
      if (fs && fs < base * 0.95 && fs >= base * 0.75) b.style.setProperty('font-size', base + 'px', 'important');
      /* or the small size sits on a span inside the line */
      var ins = b.querySelectorAll('span, b, strong, em, i, font');
      for (var k = 0; k < ins.length; k++) {
        if (ins[k].closest('sup, sub, rt, small')) continue;
        var f2 = parseFloat(getComputedStyle(ins[k]).fontSize);
        if (f2 && f2 < base * 0.95 && f2 >= base * 0.75) ins[k].style.setProperty('font-size', base + 'px', 'important');
      }
    }
  })();
  /* 101: a box of text floated to one side (a pull quote: "선택하라. 지금 필요한 건 …") makes the
     page look like two columns on a phone. Text boxes come out of the float and sit full width
     between the paragraphs, their lines and borders kept; floated pictures stay as they are. */
  (function unfloat() {
    var els = content.querySelectorAll('div, aside, p, blockquote, section, table, span');
    for (var i = 0; i < els.length; i++) {
      var e = els[i], cs = getComputedStyle(e);
      if (cs.cssFloat === 'none' || !cs.cssFloat) continue;
      if (e.querySelector('img, svg, image, video')) continue;
      if (!(e.textContent || '').trim()) continue;
      e.style.setProperty('float', 'none', 'important');
      e.style.setProperty('width', 'auto', 'important');
      e.style.setProperty('max-width', '100%', 'important');
      e.style.setProperty('margin-left', '0', 'important');
      e.style.setProperty('margin-right', '0', 'important');
      if (cs.display === 'inline') e.style.setProperty('display', 'block', 'important');
    }
  })();
  /* 116 대역: a block and its translation go into a box of their own, which facing pages split
     into two halves (CSS, html.pairspread); anywhere else the box changes nothing. It has no text
     of its own, so places stay the original's. After the passes above, which look at blocks. List
     items, table cells, terms and captions stay as they are. */
  (function wrapPairs() {
    if (!TRP) return;
    [].forEach.call(content.querySelectorAll('.og-tr'), function (t) {
      if (/^(LI|TD|TH|DT|DD|CAPTION|FIGCAPTION)$/i.test(t.tagName)) return;
      var b = t.previousSibling, box = document.createElement('div');
      box.className = 'og-pair';
      b.parentNode.insertBefore(box, b);
      box.appendChild(b);
      box.appendChild(t);
    });
  })();
  layout(CFG.start);
  /* the app may go on from here (read aloud continues into this chapter) */
  setTimeout(function () { if (bridge.ready) bridge.ready(); }, 250);
  for (var j = 0; j < imgs.length; j++) {
    if (!imgs[j].complete) imgs[j].addEventListener('load', function () { layout(); });
  }
  window.addEventListener('load', function () { layout(); });
  if (document.fonts && document.fonts.ready) document.fonts.ready.then(function () { layout(); });
})();
