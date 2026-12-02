// Orbrisa Reader – finds the main article on the current page and returns it as JSON.
// Runs inside the page via stringByEvaluatingJavaScriptFromString; the last expression is the result.
(function () {
  try {
    var MAX_BLOCKS = 400;
    var SKIP = 'nav,aside,footer,header,form,button,select,noscript,script,style,svg,figcaption,[role="navigation"],[role="banner"],[role="contentinfo"],[aria-hidden="true"],.share,.social,.related,.comments,.comment,.newsletter,.advert,.ad,.ads,.promo,.cookie,.paywall';

    // Pages that keep the post in a same-origin frame (Naver blog #mainFrame, Naver cafe #cafe_main, or any
    // frame covering most of the window) are read from inside the frame.
    var doc = document;
    (function () {
      var frames = document.querySelectorAll('iframe#mainFrame, iframe#cafe_main, iframe');
      for (var f = 0; f < frames.length; f++) {
        var r = frames[f].getBoundingClientRect();
        var named = frames[f].id === 'mainFrame' || frames[f].id === 'cafe_main';
        if (!named && (r.width < window.innerWidth * 0.5 || r.height < window.innerHeight * 0.5)) { continue; }
        try {
          var inner = frames[f].contentDocument;
          if (inner && inner.body && (inner.body.innerText || '').length > 200) { doc = inner; return; }
        } catch (e) {}
      }
    })();
    function clean(s) { return (s || '').replace(/\s+/g, ' ').trim(); }
    function text(el) { return clean(el.innerText || el.textContent); }
    function meta(name) {
      var q = 'meta[property="' + name + '"],meta[name="' + name + '"]';
      var m = doc.querySelector(q) || document.querySelector(q);
      return m ? clean(m.getAttribute('content')) : '';
    }
    function abs(u) { try { return new URL(u, doc.location ? doc.location.href : location.href).href; } catch (e) { return ''; } }
    function visible(el) {
      var s = (doc.defaultView || window).getComputedStyle(el);
      return s.display !== 'none' && s.visibility !== 'hidden';
    }
    function skipped(el, root) {
      for (var n = el; n && n !== root; n = n.parentElement) {
        if (n.matches && n.matches(SKIP)) { return true; }
      }
      return false;
    }

    // 1. Score containers by the paragraph text inside them.
    var scores = new Map();
    var paragraphs = doc.querySelectorAll('p');
    // Long-task guard (this runs synchronously on the page's thread): at most
    // 1500 paragraphs and a 300 ms budget, whichever comes first.
    var deadline = Date.now() + 300;
    for (var i = 0; i < paragraphs.length && i < 1500; i++) {
      if ((i & 15) === 0 && Date.now() > deadline) { break; }
      var p = paragraphs[i];
      var len = text(p).length;
      if (len < 40 || skipped(p, doc.body)) { continue; }
      var bonus = len + (text(p).split(',').length * 10);
      var parent = p.parentElement;
      if (parent) { scores.set(parent, (scores.get(parent) || 0) + bonus); }
      if (parent && parent.parentElement) {
        scores.set(parent.parentElement, (scores.get(parent.parentElement) || 0) + bonus / 2);
      }
    }
    var best = null, bestScore = 0;
    scores.forEach(function (score, el) {
      if (score > bestScore) { best = el; bestScore = score; }
    });
    // Known article bodies first: Naver news (#dic_area, #newsct_article), Naver blog SmartEditor ONE
    // (.se-main-container) and the old editor (#postViewArea). Their text is often divs and <br>, not <p>.
    var known = doc.querySelector('#dic_area, #newsct_article, .se-main-container, #postViewArea, #articleBodyContents, #articeBody');
    var article = known || doc.querySelector('article, [itemprop="articleBody"]');
    if (article && best && article.contains(best) === false && best.contains(article) === false) {
      // keep the paragraph winner
    } else if (article && (!best || (scores.get(article) || 0) > bestScore * 0.6)) {
      best = article;
    }
    if (known && text(known).length > 200) { best = known; }
    if (!best) { return JSON.stringify({ blocks: [] }); }

    // Lazy images keep the real address in data-lazy-src / data-src / data-original and a 1x1 placeholder in
    // src, so the natural width says nothing: the laid-out width or the width attribute counts too.
    function imageBlock(el) {
      var src = el.getAttribute('data-lazy-src') || el.getAttribute('data-src') || el.getAttribute('data-original') ||
                el.currentSrc || el.getAttribute('src') || '';
      src = abs(src);
      var w = Math.max(el.naturalWidth > 1 ? el.naturalWidth : 0, el.getBoundingClientRect().width,
                       parseInt(el.getAttribute('data-width') || el.getAttribute('width') || '0', 10) || 0);
      if (!src || src.indexOf('data:') === 0 || w < 300 || seenImages[src]) { return null; }
      seenImages[src] = 1;
      return { t: 'img', src: src };
    }

    // 2. Collect blocks in reading order.
    var blocks = [], words = 0, seenImages = {};
    var nodes = best.querySelectorAll('h1,h2,h3,h4,p,li,blockquote,pre,img');
    for (var j = 0; j < nodes.length && blocks.length < MAX_BLOCKS; j++) {
      var el = nodes[j];
      if (skipped(el, best) || !visible(el)) { continue; }
      var tag = el.tagName.toLowerCase();
      if (tag !== 'blockquote' && el.closest('blockquote') && best.contains(el.closest('blockquote')) && el.closest('blockquote') !== el) { continue; }
      if ((tag === 'p') && el.closest('li') && best.contains(el.closest('li'))) { continue; }
      if (tag === 'img') {
        var img = imageBlock(el);
        if (img) { blocks.push(img); }
        continue;
      }
      var t = text(el);
      if (!t) { continue; }
      if (tag === 'p' && t.length < 2) { continue; }
      var type = tag.charAt(0) === 'h' ? 'h' : (tag === 'li' ? 'li' : (tag === 'blockquote' ? 'q' : (tag === 'pre' ? 'pre' : 'p')));
      blocks.push({ t: type, s: t });
      words += t.split(' ').length;
    }

    // Text kept in divs and <br> (Naver news #dic_area, many Korean sites) has hardly any <p>: walk the body in
    // order, cutting paragraphs at <br> and block edges, keeping pictures where they stand.
    var paragraphCount = 0;
    for (var b = 0; b < blocks.length; b++) { if (blocks[b].t === 'p') { paragraphCount++; } }
    if (paragraphCount < 3 && text(best).length > 200) {
      var walked = [], buf = '';
      var BLOCK = /^(div|p|section|article|li|ul|ol|h[1-6]|table|tr|figure|blockquote|pre)$/;
      var flush = function () {
        var parts = buf.split(/\n+/);
        for (var k = 0; k < parts.length; k++) {
          var line = clean(parts[k]);
          if (line.length >= 2 && walked.length < MAX_BLOCKS) { walked.push({ t: 'p', s: line }); words += line.split(' ').length; }
        }
        buf = '';
      };
      var walk = function (node) {
        for (var c = node.firstChild; c; c = c.nextSibling) {
          if (c.nodeType === 3) { buf += c.nodeValue; continue; }
          if (c.nodeType !== 1 || skipped(c, best) || !visible(c)) { continue; }
          var ct = c.tagName.toLowerCase();
          if (ct === 'br') { buf += '\n'; continue; }
          if (ct === 'img') { flush(); var ib = imageBlock(c); if (ib) { walked.push(ib); } continue; }
          if (/^h[1-6]$/.test(ct)) { flush(); var ht = text(c); if (ht) { walked.push({ t: 'h', s: ht }); } continue; }
          if (BLOCK.test(ct)) { flush(); walk(c); flush(); continue; }
          walk(c);
        }
      };
      var wordsBefore = words, seenBefore = seenImages;
      words = 0;
      seenImages = {};
      walk(best);
      flush();
      if (walked.length > blocks.length) { blocks = walked; } else { words = wordsBefore; seenImages = seenBefore; }
    }

    var title = meta('og:title') || (doc.querySelector('h1') ? text(doc.querySelector('h1')) : '') || clean(doc.title || document.title);
    if (blocks.length && blocks[0].t === 'h' && blocks[0].s === title) { blocks.shift(); }
    return JSON.stringify({
      title: title,
      site: meta('og:site_name') || location.hostname.replace(/^www\./, ''),
      byline: meta('author') || meta('article:author'),
      summary: meta('og:description') || meta('description'),
      image: abs(meta('og:image')),
      url: (doc.location && /^https?:/.test(doc.location.href)) ? doc.location.href : location.href,
      words: words,
      blocks: blocks
    });
  } catch (e) {
    return JSON.stringify({ error: String(e), blocks: [] });
  }
})();
