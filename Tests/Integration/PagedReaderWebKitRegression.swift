import AppKit
import WebKit

#if FOLIO_PAGED_READER_TESTS
func L(_ source: String) -> String { source }

@main
@MainActor
enum PagedReaderWebKitRegression {
    private static var assertions = 0
    private static var diagnostics: (() -> String)?
    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        assertions += 1
        guard condition() else { fatalError("FAIL paged reader: \(message)") }
    }
    static func pump(_ seconds: TimeInterval = 0.05) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }
    static func eventually(_ message: String, timeout: TimeInterval = 20, _ predicate: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline { if predicate() { assertions += 1; return }; pump() }
        fatalError("TIMEOUT paged reader: \(message)\n\(diagnostics?() ?? "")")
    }
    static func evaluate(_ source: String, in view: WKWebView) -> Any? {
        var result: Result<Any, Error>?
        view.callAsyncJavaScript(source, arguments: [:], in: nil, in: .defaultClient) { result = $0 }
        let deadline = Date().addingTimeInterval(5)
        while result == nil && Date() < deadline { pump() }
        if case .success(let value)? = result { return value }
        if case .failure(let error)? = result { print("Paged reader JS error: \(error); \(source)") }
        return nil
    }

    static func assertRenderedText(in view: WKWebView) {
        let geometry = evaluate("""
            const h = document.querySelector('h1'), r = h.getBoundingClientRect(), s = getComputedStyle(h);
            return JSON.stringify({rect:r.toJSON(),color:s.color,visibility:s.visibility,display:s.display,
              content:document.getElementById('folio-paged-content').getBoundingClientRect().toJSON(),
              metrics:window.__folioPagedMetrics()});
            """, in: view)
        print("Paged first-page rendering: \(String(describing: geometry))")
        expect((evaluate("""
            const h=document.querySelector('h1'),r=h.getBoundingClientRect(),s=getComputedStyle(h);
            return r.width>0 && r.height>0 && r.left>=0 && r.top>=0 && r.right<=innerWidth && r.bottom<=innerHeight && s.visibility==='visible';
            """, in: view) as? Bool) == true, "first heading is laid out inside the visible viewport")
        var snapshot: NSImage?
        var finished = false
        view.takeSnapshot(with: nil) { image, error in
            snapshot = image; finished = true
            if let error { print("Paged snapshot error: \(error)") }
        }
        eventually("rendered page snapshot available") { finished }
        guard let data = snapshot?.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data) else {
            fatalError("FAIL paged reader: no page bitmap")
        }
        var ink = 0
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                   color.alphaComponent > 0.5 && color.redComponent < 0.7 && color.greenComponent < 0.7 && color.blueComponent < 0.7 { ink += 1 }
            }
        }
        expect(ink > 100, "page snapshot contains visible dark text, not an empty white surface")
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build/LayoutSnapshots")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("reader-paged-light.png"))
    }

    static func main() throws {
        setbuf(stdout, nil)
        NSApplication.shared.setActivationPolicy(.accessory)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Folio-Paged-Tests-\(UUID().uuidString)")
        let book = root.appendingPathComponent("Book", isDirectory: true)
        let alias = root.appendingPathComponent("Alias", isDirectory: true)
        try FileManager.default.createDirectory(at: book, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: book)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = book.appendingPathComponent("first.xhtml"), second = book.appendingPathComponent("second.xhtml")
        let paragraphs = (0..<100).map {
            "<p id='paragraph-\($0)'>Paragraph \($0). A viewport page must keep every line readable and reflow when the font or the window size changes. \(String(repeating: "Pagination preserves the text. ", count: 5))</p>"
        }.joined()
        let svg = "<svg xmlns='http://www.w3.org/2000/svg' width='100' height='100'><rect width='100' height='100' fill='orange'/></svg>"
        try svg.write(to: book.appendingPathComponent("cover.svg"), atomically: true, encoding: .utf8)
        let firstHTML = """
        <html><head><style>body{max-width:100px;background:red}p{color:red}</style></head><body>
        <h1>First chapter</h1><a id='next' href='second.xhtml#paragraph-50'>Next chapter anchor</a>
        <a id='external' href='https://example.invalid/'>External</a>
        <script>document.documentElement.setAttribute('data-book-code','ran')</script>
        <img id='cover' src='cover.svg'><img src='missing.png' onerror="document.documentElement.setAttribute('data-book-code','ran')">
        \(paragraphs)</body></html>
        """
        let secondHTML = "<html><body><h1>Second chapter</h1>\(paragraphs)</body></html>"
        try firstHTML.write(to: first, atomically: true, encoding: .utf8)
        try secondHTML.write(to: second, atomically: true, encoding: .utf8)
        let originalFirst = try Data(contentsOf: first)
        let originalSecond = try Data(contentsOf: second)

        let coordinator = EPUBPagedReader.Coordinator()
        let pagination = ReaderPaginationController()
        let view = EPUBPagedReader.makeWebView(coordinator: coordinator)
        view.frame = NSRect(x: 0, y: 0, width: 900, height: 650)
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderFrontRegardless()
        diagnostics = {
            let metrics = evaluate("return JSON.stringify({ready:document.readyState,metrics:window.__folioPagedMetrics?.(),body:document.body?.innerText?.slice(0,200)})", in: view)
            return "url=\(String(describing: view.url)) loading=\(view.isLoading) location=\(pagination.location) DOM=\(String(describing: metrics))"
        }
        defer {
            EPUBPagedReader.dismantleNSView(view, coordinator: coordinator)
            window.orderOut(nil)
            window.close()
        }
        let chapterURLs = [alias.appendingPathComponent("first.xhtml"), alias.appendingPathComponent("second.xhtml")]
        var navigated: [URL] = []
        func configure(_ target: URL = first, font: Double = 19, dark: Bool = false, revision: Int = 1) {
            coordinator.configure(root: alias, chapters: chapterURLs, allowedDocuments: chapterURLs,
                revision: revision, style: EPUBReaderStyle(fontSize: font, dark: dark), target: target,
                pagination: pagination, onNavigate: { navigated.append($0) })
        }
        configure()
        eventually("current chapter creates multiple rendered pages") {
            !pagination.location.isLoading && pagination.location.count > 3
        }
        expect(pagination.location.page == 1 && pagination.location.chapterIndex == 0, "first page and chapter selected")
        assertRenderedText(in: view)
        expect(view.configuration.defaultWebpagePreferences.allowsContentJavaScript == false, "book JavaScript disabled")
        expect(!view.configuration.websiteDataStore.isPersistent, "private WebKit data store")
        eventually("relative image rendered") {
            (evaluate("return document.getElementById('cover').naturalWidth === 100", in: view) as? Bool) == true
        }
        expect((evaluate("return document.documentElement.getAttribute('data-book-code') === null", in: view) as? Bool) == true,
            "hostile script and event handler cannot execute")
        expect((evaluate("return document.querySelectorAll('iframe').length", in: view) as? Int) == 0, "only one chapter is rendered")
        pagination.move(1)
        eventually("button turns one page") { pagination.location.page == 2 }
        _ = evaluate("window.dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowRight',bubbles:true}));", in: view)
        eventually("right arrow turns a page") { pagination.location.page == 3 }
        _ = evaluate("window.dispatchEvent(new KeyboardEvent('keydown',{key:' ',shiftKey:true,bubbles:true}));", in: view)
        eventually("shift-space turns backward") { pagination.location.page == 2 }
        _ = evaluate("window.dispatchEvent(new WheelEvent('wheel',{deltaX:80,deltaY:0,cancelable:true}));", in: view)
        eventually("horizontal trackpad gesture turns a page") { pagination.location.page == 3 }
        let oldCount = pagination.location.count
        window.setContentSize(NSSize(width: 620, height: 440))
        eventually("resizing recalculates actual column count") { pagination.location.count > oldCount }
        expect(pagination.location.page > 1 && pagination.location.page <= pagination.location.count, "resize retains a reading position")
        let resizedCount = pagination.location.count
        configure(font: 29, dark: true)
        eventually("larger font repaginates the text") { pagination.location.count > resizedCount }
        expect((evaluate("return getComputedStyle(document.documentElement).colorScheme === 'dark'", in: view) as? Bool) == true, "appearance updates without losing chapter")

        let firstWrapper = view.url
        let navigationCount = navigated.count
        _ = evaluate("document.getElementById('external').click()", in: view)
        pump(0.2)
        expect(view.url == firstWrapper && navigated.count == navigationCount, "external link cannot navigate or select a chapter")
        _ = evaluate("document.getElementById('next').click()", in: view)
        eventually("cross-chapter link reaches its anchor page") {
            !pagination.location.isLoading && pagination.location.chapterIndex == 1 && pagination.location.page > 1
        }
        expect(navigated.last?.fragment == "paragraph-50", "anchor survives native navigation callback")
        coordinator.select(first)
        eventually("canonical source selects chapter through symlink root") {
            !pagination.location.isLoading && pagination.location.chapterIndex == 0 && pagination.location.page == 1
        }
        _ = evaluate("window.__folioPagedGo(100000)", in: view)
        eventually("last page available") { pagination.location.page == pagination.location.count }
        pagination.move(1)
        eventually("next at boundary opens next chapter on first page") {
            !pagination.location.isLoading && pagination.location.chapterIndex == 1 && pagination.location.page == 1
        }
        pagination.move(-1)
        eventually("previous at boundary opens prior chapter on last page") {
            !pagination.location.isLoading && pagination.location.chapterIndex == 0 && pagination.location.page == pagination.location.count
        }
        coordinator.select(first)
        eventually("same-chapter selection returns to beginning") { pagination.location.page == 1 }
        let beforeRevision = view.url
        configure(font: 29, dark: true, revision: 2)
        eventually("preview revision rebuilds a chapter") { !view.isLoading && view.url != beforeRevision && !pagination.location.isLoading }
        expect(pagination.location.error == nil, "no reader error")
        _ = evaluate("window.__folioPagedGo(2)", in: view)
        eventually("position ready to restore") { pagination.location.page == 3 }
        _ = evaluate("window.__folioPagedGo(NaN);window.__folioPagedTurn(Infinity);window.__folioPagedTurn(2)", in: view)
        expect(pagination.location.page == 3, "invalid paging commands leave position intact")
        EPUBPagedReader.dismantleNSView(view, coordinator: coordinator)
        let restoredCoordinator = EPUBPagedReader.Coordinator()
        let restoredView = EPUBPagedReader.makeWebView(coordinator: restoredCoordinator)
        restoredView.frame = view.frame
        window.contentView = restoredView
        defer { EPUBPagedReader.dismantleNSView(restoredView, coordinator: restoredCoordinator) }
        diagnostics = {
            let metrics = evaluate("return JSON.stringify({ready:document.readyState,metrics:window.__folioPagedMetrics?.()})", in: restoredView)
            return "restored url=\(String(describing: restoredView.url)) loading=\(restoredView.isLoading) location=\(pagination.location) DOM=\(String(describing: metrics))"
        }
        restoredCoordinator.configure(root: alias, chapters: chapterURLs, allowedDocuments: chapterURLs, revision: 2,
            style: EPUBReaderStyle(fontSize: 29, dark: true), target: first, pagination: pagination, onNavigate: { _ in })
        eventually("returning to paged mode restores session position") {
            restoredView.url != nil && !restoredView.isLoading && !pagination.location.isLoading && pagination.location.page == 3 &&
                (evaluate("return window.__folioPagedMetrics?.().page", in: restoredView) as? Int) == 3
        }
        _ = evaluate("document.documentElement.dir='rtl';window.__folioPagedSetStyle(29,true);window.__folioPagedGo(0)", in: restoredView)
        eventually("RTL chapter uses RTL page layout") { pagination.location.isRightToLeft && pagination.location.page == 1 && pagination.location.count > 3 }
        _ = evaluate("window.dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowLeft',bubbles:true}))", in: restoredView)
        eventually("left arrow advances RTL reading") { pagination.location.page == 2 }
        eventually("RTL pages move toward left-hand columns") {
            (evaluate("return new DOMMatrix(getComputedStyle(document.getElementById('folio-paged-content')).transform).m41 > 0", in: restoredView) as? Bool) == true
        }
        EPUBPagedReader.dismantleNSView(restoredView, coordinator: restoredCoordinator)
        let outside = root.appendingPathComponent("outside.xhtml")
        try "<p>Outside</p>".write(to: outside, atomically: true, encoding: .utf8)
        do {
            _ = try PagedReaderDocumentBuilder.build(rootURL: book, sourceURL: outside, style: EPUBReaderStyle(fontSize: 19, dark: false), token: "escape")
            fatalError("FAIL paged reader: outside-root chapter accepted")
        } catch ReaderDocumentBuilder.BuildError.invalidChapter { assertions += 1 }
        EPUBPagedReader.dismantleNSView(view, coordinator: coordinator)
        let remaining = try FileManager.default.contentsOfDirectory(at: book, includingPropertiesForKeys: nil)
        expect(!remaining.contains { $0.lastPathComponent.hasPrefix(".folio-paged-") }, "closing removes all temporary wrappers")
        let afterFirst = try Data(contentsOf: first), afterSecond = try Data(contentsOf: second)
        expect(afterFirst == originalFirst && afterSecond == originalSecond, "pagination leaves source chapters unchanged")
        print("PASS: \(assertions) paged reader WebKit checks (viewport pages, keyboard/swipe, resize/font reflow, chapter boundaries/anchors, relative images, script/link policy, revision and cleanup)")
    }
}
#endif
