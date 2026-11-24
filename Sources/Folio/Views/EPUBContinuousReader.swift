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
        coordinator.allowedPaths = Set(allowedDocuments.map(ReaderDocumentBuilder.canonicalPath))
        let buildKey = "\(rootURL.path)|\(revision)|\(readerStyle)|" + chapterURLs.map(\.path).joined(separator: "\n")
        if coordinator.buildKey != buildKey {
            coordinator.buildKey = buildKey
            coordinator.build(root: rootURL, chapters: chapterURLs, style: readerStyle, target: url)
        } else if coordinator.selectionKey != url.absoluteString {
            coordinator.select(url)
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
        private var output: ReaderDocumentBuilder.Output?
        private var frameInfos: [String: WKFrameInfo] = [:]
        private var shellReady = false
        private var generation = 0
        private var pendingTarget: URL?
        private var applyingTarget = false
        private var task: Task<Void, Never>?
        private var worker: Task<ReaderDocumentBuilder.Output, Error>?

        func build(root: URL, chapters: [URL], style: EPUBReaderStyle, target: URL) {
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
                    webView.loadFileURL(result.shellURL, allowingReadAccessTo: root)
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
        }

        func select(_ url: URL) {
            selectionKey = url.absoluteString
            pendingTarget = url
            applyingTarget = false
            attemptTarget()
        }

        private func attemptTarget() {
            guard shellReady, !applyingTarget, let target = pendingTarget, let output, let webView,
                  let chapter = output.chapters.first(where: { ReaderDocumentBuilder.canonicalPath($0.sourceURL) == ReaderDocumentBuilder.canonicalPath(target) }) else { return }
            // This also starts a chapter that has not yet entered the lazy-load range.
            webView.callAsyncJavaScript("window.__folioReadGo(index)", arguments: ["index": chapter.index], in: nil, in: .defaultClient, completionHandler: nil)
            guard let frame = frameInfos[ReaderDocumentBuilder.canonicalPath(chapter.wrapperURL)] else { return }
            applyingTarget = true
            let version = generation
            let fragment = URLComponents(url: target, resolvingAgainstBaseURL: false)?.fragment ?? ""
            webView.callAsyncJavaScript("return window.__folioReadTarget(fragment)", arguments: ["fragment": fragment], in: frame, in: .defaultClient) { [weak self] result in
                guard let self, self.generation == version, self.pendingTarget == target else { return }
                let y: Double
                if case .success(let value) = result, let number = value as? NSNumber, number.doubleValue.isFinite { y = number.doubleValue } else { y = 0 }
                self.webView?.callAsyncJavaScript("window.__folioReadAnchor(index, y)", arguments: ["index": chapter.index, "y": y], in: nil, in: .defaultClient) { [weak self] _ in
                    guard let self, self.generation == version, self.pendingTarget == target else { return }
                    self.pendingTarget = nil
                    self.applyingTarget = false
                }
            }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let output, let body = message.body as? [String: Any], let type = body["type"] as? String,
                  let frameURL = message.frameInfo.request.url else { return }
            let path = ReaderDocumentBuilder.canonicalPath(frameURL)
            if message.frameInfo.isMainFrame, path == ReaderDocumentBuilder.canonicalPath(output.shellURL) {
                switch type {
                case "shellReady":
                    shellReady = true
                    attemptTarget()
                case "position":
                    guard pendingTarget == nil, let index = body["index"] as? Int, output.chapters.indices.contains(index) else { return }
                    let source = output.chapters[index].sourceURL
                    if selectionKey != source.absoluteString {
                        selectionKey = source.absoluteString
                        let version = generation
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.generation == version else { return }
                            self.onNavigate?(source)
                        }
                    }
                case "interaction":
                    pendingTarget = nil
                    applyingTarget = false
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
                webView?.callAsyncJavaScript("window.__folioReadHeight(index, height)", arguments: ["index": chapter.index, "height": value], in: nil, in: .defaultClient, completionHandler: nil)
            } else if type == "chapterReady" {
                frameInfos[ReaderDocumentBuilder.canonicalPath(chapter.wrapperURL)] = message.frameInfo
                attemptTarget()
            } else if type == "interaction" {
                pendingTarget = nil
                applyingTarget = false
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
