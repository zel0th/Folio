import SwiftUI
import WebKit

struct ReaderPageLocation: Equatable {
    var page = 1
    var endPage = 1
    var count = 1
    var visiblePages = 1
    var chapterIndex = 0
    var chapterCount = 0
    var isLoading = true
    var isRightToLeft = false
    var error: String?
    var canGoBack: Bool { !isLoading && error == nil && (page > 1 || chapterIndex > 0) }
    var canGoForward: Bool { !isLoading && error == nil && (endPage < count || chapterIndex + 1 < chapterCount) }
}

@MainActor
final class ReaderPaginationController: ObservableObject {
    @Published private(set) var location = ReaderPageLocation()
    fileprivate var turnPage: ((Int) -> Void)?
    fileprivate weak var owner: EPUBPagedReader.Coordinator?
    private var bookmark: (target: String, anchor: ReaderTextAnchor)?
    func move(_ direction: Int) { turnPage?(direction < 0 ? -1 : 1) }
    fileprivate func update(_ value: ReaderPageLocation) {
        if location != value { location = value }
    }
    fileprivate func remember(_ target: URL, anchor: ReaderTextAnchor) {
        bookmark = (bookmarkKey(target), anchor)
    }
    fileprivate func anchor(for target: URL) -> ReaderTextAnchor? {
        bookmark?.target == bookmarkKey(target) ? bookmark?.anchor : nil
    }
    private func bookmarkKey(_ target: URL) -> String {
        ReaderDocumentBuilder.canonicalPath(target) + "#" + (target.fragment ?? "")
    }
}

/// A page or spread, reflowed by WebKit's native CSS column layout.
/// Only the current chapter is loaded; the boundary arrows continue the spine.
struct EPUBPagedReader: NSViewRepresentable {
    let url: URL
    let rootURL: URL
    let chapterURLs: [URL]
    let revision: Int
    let readerStyle: EPUBReaderStyle
    var spreads = false
    let allowedDocuments: [URL]
    let pagination: ReaderPaginationController
    var initialAnchor: ReaderTextAnchor? = nil
    var onAnchor: ((URL, ReaderTextAnchor) -> Void)? = nil
    var annotations: [ReaderAnnotation] = []
    var onSelection: ((ReaderSelection?) -> Void)? = nil
    let onNavigate: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> WKWebView { Self.makeWebView(coordinator: context.coordinator) }

