import SwiftUI
import UIKit
import WebKit

// MARK: - Values passed between the reader screen and the web view

/// A place in the book: which section, and how far through it (0..<1).
/// Change `token` to make the web view jump even if the other values are the same.
struct ReaderLocation: Equatable {
    var section: Int
    var progression: Double
    var token: Int = 0
}

/// Where the reader is now, reported by the web view.
struct ReaderPosition: Equatable {
    var section: Int
    var page: Int
    var pageCount: Int
    var excerpt: String
}

/// Everything the page needs to look right. Colours, fonts and spacing become CSS.
struct ReaderWebStyle: Equatable {
    var backgroundHex: String
    var textHex: String
    var isDark: Bool
    var fontFamily: String
    var fontSize: Double
    var lineHeight: Double
    var margin: Double
    var justify: Bool

    var css: String {
        let m = Int(margin.rounded())
        let gap = m * 2
        let alignment = justify
            ? "text-align: justify; -webkit-hyphens: auto; hyphens: auto;"
            : "text-align: left;"
        return """
        :root { color-scheme: \(isDark ? "dark" : "light"); --folio-highlight: \(isDark ? "rgba(255, 214, 10, 0.30)" : "rgba(255, 190, 0, 0.40)"); }
        html {
          width: 100vw !important;
          height: 100vh !important;
          margin: 0 !important;
          padding: 0 !important;
          background: \(backgroundHex) !important;
          -webkit-text-size-adjust: 100%;
        }
        body {
          margin: 0 !important;
          padding: 8px \(m)px !important;
          width: 100vw !important;
          max-width: none !important;
          height: 100vh !important;
          box-sizing: border-box !important;
          column-width: calc(100vw - \(gap)px) !important;
          -webkit-column-width: calc(100vw - \(gap)px) !important;
          column-gap: \(gap)px !important;
          -webkit-column-gap: \(gap)px !important;
          column-fill: auto !important;
          -webkit-column-fill: auto !important;
          overflow: visible !important;
          background: transparent !important;
          color: \(textHex) !important;
          font-family: \(fontFamily) !important;
          font-size: \(fontSize)px !important;
          line-height: \(lineHeight) !important;
          -webkit-user-select: none;
          -webkit-touch-callout: none;
        }
        body *:not(img):not(svg):not(image):not(video):not(pre):not(code) {
          color: inherit !important;
          background-color: transparent !important;
          font-family: inherit !important;
        }
        body { overflow-wrap: break-word; word-wrap: break-word; }
        div, p, blockquote, section, article, aside, header, footer, nav, ul, ol, li, dl, dd, dt, h1, h2, h3, h4, h5, h6 {
          width: auto !important;
          max-width: 100% !important;
          min-width: 0 !important;
          box-sizing: border-box !important;
        }
        table { max-width: 100% !important; }
        p, li, blockquote, dd, dt, td, th {
          font-size: 1em !important;
          line-height: \(lineHeight) !important;
        }
        p { \(alignment) }
        h1, h2, h3, h4, h5, h6 {
          line-height: 1.25 !important;
          -webkit-column-break-after: avoid;
          break-after: avoid;
        }
        img, svg, video, table, figure {
          -webkit-column-break-inside: avoid;
          break-inside: avoid;
        }
        img, svg, video {
          max-width: 100% !important;
          max-height: calc(100vh - 16px) !important;
          object-fit: contain;
        }
        a { text-decoration: underline; text-decoration-thickness: 1px; }
        """
    }
}

extension ReaderTypeface {
    /// Font list used by the web page for each typeface.
    var webFontStack: String {
        switch self {
        case .newYork: return "ui-serif, 'New York', Georgia, serif"
        case .sfPro: return "-apple-system, system-ui, 'Helvetica Neue', sans-serif"
        case .charter: return "Charter, 'Charter BT', Georgia, serif"
        case .athelas: return "Palatino, 'Palatino Linotype', serif"
        case .georgia: return "Georgia, serif"
        }
    }
}

extension ReaderPreferences {
    func webStyle(colors: ReaderColors) -> ReaderWebStyle {
        ReaderWebStyle(
            backgroundHex: ReaderColorMath.hex(from: UIColor(colors.background)),
            textHex: ReaderColorMath.hex(from: UIColor(colors.text)),
            isDark: colors.isDark,
            fontFamily: typeface.webFontStack,
            fontSize: fontSize,
            lineHeight: lineSpacingMultiplier,
            margin: horizontalMargin,
            justify: fullJustification
        )
    }
}

// MARK: - Script that runs inside every book page

