import SwiftUI
import WebKit
import KotobaCore

private struct ResultsInSheetKey: EnvironmentKey { static let defaultValue = false }
private struct ResultsReuseKey: EnvironmentKey { static let defaultValue: String? = nil }
private struct ResultsPullDownKey: EnvironmentKey { static let defaultValue: (@MainActor () -> Void)? = nil }

extension EnvironmentValues {
    /// Results shown in a sheet that peeks from the bottom: dragging the page
    /// down moves the sheet (by default only its top bar does, because the
    /// sheet can't tell a web page scrolls).
    var resultsInSheet: Bool {
        get { self[ResultsInSheetKey.self] }
        set { self[ResultsInSheetKey.self] = newValue }
    }
    /// A sheet that comes and goes with every lookup keeps its page under this
    /// name between showings, instead of building a new one and loading the
    /// fonts (two files of 7-8 MB) again each time.
    var resultsReuseKey: String? {
        get { self[ResultsReuseKey.self] }
        set { self[ResultsReuseKey.self] = newValue }
    }
    /// Called when the page is pulled down past its top: the sheet closes
    /// with one swipe, whatever height it is at.
    var resultsPullDown: (@MainActor () -> Void)? {
        get { self[ResultsPullDownKey.self] }
        set { self[ResultsPullDownKey.self] = newValue }
    }
}