    static func makeWebView(coordinator: Coordinator) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(coordinator, contentWorld: .defaultClient, name: "folioPages")
        configuration.userContentController.addUserScript(WKUserScript(source: ReaderTextAnchorScript.source,
            injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        configuration.userContentController.addUserScript(WKUserScript(source: PagedReaderCurlScript.source,
            injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        configuration.userContentController.addUserScript(WKUserScript(source: PagedReaderDocumentBuilder.clientScript,
            injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = coordinator
        view.allowsBackForwardNavigationGestures = false
        view.allowsMagnification = false
        view.underPageBackgroundColor = .textBackgroundColor
        coordinator.webView = view
        return view
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.configure(root: rootURL, chapters: chapterURLs, allowedDocuments: allowedDocuments,
            revision: revision, style: readerStyle, target: url, pagination: pagination, spreads: spreads,
            initialAnchor: initialAnchor, onAnchor: onAnchor, annotations: annotations, onSelection: onSelection, onNavigate: onNavigate)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.invalidate()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "folioPages", contentWorld: .defaultClient)
        webView.configuration.userContentController.removeAllUserScripts()
        webView.navigationDelegate = nil
        webView.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        weak var webView: WKWebView?
        private weak var pagination: ReaderPaginationController?
        private var onNavigate: ((URL) -> Void)?
        private var onAnchor: ((URL, ReaderTextAnchor) -> Void)?
        private var annotations: [ReaderAnnotation] = []
        private var onSelection: ((ReaderSelection?) -> Void)?
        private var root: URL?
        private var chapters: [URL] = []
        private var allowedPaths = Set<String>()
        private var revision = -1
        private var style = EPUBReaderStyle(fontSize: 19, dark: false)
        private var spreads = false
        private var target: URL?
        private var output: PagedReaderDocumentBuilder.Output?
        private var navigation: WKNavigation?
        private var task: Task<Void, Never>?
        private var worker: Task<PagedReaderDocumentBuilder.Output, Error>?
        private var generation = 0
        private var ready = false
        private var initialLastPage = false
        private var initialAnchor: ReaderTextAnchor?
        private var targetRequest = 0
        private var location = ReaderPageLocation()

        func configure(root: URL, chapters: [URL], allowedDocuments: [URL], revision: Int,
                       style: EPUBReaderStyle, target: URL, pagination: ReaderPaginationController,
                       spreads: Bool = false,
                       initialAnchor: ReaderTextAnchor? = nil, onAnchor: ((URL, ReaderTextAnchor) -> Void)? = nil,
                       annotations: [ReaderAnnotation] = [], onSelection: ((ReaderSelection?) -> Void)? = nil,
                       onNavigate: @escaping (URL) -> Void) {
            let rebuild = self.root.map(ReaderDocumentBuilder.canonicalPath) != ReaderDocumentBuilder.canonicalPath(root) || self.revision != revision
            let styleChanged = self.style != style || self.spreads != spreads
            self.root = root
            self.chapters = chapters
            self.allowedPaths = Set(allowedDocuments.map(ReaderDocumentBuilder.canonicalPath))
            self.revision = revision
            self.style = style
            self.spreads = spreads
            self.pagination = pagination
            self.onNavigate = onNavigate
            self.onAnchor = onAnchor
            self.onSelection = onSelection
            let annotationsChanged = self.annotations != annotations
            self.annotations = annotations
            pagination.owner = self
            pagination.turnPage = { [weak self] direction in self?.turn(direction) }
            if rebuild || self.target?.absoluteString != target.absoluteString {
                // Saving can replace the preview root even while this reader
                // remains mounted. The editor has matched the EPUB chapter.
                let restore = self.target == nil || rebuild
                // A persisted anchor can come from a more recent continuous
                // reading session. Never prefer our old page over that location.
                let anchor = initialAnchor ?? (onAnchor == nil ? pagination.anchor(for: target) : nil)
                select(target, forceReload: rebuild, restoring: restore ? anchor : nil)
            } else if ready {
                if styleChanged { applyStyle() }
                if annotationsChanged { renderAnnotations() }
            }
        }

        func select(_ destination: URL, lastPage: Bool = false, forceReload: Bool = false, restoring anchor: ReaderTextAnchor? = nil) {
            guard let root, allowedPaths.contains(ReaderDocumentBuilder.canonicalPath(destination)) else { return }
            targetRequest += 1
            target = destination
            initialLastPage = lastPage
            initialAnchor = anchor
            if !forceReload, let output, ReaderDocumentBuilder.canonicalPath(output.sourceURL) == ReaderDocumentBuilder.canonicalPath(destination), ready {
                applyTarget()
                return
            }
            generation += 1
            let version = generation
            ready = false
            task?.cancel()
            worker?.cancel()
            navigation = nil
            webView?.stopLoading()
            output?.removeGeneratedFiles()
            output = nil
            location = ReaderPageLocation(chapterIndex: chapterIndex(destination), chapterCount: chapters.count)
            publish()
            let style = self.style
            let worker = Task.detached(priority: .userInitiated) {
                try PagedReaderDocumentBuilder.build(rootURL: root, sourceURL: destination, style: style, token: UUID().uuidString)
            }
            self.worker = worker
            task = Task { @MainActor [weak self] in
                do {
                    let output = try await worker.value
                    guard let self, self.generation == version, !Task.isCancelled, let webView = self.webView else {
                        output.removeGeneratedFiles(); return
                    }
                    self.output = output
                    // WebKit's file grant must use the same resolved path as the
                    // document. A root alias and a real source path are equivalent
                    // to Foundation, but not to its sandbox extension issuer.
                    self.navigation = webView.loadFileURL(output.wrapperURL.standardizedFileURL.resolvingSymlinksInPath(),
                        allowingReadAccessTo: root.standardizedFileURL.resolvingSymlinksInPath())
                } catch {
                    guard let self, self.generation == version, !Task.isCancelled else { return }
                    self.fail()
                }
            }
        }

        private func chapterIndex(_ url: URL) -> Int {
            chapters.firstIndex { ReaderDocumentBuilder.canonicalPath($0) == ReaderDocumentBuilder.canonicalPath(url) } ?? 0
        }

        private func publish() {
            let value = location, version = generation
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == version, self.pagination?.owner === self else { return }
                self.pagination?.update(value)
            }
        }

        private func applyStyle() {
            webView?.callAsyncJavaScript("window.__folioPagedSetStyle(font, dark, spreads)",
                arguments: ["font": style.fontSize, "dark": style.dark, "spreads": spreads], in: nil, in: .defaultClient, completionHandler: nil)
        }

        private func renderAnnotations() {
            guard let output, let root else { return }
            let path = ReaderDocumentBuilder.canonicalPath(output.sourceURL)
            let ranges = annotations.filter { !$0.quote.isEmpty && ReaderDocumentBuilder.canonicalPath(root.appendingPathComponent($0.position.chapter)) == path }
                .map(\.rangeArguments)
            webView?.callAsyncJavaScript("window.__folioRenderAnnotations(items)", arguments: ["items": ranges],
                in: nil, in: .defaultClient, completionHandler: nil)
        }

        private func applyTarget() {
            guard let target else { return }
            let fragment = URLComponents(url: target, resolvingAgainstBaseURL: false)?.fragment ?? ""
            webView?.callAsyncJavaScript("window.__folioPagedTarget(fragment, last, anchor, request)",
                arguments: ["fragment": fragment, "last": initialLastPage, "request": targetRequest,
                            "anchor": initialAnchor.map { $0.arguments as Any } ?? NSNull()],
                in: nil, in: .defaultClient, completionHandler: nil)
        }

        func turn(_ direction: Int) {
            guard ready else { return }
            webView?.callAsyncJavaScript("window.__folioPagedTurn(delta)", arguments: ["delta": direction < 0 ? -1 : 1],
                in: nil, in: .defaultClient, completionHandler: nil)
        }

        private func moveChapter(_ direction: Int) {
            guard let target else { return }
            let index = chapterIndex(target) + (direction < 0 ? -1 : 1)
            guard chapters.indices.contains(index) else { return }
            let destination = chapters[index]
            select(destination, lastPage: direction < 0)
            notifyNavigation(destination)
        }

        private func notifyNavigation(_ destination: URL) {
            let version = generation
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == version else { return }
                self.onNavigate?(destination)
            }
        }

        private func follow(_ destination: URL) {
            guard destination.isFileURL, let output else { return }
            var resolved = destination
            if ReaderDocumentBuilder.canonicalPath(destination) == ReaderDocumentBuilder.canonicalPath(output.wrapperURL) {
                var parts = URLComponents(url: output.sourceURL, resolvingAgainstBaseURL: false)!
                parts.fragment = URLComponents(url: destination, resolvingAgainstBaseURL: false)?.fragment
                resolved = parts.url ?? output.sourceURL
            }
            guard allowedPaths.contains(ReaderDocumentBuilder.canonicalPath(resolved)) else { return }
            select(resolved)
            notifyNavigation(resolved)
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let output,
                  let frameURL = message.frameInfo.request.url,
                  ReaderDocumentBuilder.canonicalPath(frameURL) == ReaderDocumentBuilder.canonicalPath(output.wrapperURL),
                  let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
            switch type {
            case "ready":
                ready = true
                location.error = nil
                applyStyle()
                applyTarget()
                renderAnnotations()
            case "selection":
                if ready { onSelection?(ReaderSelection(source: output.sourceURL, message: body["selection"])) }
            case "position":
                // Initial layout and stale same-document fragment callbacks
                // must not replace the saved text while restoration is pending.
                guard ready, pagination?.owner === self, body["request"] as? Int == targetRequest,
                      let page = body["page"] as? Int, let count = body["count"] as? Int,
                      let endPage = body["endPage"] as? Int, let visiblePages = body["visiblePages"] as? Int,
                      page >= 1, page <= endPage, endPage <= count, count < 1_000_000,
                      visiblePages == 1 || visiblePages == 2, endPage - page < visiblePages else { return }
                location.isLoading = false
                location.page = page
                location.endPage = endPage
                location.count = count
                location.visiblePages = visiblePages
                location.isRightToLeft = body["rtl"] as? Bool ?? false
                location.chapterIndex = chapterIndex(output.sourceURL)
                location.chapterCount = chapters.count
                if let target, let anchor = ReaderTextAnchor(message: body["anchor"]) {
                    pagination?.remember(target, anchor: anchor)
                    onAnchor?(target, anchor)
                }
                publish()
            case "boundary":
                if ready, let delta = body["delta"] as? Int, delta == -1 || delta == 1 { moveChapter(delta) }
            case "link":
                if let text = body["url"] as? String, let destination = URL(string: text) { follow(destination) }
            default: break
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let destination = action.request.url else { decisionHandler(.cancel); return }
            if destination.absoluteString == "about:blank" { decisionHandler(.allow); return }
            if action.navigationType == .linkActivated {
                decisionHandler(.cancel)
                follow(destination)
                return
            }
            guard action.targetFrame?.isMainFrame != false, destination.isFileURL, let output,
                  ReaderDocumentBuilder.canonicalPath(destination) == ReaderDocumentBuilder.canonicalPath(output.wrapperURL) else {
                decisionHandler(.cancel); return
            }
            decisionHandler(.allow)
        }

        private func fail() {
            ready = false
            location.isLoading = false
            location.error = L("Не удалось открыть режим чтения.")
            publish()
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            guard navigation === self.navigation else { return }
            if (error as NSError).code != NSURLErrorCancelled { reportNavigationFailure(error); fail() }
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            guard navigation === self.navigation else { return }
            if (error as NSError).code != NSURLErrorCancelled { reportNavigationFailure(error); fail() }
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { fail() }

        private func reportNavigationFailure(_ error: Error) {
            #if FOLIO_PAGED_READER_TESTS
            let error = error as NSError
            print("Paged navigation failure: \(error.domain) \(error.code), \(error.userInfo)")
            #endif
        }

        func invalidate() {
            generation += 1
            task?.cancel()
            worker?.cancel()
            navigation = nil
            output?.removeGeneratedFiles()
            output = nil
            if pagination?.owner === self {
                pagination?.turnPage = nil
                pagination?.owner = nil
            }
            onNavigate = nil
            onAnchor = nil
            onSelection = nil
            ready = false
        }
    }
}