enum ReaderWebScript {
    static let source = #"""
    (function () {
      if (window.folio) { return; }
      var root = document.documentElement;
      var parent = document.head || document.getElementsByTagName('head')[0] || root;

      var viewport = document.createElement('meta');
      viewport.setAttribute('name', 'viewport');
      viewport.setAttribute('content', 'width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no');
      parent.appendChild(viewport);

      var styleEl = document.createElement('style');
      styleEl.setAttribute('id', 'folio-style');
      parent.appendChild(styleEl);

      var scrollTimer = null;
      var resizeTimer = null;

      function pageWidth() {
        return window.innerWidth || root.clientWidth || 1;
      }

      function pageCount() {
        var body = document.body;
        var width = Math.max(root.scrollWidth, body ? body.scrollWidth : 0);
        return Math.max(1, Math.ceil((width - 1) / pageWidth()));
      }

      function visibleText() {
        try {
          if (!document.caretRangeFromPoint) { return ''; }
          var range = document.caretRangeFromPoint(Math.round(pageWidth() * 0.3), 40);
          if (!range || !range.startContainer) { return ''; }
          var text = (range.startContainer.textContent || '').replace(/\s+/g, ' ').trim();
          return text.substring(0, 90);
        } catch (e) {
          return '';
        }
      }

      function post(kind) {
        var width = pageWidth();
        window.webkit.messageHandlers.folio.postMessage({
          type: kind,
          pages: pageCount(),
          page: Math.max(0, Math.round(window.scrollX / width)),
          width: width,
          text: kind === 'layout' ? '' : visibleText()
        });
      }

      var BLOCK_TAGS = {
        p: 1, li: 1, h1: 1, h2: 1, h3: 1, h4: 1, h5: 1, h6: 1, blockquote: 1, dd: 1, dt: 1,
        td: 1, th: 1, div: 1, section: 1, article: 1, aside: 1, figcaption: 1, pre: 1, caption: 1
      };
      var speechSentences = [];

      var blockCache = new WeakMap();

      function isBlockDisplay(el) {
        var display = window.getComputedStyle(el).display;
        return display === 'block' || display === 'list-item' || display === 'flex' || display === 'grid' ||
               display === 'flow-root' || display === 'table' || display.indexOf('table-') === 0;
      }

      // The paragraph-like box a piece of text sits in, judged by how the page is actually laid out
      // (not by tag name). Text in different tags that flows as one paragraph stays together.
      function blockOf(node) {
        var start = node.parentElement;
        if (!start) { return document.body; }
        if (blockCache.has(start)) { return blockCache.get(start); }
        var el = start;
        while (el && el !== document.body && !isBlockDisplay(el)) { el = el.parentElement; }
        var result = el || document.body;
        blockCache.set(start, result);
        return result;
      }

      function splitSentences(text) {
        var pieces = [];
        if (typeof Intl !== 'undefined' && Intl.Segmenter) {
          var lang = document.documentElement.getAttribute('lang') ||
                     document.documentElement.getAttribute('xml:lang') || undefined;
          var segmenter;
          try {
            segmenter = new Intl.Segmenter(lang, { granularity: 'sentence' });
          } catch (e) {
            segmenter = new Intl.Segmenter(undefined, { granularity: 'sentence' });
          }
          var iterator = segmenter.segment(text)[Symbol.iterator]();
          var step = iterator.next();
          while (!step.done) {
            pieces.push({ start: step.value.index, end: step.value.index + step.value.segment.length });
            step = iterator.next();
          }
        } else {
          var pattern = /[^.!?]+[.!?]*["'\u201d\u2019)\]]*\s*/g;
          var match;
          while ((match = pattern.exec(text)) !== null) {
            if (match[0].length === 0) { pattern.lastIndex++; continue; }
            pieces.push({ start: match.index, end: match.index + match[0].length });
          }
        }
        return pieces;
      }

      function locate(nodes, starts, offset, isEnd) {
        for (var i = 0; i < nodes.length; i++) {
          var length = nodes[i].nodeValue.length;
          var begin = starts[i];
          if (offset < begin + length || (isEnd && offset === begin + length)) {
            return { node: nodes[i], offset: Math.max(0, offset - begin) };
          }
        }
        var last = nodes[nodes.length - 1];
        return { node: last, offset: last.nodeValue.length };
      }

      function shouldSkipText(parent) {
        if (!parent.closest) { return false; }
        if (parent.closest('script, style, noscript, head, title, svg')) { return true; }
        var sup = parent.closest('sup');
        if (sup) {
          // Footnote markers such as 1, [2] or * are not read aloud. Things like 23rd are.
          return /^[\s\d\[\]()*\u2020\u2021,.\-]*$/.test(sup.textContent || '');
        }
        return false;
      }

      var ABBREVIATION = /\b(Mr|Mrs|Ms|Dr|St|Prof|Sr|Jr|vs|etc|No|Fig|Vol)\.$/;

      function collectSentences() {
        var result = [];
        if (!document.body) { return result; }
        var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, null);
        var groups = [];
        var current = null;
        var node = walker.nextNode();
        while (node) {
          var parent = node.parentElement;
          if (parent && !shouldSkipText(parent)) {
            var block = blockOf(node);
            if (!current || current.block !== block) {
              current = { block: block, nodes: [] };
              groups.push(current);
            }
            current.nodes.push(node);
          }
          node = walker.nextNode();
        }
        for (var g = 0; g < groups.length; g++) {
          var nodes = groups[g].nodes;
          var starts = [];
          var text = '';
          for (var n = 0; n < nodes.length; n++) {
            starts.push(text.length);
            text += nodes[n].nodeValue;
          }
          if (!/\S/.test(text)) { continue; }

          // Cut the paragraph into sentences, then glue back together any cut that is not a real
          // sentence end: no full stop before it, a lowercase start after it, or an abbreviation like Mr.
          var pieces = [];
          var cuts = splitSentences(text);
          for (var p = 0; p < cuts.length; p++) {
            var piece = { start: cuts[p].start, end: cuts[p].end };
            if (pieces.length) {
              var previous = pieces[pieces.length - 1];
              var previousText = text.substring(previous.start, previous.end).trim();
              var nextText = text.substring(piece.start, piece.end).trim();
              var endsSentence = /[.!?\u2026]["'\u201d\u2019)\]]*$/.test(previousText) && !ABBREVIATION.test(previousText);
              var startsLowercase = /^["'\u201c\u2018(\[]*[a-z]/.test(nextText);
              if (!endsSentence || startsLowercase) {
                previous.end = piece.end;
                continue;
              }
            }
            pieces.push(piece);
          }

          for (var q = 0; q < pieces.length; q++) {
            var spoken = text.substring(pieces[q].start, pieces[q].end).replace(/\s+/g, ' ').trim();
            if (!/[\p{L}\p{N}]/u.test(spoken)) { continue; }
            var a = locate(nodes, starts, pieces[q].start, false);
            var b = locate(nodes, starts, pieces[q].end, true);
            var range = document.createRange();
            range.setStart(a.node, a.offset);
            range.setEnd(b.node, b.offset);
            result.push({ range: range, text: spoken, block: groups[g].block });
          }
        }
        return result;
      }

      var currentSpeechIndex = -1;
      var overlay = null;

      function ensureOverlay() {
        if (overlay && overlay.parentNode) { return overlay; }
        // A span, not a div: the page styling resizes every div to fit the text column.
        overlay = document.createElement('span');
        overlay.setAttribute('id', 'folio-speech-overlay');
        overlay.style.cssText = 'display:block;position:absolute;left:0;top:0;width:0;height:0;pointer-events:none;z-index:2147483647;';
        document.documentElement.appendChild(overlay);
        return overlay;
      }

      function clearHighlight() {
        if (!overlay) { return; }
        while (overlay.firstChild) { overlay.removeChild(overlay.firstChild); }
      }

      var currentHighlightMode = 'sentence';

      function rangeFor(item, mode) {
        if (mode === 'paragraph' && item.block) {
          var whole = document.createRange();
          whole.selectNodeContents(item.block);
          return whole;
        }
        return item.range;
      }

      // One box per line of text. The browser also reports overlapping boxes for italics and links,
      // which showed up as several boxes (and darker patches) inside one sentence.
      function lineBoxes(range) {
        var raw = range.getClientRects();
        var rects = [];
        for (var i = 0; i < raw.length; i++) {
          var r = raw[i];
          if (r.width < 1 || r.height < 1) { continue; }
          rects.push({ left: r.left, right: r.right, top: r.top, bottom: r.bottom });
        }
        rects.sort(function (a, b) { return a.left - b.left; });
        var lines = [];
        for (var j = 0; j < rects.length; j++) {
          var rect = rects[j];
          var merged = false;
          for (var k = 0; k < lines.length; k++) {
            var line = lines[k];
            var overlap = Math.min(line.bottom, rect.bottom) - Math.max(line.top, rect.top);
            var smaller = Math.min(line.bottom - line.top, rect.bottom - rect.top);
            if (overlap > 0.5 * smaller && rect.left <= line.right + 6) {
              line.right = Math.max(line.right, rect.right);
              line.top = Math.min(line.top, rect.top);
              line.bottom = Math.max(line.bottom, rect.bottom);
              merged = true;
              break;
            }
          }
          if (!merged) { lines.push(rect); }
        }
        return lines;
      }

      function drawHighlight(range) {
        var box = ensureOverlay();
        clearHighlight();
        var lines = lineBoxes(range);
        for (var i = 0; i < lines.length; i++) {
          var r = lines[i];
          var mark = document.createElement('span');
          mark.style.cssText = 'display:block;position:absolute;border-radius:3px;pointer-events:none;' +
            'left:' + (r.left + window.scrollX) + 'px;top:' + (r.top + window.scrollY) + 'px;' +
            'width:' + (r.right - r.left) + 'px !important;height:' + (r.bottom - r.top) + 'px !important;' +
            'max-width:none !important;min-width:0 !important;' +
            'background:var(--folio-highlight, rgba(255, 200, 0, 0.35));';
          box.appendChild(mark);
        }
      }

      function redrawHighlight() {
        var item = speechSentences[currentSpeechIndex];
        if (!item || currentHighlightMode === 'off') { return; }
        drawHighlight(rangeFor(item, currentHighlightMode));
      }

      function hasOwnText(el) {
        for (var i = 0; i < el.childNodes.length; i++) {
          var child = el.childNodes[i];
          if (child.nodeType === 3 && /\S/.test(child.nodeValue)) { return true; }
        }
        return false;
      }

      // Some books force justified text with their own styling, which the normal setting cannot beat.
      // When justification is off, switch those paragraphs to left aligned. Centered ones are left alone.
      function applyJustification(justify) {
        var nodes = document.querySelectorAll('p, li, blockquote, dd, dt, div');
        for (var i = 0; i < nodes.length; i++) {
          var el = nodes[i];
          var forced = el.hasAttribute('data-folio-left');
          if (justify) {
            if (forced) {
              el.style.removeProperty('text-align');
              var original = el.getAttribute('data-folio-align');
              if (original) { el.style.setProperty('text-align', original); }
              el.removeAttribute('data-folio-left');
              el.removeAttribute('data-folio-align');
            }
          } else if (!forced) {
            if (el.localName === 'div' && !hasOwnText(el)) { continue; }
            if (window.getComputedStyle(el).textAlign === 'justify') {
              el.setAttribute('data-folio-left', '1');
              el.setAttribute('data-folio-align', el.style.getPropertyValue('text-align') || '');
              el.style.setProperty('text-align', 'left', 'important');
            }
          }
        }
      }

      function pageOfPoint(left) {
        return Math.max(0, Math.floor((left + window.scrollX + 1) / pageWidth()));
      }

      function endPageOf(range) {
        var rects = range.getClientRects();
        if (!rects.length) { return 0; }
        return pageOfPoint(rects[rects.length - 1].left);
      }

      window.addEventListener('scroll', function () {
        clearTimeout(scrollTimer);
        scrollTimer = setTimeout(function () { post('page'); }, 90);
      }, { passive: true });

      window.addEventListener('resize', function () {
        clearTimeout(resizeTimer);
        resizeTimer = setTimeout(function () { redrawHighlight(); post('layout'); }, 60);
      });

      window.folio = {
        applyStyle: function (css, justify) {
          styleEl.textContent = css;
          applyJustification(justify !== false);
          var done = false;
          function finish() {
            if (done) { return; }
            done = true;
            redrawHighlight();
            post('layout');
          }
          window.requestAnimationFrame(function () {
            window.requestAnimationFrame(finish);
          });
          // Timers still run when animation frames are paused (for example with the screen locked).
          setTimeout(finish, 120);
        },
        reportSoon: function () {
          clearTimeout(scrollTimer);
          scrollTimer = setTimeout(function () { post('page'); }, 120);
        },
        pageOfFragment: function (id) {
          var el = document.getElementById(id) || document.getElementsByName(id)[0];
          if (!el) { return 0; }
          var rect = el.getBoundingClientRect();
          return Math.max(0, Math.floor((rect.left + window.scrollX) / pageWidth()));
        },
        linkAt: function (x, y) {
          var el = document.elementFromPoint(x, y);
          while (el) {
            if (el.tagName && el.tagName.toLowerCase() === 'a' && el.getAttribute('href')) { return true; }
            el = el.parentElement;
          }
          return false;
        },
        speechPrepare: function (startPage) {
          speechSentences = collectSentences();
          var texts = [];
          for (var i = 0; i < speechSentences.length; i++) { texts.push(speechSentences[i].text); }
          var start = 0;
          if (startPage > 0 && speechSentences.length > 0) {
            var low = 0;
            var high = speechSentences.length - 1;
            var found = speechSentences.length - 1;
            while (low <= high) {
              var mid = (low + high) >> 1;
              if (endPageOf(speechSentences[mid].range) >= startPage) { found = mid; high = mid - 1; }
              else { low = mid + 1; }
            }
            start = found;
          }
          var ends = [];
          for (var e = 0; e < speechSentences.length; e++) {
            ends.push(e === speechSentences.length - 1 || speechSentences[e + 1].block !== speechSentences[e].block);
          }
          return { texts: texts, start: start, ends: ends };
        },
        speechHighlight: function (index, mode) {
          var item = speechSentences[index];
          if (!item) { return -1; }
          currentSpeechIndex = index;
          currentHighlightMode = mode || 'sentence';
          if (currentHighlightMode === 'off') { clearHighlight(); }
          else { drawHighlight(rangeFor(item, currentHighlightMode)); }
          // Which pages does this sentence cover, and how much of it is on the first one?
          var lines = lineBoxes(item.range);
          if (!lines.length) { return null; }
          var firstPage = 1e9;
          var lastPage = -1;
          for (var i = 0; i < lines.length; i++) {
            var linePage = pageOfPoint(lines[i].left);
            firstPage = Math.min(firstPage, linePage);
            lastPage = Math.max(lastPage, linePage);
          }
          var total = 0;
          var onFirst = 0;
          for (var j = 0; j < lines.length; j++) {
            var width = lines[j].right - lines[j].left;
            total += width;
            if (pageOfPoint(lines[j].left) === firstPage) { onFirst += width; }
          }
          return { page: firstPage, endPage: lastPage, fraction: total > 0 ? onFirst / total : 1 };
        },
        speechClear: function () {
          currentSpeechIndex = -1;
          clearHighlight();
        },
        hasParseError: function () {
          if (document.getElementsByTagName('parsererror').length > 0) { return true; }
          var text = document.body ? (document.body.textContent || '') : '';
          return text.indexOf('This page contains the following errors') !== -1 ||
                 text.indexOf('XML Parsing Error') !== -1;
        }
      };
    })();
    """#
}

/// Lets the web view's message handler be released (WKUserContentController keeps a strong reference).
@MainActor
private final class ScriptMessageProxy: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

// MARK: - The web view

/// Shows one book section at a time as horizontal pages (CSS columns) and reports where you are.
struct ReaderWebView: UIViewRepresentable {
    let rootURL: URL
    let sections: [EPUBSection]
    let target: ReaderLocation
    let style: ReaderWebStyle
    let readAloud: ReadAloudController
    let onLocationChange: (ReaderPosition) -> Void
    let onToggleChrome: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let coordinator = context.coordinator

        let userContent = WKUserContentController()
        userContent.add(ScriptMessageProxy(target: coordinator), name: "folio")
        userContent.addUserScript(
            WKUserScript(
                source: ReaderWebScript.source,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true
            )
        )

        let configuration = WKWebViewConfiguration()
        configuration.userContentController = userContent
        configuration.allowsInlineMediaPlayback = true

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.alpha = 0
        webView.allowsBackForwardNavigationGestures = false
        #if DEBUG
        webView.isInspectable = true
        #endif

        let scrollView = webView.scrollView
        scrollView.isPagingEnabled = true
        scrollView.bounces = true
        scrollView.alwaysBounceVertical = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.backgroundColor = .clear
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 1
        scrollView.pinchGestureRecognizer?.isEnabled = false

        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.delegate = coordinator
        tap.cancelsTouchesInView = false
        webView.addGestureRecognizer(tap)

        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.handlePan(_:)))
        pan.delegate = coordinator
        pan.cancelsTouchesInView = false
        webView.addGestureRecognizer(pan)

        coordinator.webView = webView
        coordinator.observeScrolling(of: scrollView)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        readAloud.bridge = coordinator

        if coordinator.appliedToken != target.token {
            coordinator.appliedToken = target.token
            coordinator.go(to: target.section, pending: .progression(target.progression))
        } else if coordinator.appliedStyle != style {
            coordinator.restyle()
        }
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.stopLoading()
        webView.configuration.userContentController.removeAllUserScripts()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "folio")
    }

    // MARK: Coordinator

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler, UIGestureRecognizerDelegate {
        enum Pending {
            case progression(Double)
            case lastPage
            case fragment(String)
        }

        var parent: ReaderWebView
        weak var webView: WKWebView?

        var appliedToken = -1
        var appliedStyle: ReaderWebStyle?

        private var loadedSection = -1
        private var pending: Pending?
        private var documentReady = false
        private var page = 0
        private var pageCount = 1
        private var lastProgression = 0.0
        private var lastWidth = 0.0
        private var loadID = 0
        private var triedHTMLFallback = false
        private var gestureStartedAtFirstPage = false
        private var gestureStartedAtLastPage = false
        private var offsetObservation: NSKeyValueObservation?
        private var programmaticTarget: Int?
        private var programmaticID = 0
        private var readyActions: [() -> Void] = []
        private var firstLoadStart: ContinuousClock.Instant?

        init(parent: ReaderWebView) {
            self.parent = parent
        }

        // MARK: Live page tracking

        /// Watches the scroll position so the page number follows your finger,
        /// instead of waiting for the page to report back after scrolling stops.
        func observeScrolling(of scrollView: UIScrollView) {
            offsetObservation = scrollView.observe(\.contentOffset, options: [.new]) { [weak self] observed, _ in
                Task { @MainActor [weak self] in
                    self?.handleScroll(offset: observed.contentOffset.x, width: observed.bounds.width)
                }
            }
        }

        private func handleScroll(offset: CGFloat, width: CGFloat) {
            guard documentReady, pending == nil, width > 0 else { return }

            // While we are moving to a page ourselves, wait until we arrive.
            if let target = programmaticTarget {
                if abs(offset - CGFloat(target) * width) < 1 {
                    programmaticTarget = nil
                }
                return
            }

            let current = min(max(0, Int((offset / width).rounded())), max(0, pageCount - 1))
            guard current != page else { return }
            page = current
            lastProgression = Double(page) / Double(max(1, pageCount))
            reportPosition(excerpt: "")
            webView?.evaluateJavaScript("window.folio && window.folio.reportSoon();", completionHandler: nil)
            // You turned the page yourself: reading aloud follows you.
            parent.readAloud.userNavigated()
        }

        // MARK: Moving around

        /// Loads a section (or just moves inside it if it is already open).
        func go(to section: Int, pending newPending: Pending) {
            guard let webView, parent.sections.indices.contains(section) else { return }

            if section == loadedSection && documentReady {
                resolve(newPending)
                return
            }

            pending = newPending
            loadedSection = section
            documentReady = false
            triedHTMLFallback = false
            page = 0
            pageCount = 1
            programmaticTarget = nil
            loadID += 1
            if firstLoadStart == nil {
                firstLoadStart = ContinuousClock.now
            }
            webView.alpha = 0
            webView.loadFileURL(fileURL(for: section), allowingReadAccessTo: parent.rootURL)

            // Safety net: never leave the page hidden if something goes wrong.
            let currentLoad = loadID
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard let self, self.loadID == currentLoad, !self.documentReady else { return }
                self.reveal()
            }
        }

        func restyle() {
            guard documentReady else { return }
            pending = .progression(lastProgression)
            applyStyleToDocument()
        }

        private func nextPage() {
            if page < pageCount - 1 {
                scrollToPage(page + 1, animated: true)
                reportPosition(excerpt: "")
                parent.readAloud.userNavigated()
            } else {
                goToNeighbour(1)
            }
        }

        private func previousPage() {
            if page > 0 {
                scrollToPage(page - 1, animated: true)
                reportPosition(excerpt: "")
                parent.readAloud.userNavigated()
            } else {
                goToNeighbour(-1)
            }
        }

        private func goToNeighbour(_ delta: Int) {
            let next = loadedSection + delta
            guard parent.sections.indices.contains(next) else { return }
            parent.readAloud.userNavigated()
            go(to: next, pending: delta > 0 ? .progression(0) : .lastPage)
        }

        private func scrollToPage(_ index: Int, animated: Bool) {
            guard let webView else { return }
            let clamped = min(max(0, index), max(0, pageCount - 1))
            page = clamped

            // Ignore scroll updates until we arrive (with a timeout in case the move is interrupted).
            programmaticTarget = clamped
            programmaticID += 1
            let moveID = programmaticID
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 600_000_000)
                guard let self, self.programmaticID == moveID else { return }
                self.programmaticTarget = nil
            }

            if animated {
                let width = webView.scrollView.bounds.width
                webView.scrollView.setContentOffset(CGPoint(x: CGFloat(clamped) * width, y: 0), animated: true)
            } else {
                webView.evaluateJavaScript("window.scrollTo(\(clamped) * window.innerWidth, 0);", completionHandler: nil)
            }
        }

        private func resolve(_ queued: Pending) {
            switch queued {
            case .progression(let value):
                scrollToPage(Int(value * Double(pageCount)), animated: false)
                finishPositioning()
            case .lastPage:
                scrollToPage(pageCount - 1, animated: false)
                finishPositioning()
            case .fragment(let id):
                let script = "window.folio ? window.folio.pageOfFragment(\(jsonString(id))) : 0"
                webView?.evaluateJavaScript(script) { [weak self] result, _ in
                    guard let self else { return }
                    let target = (result as? NSNumber)?.intValue ?? 0
                    self.scrollToPage(target, animated: false)
                    self.finishPositioning()
                }
            }
        }

        private func finishPositioning() {
            lastProgression = Double(page) / Double(max(1, pageCount))
            reveal()
            reportPosition(excerpt: "")
            webView?.evaluateJavaScript("window.folio && window.folio.reportSoon();", completionHandler: nil)
            runReadyActions()
        }

        /// Runs something as soon as the page is laid out and positioned.
        private func performWhenReady(_ action: @escaping () -> Void) {
            if documentReady, pending == nil {
                action()
            } else {
                readyActions.append(action)
            }
        }

        private func runReadyActions() {
            guard documentReady, pending == nil else { return }
            let actions = readyActions
            readyActions.removeAll()
            for action in actions {
                action()
            }
        }

        private func reveal() {
            guard let webView, webView.alpha < 1 else { return }
            if let start = firstLoadStart {
                let elapsed = start.duration(to: .now)
                let milliseconds = Int(elapsed.components.seconds) * 1000 + Int(elapsed.components.attoseconds / 1_000_000_000_000_000)
                print("FOLIO PERF page ready after \(milliseconds) ms")
                firstLoadStart = nil
            }
            UIView.animate(withDuration: 0.12) {
                webView.alpha = 1
            }
        }

        private func reportPosition(excerpt: String) {
            guard loadedSection >= 0 else { return }
            let position = ReaderPosition(
                section: loadedSection,
                page: page,
                pageCount: pageCount,
                excerpt: excerpt
            )
            // Hop to the next turn of the run loop so SwiftUI is never changed mid-update.
            Task { @MainActor [weak self] in
                self?.parent.onLocationChange(position)
            }
        }

        // MARK: Page style

        func applyStyleToDocument() {
            guard let webView else { return }
            let style = parent.style
            appliedStyle = style
            webView.evaluateJavaScript(
                "window.folio && window.folio.applyStyle(\(jsonString(style.css)), \(style.justify ? "true" : "false"));",
                completionHandler: nil
            )
        }

        private func jsonString(_ value: String) -> String {
            guard
                let data = try? JSONEncoder().encode(value),
                let text = String(data: data, encoding: .utf8)
            else { return "\"\"" }
            return text
        }

        private func fileURL(for section: Int) -> URL {
            parent.rootURL.appendingPathComponent(parent.sections[section].relativePath)
        }

        // MARK: Messages from the page

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard
                let body = message.body as? [String: Any],
                let type = body["type"] as? String,
                let pages = (body["pages"] as? NSNumber)?.intValue,
                let jsPage = (body["page"] as? NSNumber)?.intValue
            else { return }

            let width = (body["width"] as? NSNumber)?.doubleValue ?? lastWidth
            let text = body["text"] as? String ?? ""

            if type == "layout" {
                handleLayout(pages: pages, width: width)
            } else {
                handlePage(pages: pages, page: jsPage, excerpt: text)
            }
        }

        private func handleLayout(pages: Int, width: Double) {
            let newCount = max(1, pages)
            let changed = newCount != pageCount || abs(width - lastWidth) > 1
            pageCount = newCount
            lastWidth = width
            documentReady = true

            if let queued = pending {
                pending = nil
                resolve(queued)
            } else if changed {
                // The layout moved under us (rotation, late image): stay on the same part of the text.
                scrollToPage(Int(lastProgression * Double(newCount)), animated: false)
                finishPositioning()
            } else {
                reveal()
                runReadyActions()
            }
        }

        private func handlePage(pages: Int, page jsPage: Int, excerpt: String) {
            pageCount = max(1, pages)
            guard pending == nil, documentReady else { return }
            // The page number is tracked live as you scroll. This message only adds the text excerpt,
            // and is ignored if you have already moved on.
            if jsPage == page {
                reportPosition(excerpt: excerpt)
            }
        }

        // MARK: Navigation

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.evaluateJavaScript(
                "window.folio ? window.folio.hasParseError() : false"
            ) { [weak self] result, _ in
                guard let self else { return }
                if (result as? Bool) == true, !self.triedHTMLFallback {
                    self.loadHTMLFallback()
                    return
                }
                self.applyStyleToDocument()
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            reveal()
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            reveal()
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            let section = max(0, loadedSection)
            loadedSection = -1
            documentReady = false
            go(to: section, pending: .progression(lastProgression))
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            guard
                navigationAction.navigationType == .linkActivated,
                let url = navigationAction.request.url
            else { return .allow }
            handleLink(url)
            return .cancel
        }

        private func handleLink(_ url: URL) {
            if url.isFileURL {
                let path = url.path
                guard let index = parent.sections.firstIndex(where: { path.hasSuffix("/" + $0.relativePath) }) else {
                    return
                }
                let fragment = url.fragment ?? ""
                let destination: Pending = fragment.isEmpty ? .progression(0) : .fragment(fragment)
                if index == loadedSection {
                    if !fragment.isEmpty { resolve(destination) }
                } else {
                    go(to: index, pending: destination)
                }
                return
            }
            if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                UIApplication.shared.open(url)
            }
        }

        /// Some EPUB pages are not strict XML and the web view refuses them.
        /// Load a copy as ordinary HTML instead.
        private func loadHTMLFallback() {
            guard let webView, parent.sections.indices.contains(loadedSection) else { return }
            triedHTMLFallback = true
            let original = fileURL(for: loadedSection)
            guard let data = try? Data(contentsOf: original) else { return }
            var text = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .windowsCP1252)
                ?? String(decoding: data, as: UTF8.self)
            // Say outright that the page is UTF-8. Without this the web view guesses, and curly quotes
            // turn into strange symbols like â€™.
            text = text.replacingOccurrences(of: "<\\?xml[^>]*\\?>", with: "", options: .regularExpression)
            if let headRange = text.range(of: "<head[^>]*>", options: [.regularExpression, .caseInsensitive]) {
                text.insert(contentsOf: "<meta charset=\"utf-8\">", at: headRange.upperBound)
            } else {
                text = "<meta charset=\"utf-8\">" + text
            }
            let copy = original.deletingPathExtension().appendingPathExtension("folio.html")
            do {
                try text.write(to: copy, atomically: true, encoding: .utf8)
                webView.loadFileURL(copy, allowingReadAccessTo: parent.rootURL)
            } catch {
                reveal()
            }
        }

        // MARK: Touch

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended, let view = recognizer.view else { return }
            let point = recognizer.location(in: view)
            let ratio = Double(point.x / max(1, view.bounds.width))
            let script = "window.folio ? window.folio.linkAt(\(Int(point.x)), \(Int(point.y))) : false"
            webView?.evaluateJavaScript(script) { [weak self] result, _ in
                guard let self else { return }
                // A tap on a link belongs to the link.
                if (result as? Bool) == true { return }
                self.handleZoneTap(ratio: ratio)
            }
        }

        private func handleZoneTap(ratio: Double) {
            guard documentReady else { return }
            if ratio < 0.22 {
                previousPage()
            } else if ratio > 0.78 {
                nextPage()
            } else {
                parent.onToggleChrome()
            }
        }

        /// Swiping past the first or last page of a section moves to the neighbouring section.
        @objc func handlePan(_ recognizer: UIPanGestureRecognizer) {
            guard let view = recognizer.view else { return }
            switch recognizer.state {
            case .began:
                gestureStartedAtFirstPage = documentReady && page == 0
                gestureStartedAtLastPage = documentReady && page >= pageCount - 1
            case .ended:
                let translation = recognizer.translation(in: view)
                let velocity = recognizer.velocity(in: view)
                guard abs(translation.x) > abs(translation.y) else { return }
                if (translation.x < -60 || velocity.x < -600), gestureStartedAtLastPage {
                    goToNeighbour(1)
                } else if (translation.x > 60 || velocity.x > 600), gestureStartedAtFirstPage {
                    goToNeighbour(-1)
                }
            default:
                break
            }
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}


// MARK: - Read aloud

extension ReaderWebView.Coordinator: ReadAloudBridge {
    func speechPrepare(fromCurrentPage: Bool, completion: @escaping @MainActor ([String], Int, [Bool]) -> Void) {
        performWhenReady { [weak self] in
            guard let self, let webView = self.webView else {
                completion([], 0, [])
                return
            }
            let startPage = fromCurrentPage ? self.page : 0
            webView.evaluateJavaScript(
                "window.folio ? window.folio.speechPrepare(\(startPage)) : null"
            ) { result, _ in
                let dictionary = result as? [String: Any]
                let sentences = dictionary?["texts"] as? [String] ?? []
                let start = (dictionary?["start"] as? NSNumber)?.intValue ?? 0
                let ends = dictionary?["ends"] as? [Bool] ?? []
                #if DEBUG
                print("FOLIO SPEECH \(sentences.count) sentences, starting at \(start)")
                for (offset, text) in sentences.dropFirst(start).prefix(8).enumerated() {
                    print("FOLIO SPEECH [\(start + offset)] \(text.prefix(120))")
                }
                #endif
                completion(sentences, start, ends)
            }
        }
    }

    func speechHighlight(_ index: Int, completion: @escaping @MainActor (Int?, Double) -> Void) {
        let mode = UserDefaults.standard.string(forKey: ReadAloudSettings.highlightKey) ?? "sentence"
        webView?.evaluateJavaScript(
            "window.folio ? window.folio.speechHighlight(\(index), \"\(mode)\") : null"
        ) { [weak self] result, _ in
            guard let self else { return }
            guard
                let info = result as? [String: Any],
                let startPage = (info["page"] as? NSNumber)?.intValue
            else {
                completion(nil, 1)
                return
            }
            let endPage = (info["endPage"] as? NSNumber)?.intValue ?? startPage
            let fraction = (info["fraction"] as? NSNumber)?.doubleValue ?? 1
            if startPage != self.page {
                self.scrollToPage(startPage, animated: true)
                self.reportPosition(excerpt: "")
            }
            completion(endPage > startPage ? endPage : nil, fraction)
        }
    }

    func speechShowPage(_ target: Int) {
        guard target != page else { return }
        scrollToPage(target, animated: true)
        reportPosition(excerpt: "")
    }

    func speechClear() {
        webView?.evaluateJavaScript("window.folio && window.folio.speechClear();", completionHandler: nil)
    }

    func speechAdvanceToNextSection(completion: @escaping @MainActor (Bool) -> Void) {
        let next = loadedSection + 1
        guard parent.sections.indices.contains(next) else {
            completion(false)
            return
        }
        go(to: next, pending: .progression(0))
        performWhenReady {
            completion(true)
        }
    }
}