/// Shows the results HTML. kotoba:// links (other entries, the mine button)
/// go to `onAction`; web links open in Safari.
struct ResultsWebView: UIViewRepresentable {
    let html: String
    let onAction: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onAction: onAction) }

    /// Pages kept between showings, one per reuse key. Main thread only.
    @MainActor private static var kept: [String: PageView] = [:]

    func makeUIView(context: Context) -> PageView {
        let key = context.environment.resultsReuseKey
        let view: PageView
        if let key, let old = Self.kept[key], old.superview == nil, old.window == nil {
            view = old
            view.scrollView.setContentOffset(.zero, animated: false)
        } else {
            let configuration = WKWebViewConfiguration()
            configuration.setURLSchemeHandler(MediaSchemeHandler.shared, forURLScheme: MediaSchemeHandler.scheme)
            view = PageView(frame: .zero, configuration: configuration)
            view.isOpaque = false
            view.backgroundColor = .clear
            view.scrollView.backgroundColor = .clear
            view.scrollView.keyboardDismissMode = .onDrag
            if let key, Self.kept[key] == nil { Self.kept[key] = view }
        }
        view.tracksSheet = context.environment.resultsInSheet
        view.onPullDown = context.environment.resultsPullDown
        view.navigationDelegate = context.coordinator
        return view
    }

    func updateUIView(_ view: PageView, context: Context) {
        let c = context.coordinator
        c.onAction = onAction
        view.tracksSheet = context.environment.resultsInSheet
        view.onPullDown = context.environment.resultsPullDown
        guard view.lastHTML != html else { return }
        view.lastHTML = html
        // Same page, new results: swap them in place. Reloading the page would
        // make WebKit fetch and decode the fonts (up to 8 MB each) every search.
        if let parts = Self.split(html), parts.shell == view.loadedShell,
           let json = try? JSONSerialization.data(withJSONObject: parts.body, options: .fragmentsAllowed),
           let literal = String(data: json, encoding: .utf8) {
            let script = "(function(h){var m=document.getElementById('kotoba-results');if(!m)return false;m.innerHTML=h;window.scrollTo(0,0);if(window.kotobaFold)kotobaFold();return true;})(\(literal))"
            view.evaluateJavaScript(script) { [weak view] result, _ in
                guard (result as? Bool) != true, let view, view.lastHTML == html else { return }
                c.load(html, in: view)
            }
            return
        }
        c.load(html, in: view)
    }

    /// The page without its results, and the results.
    static func split(_ html: String) -> (shell: String, body: String)? {
        guard let open = html.range(of: ResultsPage.bodyOpen),
              let close = html.range(of: ResultsPage.bodyClose, options: .backwards),
              open.upperBound <= close.lowerBound else { return nil }
        return (String(html[..<open.upperBound]) + String(html[close.lowerBound...]),
                String(html[open.upperBound..<close.lowerBound]))
    }

    /// The web view, with what it shows: kept on the view rather than the
    /// coordinator, because a kept page outlives the coordinator that made it.
    final class PageView: WKWebView {
        var lastHTML = ""
        /// The page around the results that is on screen, once it has loaded.
        var loadedShell: String?
        var loadingShell: String?
        var tracksSheet = false { didSet { if tracksSheet != oldValue { offerScrollToSheet() } } }

        /// Set: pulling the page down past its top calls it (closes the sheet).
        var onPullDown: (@MainActor () -> Void)? {
            didSet {
                guard onPullDown != nil, !pullHooked else { return }
                pullHooked = true
                // Added next to WebKit's own handling, not instead of it.
                scrollView.panGestureRecognizer.addTarget(self, action: #selector(pulled(_:)))
            }
        }
        private var pullHooked = false
        private var pullFired = false

        /// How far the page is pulled down past its top (0 when it isn't).
        private var overscroll: CGFloat {
            max(0, -(scrollView.contentOffset.y + scrollView.adjustedContentInset.top))
        }

        @objc private func pulled(_ pan: UIPanGestureRecognizer) {
            switch pan.state {
            case .began:
                pullFired = false
            case .changed:
                // A real pull: the page is at its top and the finger keeps going.
                if overscroll > 56 { firePull() }
            case .ended:
                // Or a flick down that reaches the top.
                if overscroll > 8, pan.velocity(in: scrollView).y > 500 { firePull() }
            default:
                break
            }
        }

        private func firePull() {
            guard !pullFired, let onPullDown else { return }
            pullFired = true
            onPullDown()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            offerScrollToSheet()
        }

        /// Tells the screens holding this page that its scroll view is their
        /// content: a sheet then follows a drag down from the top of the page.
        private func offerScrollToSheet() {
            guard tracksSheet, window != nil else { return }
            var responder: UIResponder? = self
            while let next = responder?.next {
                if let controller = next as? UIViewController {
                    var vc: UIViewController? = controller
                    while let current = vc {
                        current.setContentScrollView(scrollView, for: .top)
                        if current.presentingViewController != nil && current.parent == nil { break }
                        vc = current.parent
                    }
                    return
                }
                responder = next
            }
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var onAction: (URL) -> Void

        init(onAction: @escaping (URL) -> Void) { self.onAction = onAction }

        func load(_ html: String, in view: PageView) {
            view.loadedShell = nil
            view.loadingShell = ResultsWebView.split(html)?.shell
            view.loadHTMLString(html, baseURL: nil)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let view = webView as? PageView else { return }
            view.loadedShell = view.loadingShell
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            // iOS reclaimed the page's memory: draw it again instead of staying blank.
            guard let view = webView as? PageView else { return }
            view.loadedShell = nil
            load(view.lastHTML, in: view)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url else { return decisionHandler(.allow) }
            // kotoba:// comes from links and from the tap-to-look-up script.
            if url.scheme == "kotoba" {
                onAction(url)
                return decisionHandler(.cancel)
            }
            if action.navigationType == .linkActivated {
                if url.scheme == "https" || url.scheme == "http" { Task { @MainActor in URLOpener.open(url) } }
                return decisionHandler(.cancel)
            }
            decisionHandler(.allow)
        }
    }
}

/// Serves images stored inside dictionaries to the results page.
final class MediaSchemeHandler: NSObject, WKURLSchemeHandler {
    static let shared = MediaSchemeHandler()
    static let scheme = MediaLink.scheme

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        if let url = task.request.url, url.host == "font" {
            let file = url.lastPathComponent
            // Mapped, not copied: the file stays on disk and only the pages WebKit reads come in.
            guard let fileURL = FontCatalog.fileURL(file), let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe) else {
                task.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
            let mime = file.lowercased().hasSuffix(".otf") ? "font/otf" : "font/ttf"
            task.didReceive(URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: nil))
            task.didReceive(data)
            task.didFinish()
            return
        }
        guard let url = task.request.url,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let dictionary = items.first(where: { $0.name == "d" })?.value,
              let path = items.first(where: { $0.name == "p" })?.value,
              let data = MediaLink.store?.media(dictionary: dictionary, path: path) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let mime = switch (path as NSString).pathExtension.lowercased() {
        case "png": "image/png"
        case "jpg", "jpeg": "image/jpeg"
        case "gif": "image/gif"
        case "webp": "image/webp"
        case "svg": "image/svg+xml"
        case "avif": "image/avif"
        default: "application/octet-stream"
        }
        task.didReceive(URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: nil))
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}
