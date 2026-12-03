#if FOLIO_COVER_BROWSER_TESTS
import AppKit
import WebKit

func L(_ source: String) -> String { source }

private final class CoverSelectionProbe: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    var selections = 0
    var ready = false
    var loaded = false

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded = true }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        if body["type"] as? String == "ready" { ready = true }
        if body["type"] as? String == "image" { selections += 1 }
    }
}

@main
@MainActor
enum CoverBrowserRegression {
    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else { fatalError("FAIL cover browser: \(message)") }
    }

    static func pump() { RunLoop.current.run(until: Date().addingTimeInterval(0.03)) }

    static func eventually(_ message: String, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if condition() { return }
            pump()
        }
        fatalError("TIMEOUT cover browser: \(message)")
    }

    static func evaluate(_ script: String, in webView: WKWebView, world: WKContentWorld? = nil) -> Any? {
        var result: Result<Any, Error>?
        webView.callAsyncJavaScript(script, arguments: [:], in: nil, in: world ?? .defaultClient) { result = $0 }
        eventually("JavaScript completion") { result != nil }
        switch result! {
        case .success(let value): return value
        case .failure(let error): fatalError("JavaScript failed: \(error); source: \(script)")
        }
    }

    static func main() throws {
        setbuf(stdout, nil)
        let query = "Дюна / Frank Herbert & + # ? %"
        for provider in [CoverSearchProvider.yandexImages, .litres] {
            let url = provider.searchURL(query: query)
            let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value
            expect(value == query, "search query round-trips for \(provider)")
            expect(url.fragment == nil, "query punctuation does not create fragments")
        }
        let bookSearch = CoverSearchProvider.yandexBooks.searchURL(query: query)
        let bookComponents = URLComponents(url: bookSearch, resolvingAgainstBaseURL: false)!
        expect(bookComponents.percentEncodedPath.hasPrefix("/search/all/"), "Yandex Books uses the verified public search route")
        expect(bookComponents.percentEncodedPath.dropFirst("/search/all/".count).contains("%2F"), "slash stays within the search phrase")
        expect(String(bookComponents.percentEncodedPath.dropFirst("/search/all/".count)).removingPercentEncoding == query, "book search path round-trips Unicode and punctuation")
        expect(bookSearch.query == nil && bookSearch.fragment == nil, "search phrase cannot change the URL structure")
        expect(CoverSearchProvider.yandexBooks.searchURL(query: "  ").path == "/search", "empty query opens the catalogue search")

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let probe = CoverSelectionProbe()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(probe, contentWorld: .defaultClient, name: CoverImagePickerScript.handlerName)
        config.userContentController.addUserScript(WKUserScript(source: CoverImagePickerScript.source,
                                                               injectionTime: .atDocumentEnd,
                                                               forMainFrameOnly: false, in: .defaultClient))
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 600), configuration: config)
        webView.navigationDelegate = probe
        let window = NSWindow(contentRect: webView.frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = webView
        window.orderFrontRegardless()
        defer {
            webView.stopLoading()
            config.userContentController.removeScriptMessageHandler(forName: CoverImagePickerScript.handlerName, contentWorld: .defaultClient)
            window.orderOut(nil)
            window.close()
        }
        let html = #"""
        <!doctype html><html><head>
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
        </head><body>
        <a href="/images/search?img_url=https%3A%2F%2Fimages.example.org%2Foriginal.jpg"><img id="original" src="/thumb.jpg" width="100" height="150"></a>
        <img id="lazy" data-src="/lazy.jpg" src="data:image/gif;base64,AA==" width="100" height="150">
        <img id="sizes" src="/small.jpg" srcset="/medium.jpg 400w, /large.jpg 1600w, /tiny.jpg 100w" width="100" height="150">
        <div data-bem='{"serp-item":{"origUrl":"https://images.example.org/full.jpg"}}'><img id="tile" src="/tile-thumb.jpg" width="100" height="150"></div>
        <a href="https://images.example.org/cover.png"><img id="anchor" src="/anchor-thumb.jpg" width="100" height="150"></a>
        <img id="invalid" data-original="file:///etc/passwd" data-src="javascript:alert(1)" src="data:image/png;base64,AA==">
        <div id="background" style="background-image: url('/background.jpg'); width: 100px; height: 150px"></div>
        </body></html>
        """#
        webView.loadHTMLString(html, baseURL: URL(string: "https://catalogue.example.org/search"))
        eventually("fixture document loads") { probe.loaded }
        expect((evaluate("return document.getElementById('original') !== null", in: webView) as? Bool) == true, "fixture DOM is available")
        expect((evaluate("return typeof window.__folioCoverPicker", in: webView) as? String) == "object", "isolated image picker script runs")
        eventually("isolated image picker is ready") { probe.ready }
        func candidates(_ id: String) -> [String] {
            evaluate("return window.__folioCoverPicker.candidatesForElement(document.getElementById('\(id)'))", in: webView) as? [String] ?? []
        }
        expect(candidates("original").first == "https://images.example.org/original.jpg", "original image query takes priority over the thumbnail")
        expect(candidates("lazy").first == "https://catalogue.example.org/lazy.jpg", "lazy image URL resolves against the page")
        expect(candidates("sizes").first == "https://catalogue.example.org/large.jpg", "largest srcset candidate is preferred")
        expect(candidates("tile").first == "https://images.example.org/full.jpg", "original URL from Yandex tile data is preferred")
        expect(candidates("anchor").first == "https://images.example.org/cover.png", "direct image link takes priority over thumbnail")
        expect(candidates("invalid").isEmpty, "non-network image sources are rejected")
        expect(candidates("background").first == "https://catalogue.example.org/background.jpg", "CSS cover images are selectable")
        expect((evaluate("return typeof window.__folioCoverPicker", in: webView, world: .page) as? String) == "undefined", "page scripts cannot access the isolated picker")
        expect((evaluate("return typeof window.webkit?.messageHandlers?.folioCoverPicker", in: webView, world: .page) as? String) == "undefined", "page scripts cannot access the native selection handler")
        _ = evaluate("""
        window.__folioCoverPicker.setEnabled(true);
        document.getElementById('original').dispatchEvent(new MouseEvent('click', { bubbles: true, altKey: true }));
        return true;
        """, in: webView)
        pump()
        expect(probe.selections == 0, "synthetic page events cannot trigger a cover download")
        _ = evaluate("""
        const image = document.createElement('img');
        image.id = 'dynamic'; image.setAttribute('data-original', '/dynamic-original.jpg');
        document.body.appendChild(image); return true;
        """, in: webView)
        expect(candidates("dynamic").first == "https://catalogue.example.org/dynamic-original.jpg", "images added after search updates can be selected")
        let model = CoverSearchBrowserModel(query: "Дюна")
        expect(!model.webView.configuration.websiteDataStore.isPersistent, "cover sites do not share persistent browser cookies")
        expect(model.selectedCover == nil, "opening the browser cannot replace a book cover")
        model.stop()
        print("PASS cover browser: provider URLs, image resolution, isolated WebKit bridge and explicit selection")
    }
}
#endif
