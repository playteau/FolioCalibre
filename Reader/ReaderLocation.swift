//
//  ReaderLocation.swift
//  FolioCalibre
//
//  Created by Marcus Connor on 04/12/2026.
//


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
        :root { color-scheme: \(isDark ? "dark" : "light"); }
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

      window.addEventListener('scroll', function () {
        clearTimeout(scrollTimer);
        scrollTimer = setTimeout(function () { post('page'); }, 90);
      }, { passive: true });

      window.addEventListener('resize', function () {
        clearTimeout(resizeTimer);
        resizeTimer = setTimeout(function () { post('layout'); }, 60);
      });

      window.folio = {
        applyStyle: function (css) {
          styleEl.textContent = css;
          window.requestAnimationFrame(function () {
            window.requestAnimationFrame(function () { post('layout'); });
          });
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

        init(parent: ReaderWebView) {
            self.parent = parent
        }

        // MARK: Live page tracking

        /// Watches the scroll position so the page number follows your finger,
        /// instead of waiting for the page to report back after scrolling stops.
        func observeScrolling(of scrollView: UIScrollView) {
            offsetObservation = scrollView.observe(\.contentOffset, options: [.new]) { [weak self] scrollView, _ in
                let offset = scrollView.contentOffset.x
                let width = scrollView.bounds.width
                Task { @MainActor [weak self] in
                    self?.handleScroll(offset: offset, width: width)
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
            } else {
                goToNeighbour(1)
            }
        }

        private func previousPage() {
            if page > 0 {
                scrollToPage(page - 1, animated: true)
                reportPosition(excerpt: "")
            } else {
                goToNeighbour(-1)
            }
        }

        private func goToNeighbour(_ delta: Int) {
            let next = loadedSection + delta
            guard parent.sections.indices.contains(next) else { return }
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
        }

        private func reveal() {
            guard let webView, webView.alpha < 1 else { return }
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
                "window.folio && window.folio.applyStyle(\(jsonString(style.css)));",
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
            let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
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
