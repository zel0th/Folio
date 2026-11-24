import SwiftUI
import WebKit

/// Renders a private, generated wrapper, never an original EPUB page directly.
/// Each chapter navigation is routed back through the same CSP wrapper.
struct EPUBPreview: NSViewRepresentable {
    let url: URL
    let rootURL: URL
    var revision: Int = 0
    var readerStyle: EPUBReaderStyle? = nil
    var allowedDocuments: [URL] = []
    var onNavigate: ((URL) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.allowsMagnification = true
        view.underPageBackgroundColor = .textBackgroundColor
        return view
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onNavigate = onNavigate
        coordinator.allowedPaths = Set(allowedDocuments.map(ReaderDocumentBuilder.canonicalPath))
        coordinator.sourceURL = url
        guard let data = try? Data(contentsOf: url),
              let original = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else { return }
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970 ?? 0
        let fingerprint = "\(url.absoluteString):\(data.hashValue):\(modified):\(revision):\(String(describing: readerStyle))"
        guard coordinator.fingerprint != fingerprint else { return }
        coordinator.fingerprint = fingerprint
        // The policy precedes untrusted markup; reader overrides stay outside EPUB data.
        let safe = ReaderDocumentBuilder.wrap(original, style: readerStyle)
        let safeURL = url.deletingLastPathComponent().appendingPathComponent(".folio-preview-\(coordinator.id).html")
        do {
            try safe.write(to: safeURL, atomically: true, encoding: .utf8)
            if let oldURL = coordinator.previewURL, oldURL != safeURL {
                try? FileManager.default.removeItem(at: oldURL)
            }
            coordinator.previewURL = safeURL
            var destination = URLComponents(url: safeURL, resolvingAgainstBaseURL: false)!
            destination.fragment = URLComponents(url: url, resolvingAgainstBaseURL: false)?.fragment
            webView.loadFileURL(destination.url ?? safeURL, allowingReadAccessTo: rootURL)
        } catch {
            webView.loadHTMLString("<p>\(L("Не удалось открыть предпросмотр."))</p>", baseURL: nil)
        }
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        nsView.navigationDelegate = nil
        coordinator.onNavigate = nil
        nsView.stopLoading()
        if let url = coordinator.previewURL { try? FileManager.default.removeItem(at: url) }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let id = UUID().uuidString
        var fingerprint: String?
        var previewURL: URL?
        var sourceURL: URL?
        var allowedPaths = Set<String>()
        var onNavigate: ((URL) -> Void)?

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let destination = action.request.url else { decisionHandler(.cancel); return }
            if destination.absoluteString == "about:blank" { decisionHandler(.allow); return }
            if destination.isFileURL, ReaderDocumentBuilder.canonicalPath(destination) == previewURL.map(ReaderDocumentBuilder.canonicalPath) {
                decisionHandler(.allow)
                return
            }
            guard action.navigationType == .linkActivated,
                  destination.isFileURL,
                  allowedPaths.contains(ReaderDocumentBuilder.canonicalPath(destination)),
                  onNavigate != nil else { decisionHandler(.cancel); return }
            decisionHandler(.cancel)
            DispatchQueue.main.async { [weak self] in self?.onNavigate?(destination) }
        }
    }
}
