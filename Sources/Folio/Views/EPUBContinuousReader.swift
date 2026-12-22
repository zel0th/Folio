import SwiftUI
import WebKit

/// A single scrolling surface with independently styled, lazily loaded chapters.
/// All EPUB scripts stay disabled. Layout helpers run in WKContentWorld.defaultClient.
struct EPUBContinuousReader: NSViewRepresentable {
    let url: URL
    let rootURL: URL
    let chapterURLs: [URL]
    let revision: Int
    let readerStyle: EPUBReaderStyle
    let allowedDocuments: [URL]
    var initialAnchor: ReaderTextAnchor? = nil
    var onAnchor: ((URL, ReaderTextAnchor) -> Void)? = nil
    var annotations: [ReaderAnnotation] = []
    var onSelection: ((ReaderSelection?) -> Void)? = nil
    let onNavigate: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        Self.makeWebView(coordinator: context.coordinator)
    }

    static func makeWebView(coordinator: Coordinator) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(coordinator, contentWorld: .defaultClient, name: "folioReader")
        configuration.userContentController.addUserScript(WKUserScript(
            source: ReaderTextAnchorScript.source, injectionTime: .atDocumentEnd,
            forMainFrameOnly: false, in: .defaultClient))
        configuration.userContentController.addUserScript(WKUserScript(
            source: ReaderDocumentBuilder.clientScript, injectionTime: .atDocumentEnd,
            forMainFrameOnly: false, in: .defaultClient))
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = coordinator
        webView.allowsMagnification = true
        webView.underPageBackgroundColor = .textBackgroundColor
        coordinator.webView = webView
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onNavigate = onNavigate
        coordinator.onAnchor = onAnchor
        coordinator.onSelection = onSelection
        coordinator.setAnnotations(annotations, root: rootURL)
        coordinator.allowedPaths = Set(allowedDocuments.map(ReaderDocumentBuilder.canonicalPath))
        let buildKey = "\(rootURL.path)|\(revision)|" + chapterURLs.map(\.path).joined(separator: "\n")
        if coordinator.buildKey != buildKey {
            coordinator.buildKey = buildKey
            coordinator.build(root: rootURL, chapters: chapterURLs, style: readerStyle, target: url, initialAnchor: initialAnchor)
        } else {
            coordinator.setStyle(readerStyle)
            if coordinator.selectionKey != url.absoluteString { coordinator.select(url) }
        }
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.invalidate()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "folioReader", contentWorld: .defaultClient)
        webView.configuration.userContentController.removeAllUserScripts()
        webView.navigationDelegate = nil
        webView.stopLoading()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        weak var webView: WKWebView?
        var buildKey: String?
        var selectionKey: String?
        var allowedPaths = Set<String>()
        var onNavigate: ((URL) -> Void)?
        var onAnchor: ((URL, ReaderTextAnchor) -> Void)?
        var onSelection: ((ReaderSelection?) -> Void)?
        private var annotations: [ReaderAnnotation] = []
        private var annotationRoot: URL?
        private var output: ReaderDocumentBuilder.Output?
        private var frameInfos: [String: WKFrameInfo] = [:]
        private var shellReady = false
        private var generation = 0
        private var pendingTarget: URL?
        private var pendingAnchor: ReaderTextAnchor?
        private var currentStyle = EPUBReaderStyle(fontSize: 19, dark: false)
        private var positionVersion = 0
        private var applyingTarget = false
        private var task: Task<Void, Never>?
        private var worker: Task<ReaderDocumentBuilder.Output, Error>?

        #if FOLIO_RESUME_TESTS
        func frameForRegression(index: Int) -> WKFrameInfo? {
            guard let output, output.chapters.indices.contains(index) else { return nil }
            return frameInfos[ReaderDocumentBuilder.canonicalPath(output.chapters[index].wrapperURL)]
        }
        #endif

        func build(root: URL, chapters: [URL], style: EPUBReaderStyle, target: URL, initialAnchor: ReaderTextAnchor? = nil) {
            task?.cancel()
            worker?.cancel()
            generation += 1
            let version = generation
            webView?.stopLoading()
            output?.removeGeneratedFiles()
            output = nil
            shellReady = false
            frameInfos = [:]
            selectionKey = target.absoluteString
            pendingTarget = target
            pendingAnchor = initialAnchor
            currentStyle = style
            positionVersion += 1
            applyingTarget = false
            let worker = Task.detached(priority: .userInitiated) {
                try ReaderDocumentBuilder.build(rootURL: root, chapters: chapters, style: style, token: UUID().uuidString)
            }
            self.worker = worker
            task = Task { @MainActor [weak self] in
                do {
                    let result = try await worker.value
                    guard let self, self.generation == version, !Task.isCancelled, let webView = self.webView else {
                        result.removeGeneratedFiles()
                        return
                    }
                    webView.stopLoading()
                    self.output?.removeGeneratedFiles()
                    self.output = result
                    webView.loadFileURL(result.shellURL.standardizedFileURL.resolvingSymlinksInPath(),
                                        allowingReadAccessTo: root.standardizedFileURL.resolvingSymlinksInPath())
                } catch {
                    guard let self, self.generation == version, !Task.isCancelled else { return }
                    let message = ReaderDocumentBuilder.escape(L("Не удалось открыть режим чтения."))
                    self.webView?.loadHTMLString("<p>\(message)</p>", baseURL: nil)
                }
            }
        }

        func invalidate() {
            generation += 1
            task?.cancel()
            worker?.cancel()
            output?.removeGeneratedFiles()
            output = nil
            onNavigate = nil
            onAnchor = nil
            onSelection = nil
            frameInfos.removeAll()
            positionVersion += 1
        }

        func select(_ url: URL) {
            selectionKey = url.absoluteString
            pendingTarget = url
            pendingAnchor = nil
            positionVersion += 1
            applyingTarget = false
            attemptTarget()
        }

        func setStyle(_ style: EPUBReaderStyle) {
            guard currentStyle != style else { return }
            currentStyle = style
            if shellReady { applyStyle(in: nil) }
            for frame in frameInfos.values { applyStyle(in: frame) }
        }

        func setAnnotations(_ values: [ReaderAnnotation], root: URL) {
            guard annotations != values || annotationRoot != root else { return }
            annotations = values
            annotationRoot = root
            if let output {
                for chapter in output.chapters {
                    if let frame = frameInfos[ReaderDocumentBuilder.canonicalPath(chapter.wrapperURL)] {
                        renderAnnotations(source: chapter.sourceURL, frame: frame)
                    }
                }
            }
        }

        private func renderAnnotations(source: URL, frame: WKFrameInfo) {
            guard let root = annotationRoot else { return }
            let path = ReaderDocumentBuilder.canonicalPath(source)
            let ranges = annotations.filter { !$0.quote.isEmpty && ReaderDocumentBuilder.canonicalPath(root.appendingPathComponent($0.position.chapter)) == path }
                .map(\.rangeArguments)
            webView?.callAsyncJavaScript("window.__folioRenderAnnotations(items)", arguments: ["items": ranges],
                in: frame, in: .defaultClient, completionHandler: nil)
        }

        private func applyStyle(in frame: WKFrameInfo?) {
            webView?.callAsyncJavaScript("window.__folioReadSetStyle(font, dark)",
                arguments: ["font": currentStyle.fontSize, "dark": currentStyle.dark],
                in: frame, in: .defaultClient, completionHandler: nil)
        }

        private func attemptTarget() {
            guard shellReady, !applyingTarget, let target = pendingTarget, let output, let webView,
                  let chapter = output.chapters.first(where: { ReaderDocumentBuilder.canonicalPath($0.sourceURL) == ReaderDocumentBuilder.canonicalPath(target) }) else { return }
            // This also starts a chapter that has not yet entered the lazy-load range.
            webView.callAsyncJavaScript("window.__folioReadGo(index)", arguments: ["index": chapter.index], in: nil, in: .defaultClient, completionHandler: nil)
            guard let frame = frameInfos[ReaderDocumentBuilder.canonicalPath(chapter.wrapperURL)] else { return }
            applyingTarget = true
            let version = positionVersion
            let fragment = URLComponents(url: target, resolvingAgainstBaseURL: false)?.fragment ?? ""
            let arguments: [String: Any] = ["fragment": fragment, "anchor": pendingAnchor.map { $0.arguments as Any } ?? NSNull()]
            webView.callAsyncJavaScript("return window.__folioReadTarget(fragment, anchor)", arguments: arguments, in: frame, in: .defaultClient) { [weak self] result in
                guard let self, self.positionVersion == version, self.pendingTarget == target else { return }
                guard case .success(let value) = result, let location = value as? [String: Any],
                      let y = location["y"] as? Double, y.isFinite else {
                    self.cancelTarget()
                    return
                }
                if let anchor = ReaderTextAnchor(message: location["anchor"]) { self.onAnchor?(chapter.sourceURL, anchor) }
                self.webView?.callAsyncJavaScript("window.__folioReadAnchor(index, y)", arguments: ["index": chapter.index, "y": y], in: nil, in: .defaultClient) { [weak self] _ in
                    guard let self, self.positionVersion == version, self.pendingTarget == target else { return }
                    self.pendingTarget = nil
                    self.pendingAnchor = nil
                    self.applyingTarget = false
                }
            }
        }

        // The shell and each chapter have separate file origins. Pass only the
        // visible rectangle to the correct frame through the isolated world.
        private func recordPosition(_ body: [String: Any], in output: ReaderDocumentBuilder.Output) {
            guard pendingTarget == nil, let index = body["index"] as? Int, output.chapters.indices.contains(index),
                  let top = body["top"] as? Double, top.isFinite, let bottom = body["bottom"] as? Double,
                  bottom.isFinite, bottom > top, let stamp = body["stamp"] as? Int else { return }
            let chapter = output.chapters[index]
            positionVersion += 1
            let version = positionVersion
            guard let frame = frameInfos[ReaderDocumentBuilder.canonicalPath(chapter.wrapperURL)] else { return }
            webView?.callAsyncJavaScript("return window.__folioReadCapture(top, bottom)",
                arguments: ["top": top, "bottom": bottom], in: frame, in: .defaultClient) { [weak self] result in
                guard let self, self.positionVersion == version, self.pendingTarget == nil,
                      case .success(let value) = result, let location = value as? [String: Any],
                      let y = location["y"] as? Double, y.isFinite else { return }
                self.webView?.callAsyncJavaScript("window.__folioReadPin(index, y, stamp)",
                    arguments: ["index": index, "y": y, "stamp": stamp], in: nil, in: .defaultClient, completionHandler: nil)
                if let anchor = ReaderTextAnchor(message: location["anchor"]) { self.onAnchor?(chapter.sourceURL, anchor) }
                if self.selectionKey != chapter.sourceURL.absoluteString {
                    self.selectionKey = chapter.sourceURL.absoluteString
                    self.onNavigate?(chapter.sourceURL)
                }
            }
        }

        private func cancelTarget() {
            if pendingTarget != nil { positionVersion += 1 }
            pendingTarget = nil
            pendingAnchor = nil
            applyingTarget = false
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let output, let body = message.body as? [String: Any], let type = body["type"] as? String,
                  let frameURL = message.frameInfo.request.url else { return }
            let path = ReaderDocumentBuilder.canonicalPath(frameURL)
            if message.frameInfo.isMainFrame, path == ReaderDocumentBuilder.canonicalPath(output.shellURL) {
                switch type {
                case "shellReady":
                    shellReady = true
                    applyStyle(in: nil)
                    attemptTarget()
                case "position":
                    recordPosition(body, in: output)
                case "interaction":
                    cancelTarget()
                default: break
                }
                return
            }
            guard !message.frameInfo.isMainFrame,
                  let chapter = output.chapters.first(where: { ReaderDocumentBuilder.canonicalPath($0.wrapperURL) == path }) else { return }
            if type == "height", let height = body["height"] as? NSNumber, height.doubleValue.isFinite {
                // WebKit's render coordinates have practical bounds; malformed book
                // CSS must not allocate an unbounded iframe layout surface.
                let value = min(16_000_000, max(1, height.doubleValue))
                let arguments: [String: Any] = ["index": chapter.index, "height": value, "y": body["y"] ?? NSNull()]
                webView?.callAsyncJavaScript("window.__folioReadHeight(index, height, y)", arguments: arguments, in: nil, in: .defaultClient, completionHandler: nil)
            } else if type == "chapterReady" {
                frameInfos[ReaderDocumentBuilder.canonicalPath(chapter.wrapperURL)] = message.frameInfo
                applyStyle(in: message.frameInfo)
                renderAnnotations(source: chapter.sourceURL, frame: message.frameInfo)
                attemptTarget()
                if pendingTarget == nil {
                    webView?.callAsyncJavaScript("window.__folioReadFrameReady(index)", arguments: ["index": chapter.index],
                        in: nil, in: .defaultClient, completionHandler: nil)
                }
            } else if type == "selection" {
                onSelection?(ReaderSelection(source: chapter.sourceURL, message: body["selection"]))
            } else if type == "interaction" {
                cancelTarget()
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let destination = action.request.url else { decisionHandler(.cancel); return }
            if destination.absoluteString == "about:blank" { decisionHandler(.allow); return }
            guard let output, destination.isFileURL else { decisionHandler(.cancel); return }
            let path = ReaderDocumentBuilder.canonicalPath(destination)
            let wrapper = output.chapters.first { ReaderDocumentBuilder.canonicalPath($0.wrapperURL) == path }
            if action.navigationType == .linkActivated {
                var resolved = destination
                if let wrapper {
                    var parts = URLComponents(url: wrapper.sourceURL, resolvingAgainstBaseURL: false)!
                    parts.fragment = URLComponents(url: destination, resolvingAgainstBaseURL: false)?.fragment
                    resolved = parts.url ?? wrapper.sourceURL
                }
                guard allowedPaths.contains(ReaderDocumentBuilder.canonicalPath(resolved)) else { decisionHandler(.cancel); return }
                decisionHandler(.cancel)
                select(resolved)
                let version = generation
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.generation == version else { return }
                    self.onNavigate?(resolved)
                }
                return
            }
            if path == ReaderDocumentBuilder.canonicalPath(output.shellURL) ||
                (wrapper != nil && action.targetFrame?.isMainFrame != true) {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }
    }
}
