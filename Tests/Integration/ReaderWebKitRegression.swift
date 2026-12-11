import AppKit
import WebKit

#if FOLIO_READER_WEBKIT_TESTS
// This runner tests the reader without loading the application or user defaults.
func L(_ source: String) -> String { source }

private final class ReaderFrameProbe: NSObject, WKScriptMessageHandler {
    var frames: [String: WKFrameInfo] = [:]

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard !message.frameInfo.isMainFrame, let heading = message.body as? String, !heading.isEmpty else { return }
        frames[heading] = message.frameInfo
    }
}

@main
@MainActor
enum ReaderWebKitRegression {
    static func expect(_ condition: @autoclosure () -> Bool, _ description: String) {
        guard condition() else { fatalError("FAIL reader WebKit: \(description)") }
    }

    static func pump(_ seconds: TimeInterval = 0.05) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    static func eventually(_ description: String, timeout: TimeInterval = 25, _ predicate: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() { return }
            pump()
        }
        fatalError("TIMEOUT reader WebKit: \(description)")
    }

    static func evaluate(_ source: String, in webView: WKWebView, frame: WKFrameInfo? = nil) -> Any? {
        var result: Result<Any, Error>?
        webView.callAsyncJavaScript(source, arguments: [:], in: frame, in: .defaultClient) { result = $0 }
        let deadline = Date().addingTimeInterval(5)
        while result == nil && Date() < deadline { pump() }
        if case .success(let value)? = result { return value }
        if case .failure(let error)? = result {
            let detail = error as NSError
            print("JavaScript evaluation failed in \(frame?.request.url?.absoluteString ?? "main frame"): \(detail), \(detail.userInfo); source: \(source)")
        } else {
            print("JavaScript evaluation timed out in \(frame?.request.url?.absoluteString ?? "main frame"); source: \(source)")
        }
        return nil
    }

    static func main() throws {
        setbuf(stdout, nil)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Folio-Reader-WebKit-\(UUID().uuidString)")
        let book = root.appendingPathComponent("Book", isDirectory: true)
        let alias = root.appendingPathComponent("Alias", isDirectory: true)
        try FileManager.default.createDirectory(at: book, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: book)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = book.appendingPathComponent("first.xhtml")
        let second = book.appendingPathComponent("second.xhtml")
        let paragraphs = (0..<100).map { "<p>Paragraph \($0): continuous reading keeps all of this chapter on one scrolling surface.</p>" }.joined()
        let firstHTML = """
        <html><head><style>p { color: red; }</style></head><body>
        <h1>First chapter</h1><a id="next" href="second.xhtml#target">Next chapter</a>
        <a id="external" href="https://example.invalid/">External link</a>
        <script>document.documentElement.setAttribute('data-book-code', 'ran');</script>
        <img src="missing.png" onerror="document.documentElement.setAttribute('data-book-code', 'ran')">
        \(paragraphs)</body></html>
        """
        try firstHTML.write(to: first, atomically: true, encoding: .utf8)
        let secondHTML = """
        <html><body><h1>Second chapter</h1><p id='target'>Target anchor</p>
        \(paragraphs)<p>В конце ряда стоял маяк 🗼.</p>
        <p id='reading'>Здесь читатель <em>остановился</em> в середине длинной главы.</p>
        \(paragraphs)</body></html>
        """
        try secondHTML.write(to: second, atomically: true, encoding: .utf8)

        let coordinator = EPUBContinuousReader.Coordinator()
        let webView = EPUBContinuousReader.makeWebView(coordinator: coordinator)
        // Local file frames are separate origins. Record their actual frame
        // identities instead of bypassing WebKit's same-origin isolation.
        let probe = ReaderFrameProbe()
        webView.configuration.userContentController.add(probe, contentWorld: .defaultClient, name: "folioTestProbe")
        webView.configuration.userContentController.addUserScript(WKUserScript(
            source: "if (window !== window.top) window.webkit.messageHandlers.folioTestProbe.postMessage(document.querySelector('h1')?.textContent || '')",
            injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: .defaultClient))
        webView.frame = NSRect(x: 0, y: 0, width: 900, height: 650)
        let window = NSWindow(contentRect: webView.frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = webView
        window.orderFrontRegardless()
        defer {
            EPUBContinuousReader.dismantleNSView(webView, coordinator: coordinator)
            webView.configuration.userContentController.removeScriptMessageHandler(forName: "folioTestProbe", contentWorld: .defaultClient)
            window.orderOut(nil)
            window.close()
        }
        coordinator.allowedPaths = Set([first, second].map(ReaderDocumentBuilder.canonicalPath))
        var navigated: [URL] = []
        coordinator.onNavigate = { navigated.append($0) }
        var positions: [(URL, ReaderTextAnchor)] = []
        coordinator.onAnchor = { positions.append(($0,$1)) }
        coordinator.build(root: alias,
                          chapters: [alias.appendingPathComponent(first.lastPathComponent), alias.appendingPathComponent(second.lastPathComponent)],
                          style: EPUBReaderStyle(fontSize: 21, dark: false), target: first)

        eventually("generated shell loads") {
            webView.url?.lastPathComponent.hasPrefix(".folio-reader-") == true && !webView.isLoading
        }
        eventually("isolated layout script expands the first chapter") {
            (evaluate("return document.querySelector('iframe')?.getBoundingClientRect().height > 3000", in: webView) as? Bool) == true
        }
        expect(webView.configuration.defaultWebpagePreferences.allowsContentJavaScript == false, "EPUB scripting is disabled")
        expect(!webView.configuration.websiteDataStore.isPersistent, "reader uses a private data store")
        expect((evaluate("return document.querySelectorAll('iframe').length", in: webView) as? Int) == 2, "one shell contains both chapters")
        eventually("first chapter frame can be inspected in its own origin") { probe.frames["First chapter"] != nil }
        let firstFrame = probe.frames["First chapter"]!
        eventually("image error event has completed") {
            (evaluate("return document.images[0].complete", in: webView, frame: firstFrame) as? Bool) == true
        }
        let diagnostics = evaluate("""
            return JSON.stringify({
                title: document.querySelector('h1')?.textContent,
                scripts: document.scripts.length,
                imgs: document.images.length,
                attrs: Array.from(document.images, image => image.getAttribute('onerror')),
                marker: document.documentElement.getAttribute('data-book-code'),
                html: document.body.innerHTML.slice(0, 700)
            })
            """, in: webView, frame: firstFrame)
        print("Reader chapter DOM: \(diagnostics ?? "unavailable")")
        // Disabling content JavaScript may discard executable nodes or handler
        // attributes during parsing. Prove the payload was supplied using the
        // actual loaded wrapper, then assert its effects never reached the DOM.
        guard let loadedChapter = firstFrame.request.url, loadedChapter.isFileURL else {
            fatalError("Reader probe did not identify a loaded chapter file")
        }
        let loadedHTML = try String(contentsOf: loadedChapter, encoding: .utf8)
        expect(loadedHTML.contains("<script>document.documentElement.setAttribute('data-book-code', 'ran');</script>") &&
               loadedHTML.contains("onerror=\"document.documentElement.setAttribute('data-book-code', 'ran')\""),
               "script and event-handler fixtures are supplied to the actual loaded chapter")
        expect((evaluate("return document.querySelector('h1')?.textContent === 'First chapter'", in: webView, frame: firstFrame) as? Bool) == true,
               "script-blocking assertion inspects the correct rendered chapter")
        expect((evaluate("return document.documentElement.getAttribute('data-book-code') === null", in: webView, frame: firstFrame) as? Bool) == true,
               "book scripts and event handlers never execute")

        let shellURL = webView.url
        pump(0.25)
        let navigationCount = navigated.count
        _ = evaluate("document.getElementById('external').click()", in: webView, frame: firstFrame)
        pump(0.25)
        expect(webView.url == shellURL, "external link cannot navigate the reader")
        expect(navigated.count == navigationCount, "external link does not become a chapter selection")

        _ = evaluate("document.getElementById('next').click()", in: webView, frame: firstFrame)
        eventually("chapter link routes through the native delegate") {
            navigated.contains { ReaderDocumentBuilder.canonicalPath($0) == ReaderDocumentBuilder.canonicalPath(second) && $0.fragment == "target" }
        }
        eventually("cross-chapter anchor scrolls the shared surface") {
            (evaluate("return window.scrollY > 3000 && Math.abs(document.querySelectorAll('iframe')[1].getBoundingClientRect().top) < 500", in: webView) as? Bool) == true
        }
        expect(webView.url == shellURL, "chapter links keep the continuous shell")
        expect((evaluate("return document.querySelectorAll('iframe')[1].getBoundingClientRect().height > 3000", in: webView) as? Bool) == true,
               "target chapter is fully expanded without inner pagination")

        // Drive a real shell scroll. Calculate the expected glyph independently
        // in the chapter's own origin, rather than invoking the reader's helpers.
        func markerTop(in frame: WKFrameInfo) -> Double? {
            evaluate("""
                const range=document.createRange(), node=document.getElementById('reading').firstChild;
                range.setStart(node,0);range.setEnd(node,1);
                return range.getBoundingClientRect().top;
                """, in: webView, frame: frame) as? Double
        }
        func markerIsVisible(_ frame: WKFrameInfo, index: Int) -> Bool {
            guard let top = markerTop(in: frame),
                  let frameTop = evaluate("return document.querySelectorAll('iframe')[\(index)].getBoundingClientRect().top", in: webView) as? Double
            else { return false }
            return (-1...40).contains(frameTop + top)
        }
        eventually("second chapter is available to the isolated frame probe") { probe.frames["Second chapter"] != nil }
        let readingFrame = probe.frames["Second chapter"]!
        guard let top = markerTop(in: readingFrame) else { fatalError("Missing Cyrillic marker") }
        _ = evaluate("""
            const frame = document.querySelectorAll('iframe')[1];
            window.scrollTo(0,scrollY + frame.getBoundingClientRect().top + \(top) - 8);
            """, in: webView)
        eventually("scrolling records the visible Cyrillic glyph and its own chapter") {
            guard let (source, anchor) = positions.last else { return false }
            return ReaderDocumentBuilder.canonicalPath(source) == ReaderDocumentBuilder.canonicalPath(second)
                && anchor.offset > 4000 && anchor.suffix.hasPrefix("Здесь читатель")
        }
        let saved = positions.last!.1
        coordinator.setStyle(EPUBReaderStyle(fontSize: 29, dark: true))
        eventually("reflow keeps the original glyph visible as preceding chapters grow") {
            (evaluate("return getComputedStyle(document.body).fontSize", in: webView, frame: readingFrame) as? String) == "29px"
                && markerIsVisible(readingFrame, index: 1)
        }
        expect(positions.last?.1 == saved && webView.url == shellURL, "font changes retain the same text anchor without reloading")

        // Place the saved chapter outside the initial lazy load radius. Its
        // earlier neighbours will expand asynchronously during restoration.
        positions.removeAll()
        probe.frames.removeValue(forKey: "Second chapter")
        let late = Array(repeating: alias.appendingPathComponent(first.lastPathComponent), count: 11)
            + [alias.appendingPathComponent(second.lastPathComponent)]
        coordinator.build(root: alias, chapters: late, style: EPUBReaderStyle(fontSize: 16, dark: false),
                          target: second, initialAnchor: saved)
        eventually("a fresh shell restores the exact character in a late lazy chapter") {
            guard let frame = probe.frames["Second chapter"], positions.last?.1 == saved else { return false }
            return markerIsVisible(frame, index: 11)
        }
        pump(0.25)
        expect(positions.allSatisfy { $0.1 == saved }, "programmatic scrolling must not overwrite the bookmark")
        expect(markerIsVisible(probe.frames["Second chapter"]!, index: 11), "late height updates retain the reading position")

        // Both a symlink alias and a canonical source must address the same frame.
        coordinator.select(first.resolvingSymlinksInPath())
        eventually("canonical source can return to the first chapter") {
            (evaluate("return window.scrollY < 5", in: webView) as? Bool) == true
        }
        EPUBContinuousReader.dismantleNSView(webView, coordinator: coordinator)
        let remaining = try FileManager.default.contentsOfDirectory(at: book, includingPropertiesForKeys: nil)
        expect(!remaining.contains { $0.lastPathComponent.hasPrefix(".folio-") }, "closing removes generated reader files")
        let originalAfter = try Data(contentsOf: first)
        expect(originalAfter == firstHTML.data(using: .utf8), "reader never edits the EPUB source")
        print("PASS reader WebKit: real iframe layout, isolated script execution, link policy, continuous chapter anchors, canonical paths and cleanup")
    }
}
#endif
