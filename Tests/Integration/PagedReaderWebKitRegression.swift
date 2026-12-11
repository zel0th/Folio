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
        // A standalone runner owns AppKit's event dispatch as well as the run
        // loop. Without it, WindowServer visibility events remain queued and
        // WebKit correctly treats an apparently ordered window as hidden.
        let deadline = Date().addingTimeInterval(seconds)
        repeat {
            for _ in 0..<32 {
                guard let event = NSApplication.shared.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: true) else { break }
                NSApplication.shared.sendEvent(event)
            }
            NSApplication.shared.updateWindows()
            RunLoop.current.run(until: min(deadline, Date().addingTimeInterval(0.005)))
        } while Date() < deadline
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

    /// Text-node ranges expose each line fragment, including any fragment which
    /// a viewport would otherwise hide. Check the real laid-out glyph bounds.
    static func assertTextBounds(in view: WKWebView, context: String, minimumLines: Int = 3) {
        let result = evaluate("""
            const m=window.__folioPagedMetrics(), content=document.getElementById('folio-paged-content');
            const slots=Array.from({length:m.visiblePages},(_,i)=>({
              left:m.canvasLeft+i*m.stride+m.gutter,
              right:m.canvasLeft+i*m.stride+m.gutter+m.contentWidth}));
            const walker=document.createTreeWalker(content,NodeFilter.SHOW_TEXT);
            let node, lines=0, bad=[];
            while(node=walker.nextNode()) {
              if(!node.textContent.trim() || node.parentElement.closest('style,script,template')) continue;
              const range=document.createRange();range.selectNodeContents(node);
              for(const r of range.getClientRects()) {
                if(r.width<0.1 || r.height<0.1 || r.right<=m.canvasLeft || r.left>=m.canvasLeft+m.canvasWidth) continue;
                lines++;
                const inside=slots.some(s=>r.left>=s.left-2 && r.right<=s.right+2);
                if(!inside || r.top<m.top-2 || r.bottom>m.bottom+2)
                  bad.push({text:node.textContent.slice(0,35),rect:r.toJSON()});
              }
            }
            return JSON.stringify({lines,bad:bad.slice(0,8),metrics:m});
            """, in: view) as? String
        guard let result, let data = result.data(using: .utf8),
              let report = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let lines = report["lines"] as? Int, let bad = report["bad"] as? [[String: Any]] else {
            fatalError("FAIL paged reader: missing text geometry (\(context))")
        }
        if !bad.isEmpty { print("Text bounds (\(context)): \(result)") }
        expect(lines >= minimumLines, "\(context): visible text lines exist")
        expect(bad.isEmpty, "\(context): every text line remains inside its page's horizontal and vertical margins")
    }

    @discardableResult
    static func saveSnapshot(of view: WKWebView, named name: String) -> NSBitmapImageRep {
        var snapshot: NSImage?
        var finished = false
        view.takeSnapshot(with: nil) { image, error in
            snapshot = image; finished = true
            if let error { print("Paged snapshot error: \(error)") }
        }
        eventually("\(name) snapshot available") { finished }
        guard let data = snapshot?.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data) else {
            fatalError("FAIL paged reader: no page bitmap")
        }
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build/LayoutSnapshots")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent(name + ".png"))
        return bitmap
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
        let bitmap = saveSnapshot(of: view, named: "reader-paged-light")
        var ink = 0
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                   color.alphaComponent > 0.5 && color.redComponent < 0.7 && color.greenComponent < 0.7 && color.blueComponent < 0.7 { ink += 1 }
            }
        }
        expect(ink > 100, "page snapshot contains visible dark text, not an empty white surface")
    }

    /// The expected offset and glyph come from the original chapter, independently
    /// of the JS encoder. No previous controller, page count or layout is reused.
    static func checkTextRestoration(in window: NSWindow, book: URL) throws {
        let source = book.appendingPathComponent("Глава вторая.xhtml")
        let before = String(repeating: "Над рекой мерцал огонёк 🔖. ", count: 190) + "Неожиданный поворот. "
        let after = String(repeating: " С каждой новой строкой пейзаж менялся.", count: 170)
        let html = "<html lang='ru'><body><p>\(before)<em id='passage'>Якорь чтения</em>\(after)</p></body></html>"
        try html.write(to: source, atomically: true, encoding: .utf8)
        guard let seed = ReaderTextAnchor(message: ["offset": before.utf16.count,
            "prefix": "Неожиданный поворот. ", "suffix": "Якорь чтения"]) else {
            fatalError("Invalid text-anchor fixture")
        }
        let coordinator = EPUBPagedReader.Coordinator()
        let pagination = ReaderPaginationController()
        let view = EPUBPagedReader.makeWebView(coordinator: coordinator)
        view.frame = window.contentView!.bounds
        window.contentView = view
        defer { EPUBPagedReader.dismantleNSView(view, coordinator: coordinator) }
        var reported: [ReaderTextAnchor] = []
        func configure(font: Double, spreads: Bool) {
            coordinator.configure(root: book, chapters: [source], allowedDocuments: [source], revision: 0,
                style: EPUBReaderStyle(fontSize: font, dark: false), target: source,
                pagination: pagination, spreads: spreads, initialAnchor: seed,
                onAnchor: { url, anchor in
                    expect(url == source, "position belongs to the original chapter, not a generated wrapper")
                    reported.append(anchor)
                }, onNavigate: { _ in })
        }
        func visiblePassage(font: Int) -> Bool {
            (evaluate("""
                const m=window.__folioPagedMetrics?.(), node=document.getElementById('passage')?.firstChild;
                if (!m || !node || parseFloat(getComputedStyle(node.parentElement).fontSize)!==\(font)) return false;
                const range=document.createRange();range.setStart(node,0);range.setEnd(node,1);
                const r=range.getBoundingClientRect();
                return m.anchor?.offset===\(before.utf16.count) && r.width>0 && r.top>=m.top-2 && r.bottom<=m.bottom+2 &&
                  Array.from({length:m.visiblePages},(_,i)=>m.canvasLeft+i*m.stride+m.gutter)
                    .some(left=>r.left>=left-2 && r.right<=left+m.contentWidth+2);
                """, in: view) as? Bool) == true
        }
        diagnostics = { "Cyrillic fixture location=\(pagination.location) offsets=\(reported.map(\.offset))" }
        configure(font: 17, spreads: true)
        eventually("fresh spread shows the exact Cyrillic glyph after supplementary Unicode characters") {
            !pagination.location.isLoading && pagination.location.page > 1 && !reported.isEmpty && visiblePassage(font: 17)
        }
        expect(reported.allSatisfy { $0.offset == seed.offset && $0.suffix.hasPrefix("Якорь чтения") },
               "initial first-page layout never overwrites the restored passage")
        let spreadPage = pagination.location.page
        configure(font: 29, spreads: false)
        eventually("same reading glyph survives a different font and a single-page layout") {
            pagination.location.visiblePages == 1 && pagination.location.page != spreadPage && visiblePassage(font: 29)
        }
        expect(reported.allSatisfy { $0.offset == seed.offset }, "reflow does not move the persisted anchor")
        pagination.move(1)
        eventually("turning the page reports later text") { (reported.last?.offset ?? 0) > seed.offset }
        coordinator.select(source)
        eventually("deliberate chapter navigation supersedes the restored passage") {
            pagination.location.page == 1 && reported.last?.offset == 0
        }
        diagnostics = nil
    }

    static func main() throws {
        setbuf(stdout, nil)
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.finishLaunching()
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
        <html><head><style>html,body{max-width:100px;background:red;margin:80px;padding:60px}p{color:red}</style></head><body>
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
        // Exercise both accessibility paths regardless of the CI host's own
        // Reduce Motion preference. A separate reader below forces it on.
        view.configuration.userContentController.addUserScript(WKUserScript(source: """
            (()=>{
              const nativeMatchMedia=window.matchMedia.bind(window);
              window.matchMedia=value=>{
                const query=nativeMatchMedia(value);
                if(value.includes('prefers-reduced-motion')) Object.defineProperty(query,'matches',{get:()=>false});
                return query;
              };
            })();
            """, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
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
        func configure(_ target: URL = first, font: Double = 19, dark: Bool = false, revision: Int = 1, spreads: Bool = false) {
            coordinator.configure(root: alias, chapters: chapterURLs, allowedDocuments: chapterURLs,
                revision: revision, style: EPUBReaderStyle(fontSize: font, dark: dark), target: target,
                pagination: pagination, spreads: spreads, onNavigate: { navigated.append($0) })
        }
        configure()
        eventually("current chapter creates multiple rendered pages") {
            !pagination.location.isLoading && pagination.location.count > 3
        }
        expect(pagination.location.page == 1 && pagination.location.chapterIndex == 0, "first page and chapter selected")
        assertRenderedText(in: view)
        assertTextBounds(in: view, context: "single page with book body margins")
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
        assertTextBounds(in: view, context: "narrow single page")
        let resizedCount = pagination.location.count
        configure(font: 29, dark: true)
        eventually("larger font repaginates the text") { pagination.location.count > resizedCount }
        expect((evaluate("return getComputedStyle(document.documentElement).colorScheme === 'dark'", in: view) as? Bool) == true, "appearance updates without losing chapter")
        assertTextBounds(in: view, context: "large font in a short window")

        window.setContentSize(NSSize(width: 1040, height: 700))
        configure(spreads: true)
        eventually("wide window renders two facing pages") {
            (evaluate("return window.__folioPagedMetrics().visiblePages", in: view) as? Int) == 2
        }
        _ = evaluate("window.__folioPagedGo(0)", in: view)
        eventually("spread counter includes both pages") { pagination.location.page == 1 && pagination.location.endPage == 2 }
        assertTextBounds(in: view, context: "two-page spread")
        saveSnapshot(of: view, named: "reader-paged-spread-light")
        pagination.move(1)
        eventually("forward advances a complete spread") { pagination.location.page == 3 && pagination.location.endPage == 4 }
        pagination.move(-1)
        eventually("back returns a complete spread") { pagination.location.page == 1 && pagination.location.endPage == 2 }

        // Capture the actual reading character, then verify that changing the
        // number of pages keeps it in view rather than resetting the chapter.
        let savedAnchor = evaluate("""
            window.__folioPagedTarget('paragraph-50',false);
            const m=window.__folioPagedMetrics();
            const range=document.caretRangeFromPoint(m.canvasLeft+m.gutter+8,m.top+12);
            window.__folioTestAnchor=range?.cloneRange();
            return !!range && document.getElementById('folio-paged-content').contains(range.startContainer);
            """, in: view) as? Bool
        expect(savedAnchor == true, "reading character can be captured before changing page layout")
        configure(spreads: false)
        eventually("single-page switch preserves the reading character") {
            (evaluate("""
                const m=window.__folioPagedMetrics(), r=window.__folioTestAnchor?.getBoundingClientRect();
                return m.visiblePages===1 && !!r && r.right>=m.canvasLeft+m.gutter-2 &&
                  r.left<=m.canvasLeft+m.canvasWidth-m.gutter+2 && r.top>=m.top-2 && r.bottom<=m.bottom+2;
                """, in: view) as? Bool) == true
        }
        configure(spreads: true)
        eventually("two-page preference restored") {
            (evaluate("return window.__folioPagedMetrics().visiblePages", in: view) as? Int) == 2
        }
        expect((evaluate("""
            window.__folioPagedGo(2);
            const m=window.__folioPagedMetrics(), content=document.getElementById('folio-paged-content');
            const lineHeight=parseFloat(getComputedStyle(content).lineHeight);
            const range=document.caretRangeFromPoint(m.canvasLeft+m.gutter+8,m.top+lineHeight*.55);
            if(!range || !content.contains(range.startContainer)) return false;
            if(range.startContainer.nodeType===Node.TEXT_NODE && range.startOffset<range.startContainer.length)
              range.setEnd(range.startContainer,range.startOffset+1);
            window.__folioRepeatedFontAnchor=range.cloneRange();
            return true;
            """, in: view) as? Bool) == true, "reading character captured before repeated font changes")
        for font in 20...30 {
            configure(font: Double(font), spreads: true)
            eventually("font \(font) preserves the original reading character through repeated reflow") {
                (evaluate("""
                    const m=window.__folioPagedMetrics(), content=document.getElementById('folio-paged-content');
                    const r=window.__folioRepeatedFontAnchor?.getBoundingClientRect();
                    const inPage=!!r && Array.from({length:m.visiblePages},(_,i)=>m.canvasLeft+i*m.stride+m.gutter)
                      .some(left=>r.left>=left-2 && r.right<=left+m.contentWidth+2);
                    return parseFloat(getComputedStyle(content).fontSize)===\(font) && inPage && r.top>=m.top-2 && r.bottom<=m.bottom+2;
                    """, in: view) as? Bool) == true
            }
        }
        configure(spreads: true)
        window.setContentSize(NSSize(width: 620, height: 440))
        eventually("two-page preference falls back to one readable page in a narrow window") {
            (evaluate("return window.__folioPagedMetrics().visiblePages", in: view) as? Int) == 1
        }
        assertTextBounds(in: view, context: "spread preference in a narrow window")
        window.setContentSize(NSSize(width: 1040, height: 700))
        eventually("widening restores the requested spread") {
            (evaluate("return window.__folioPagedMetrics().visiblePages", in: view) as? Int) == 2
        }
        _ = evaluate("window.__folioPagedGo(100000)", in: view)
        eventually("last spread includes the last chapter page") { pagination.location.endPage == pagination.location.count }
        expect(pagination.location.count - pagination.location.page < 2, "last spread does not duplicate preceding pages")
        pagination.move(1)
        eventually("next spread at chapter boundary opens the next chapter") {
            !pagination.location.isLoading && pagination.location.chapterIndex == 1 && pagination.location.page == 1 && pagination.location.endPage == 2
        }
        pagination.move(-1)
        eventually("previous spread at chapter boundary opens the prior chapter's final spread") {
            !pagination.location.isLoading && pagination.location.chapterIndex == 0 && pagination.location.endPage == pagination.location.count
        }

        coordinator.select(first)
        eventually("spread returns to chapter start") { pagination.location.page == 1 }
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate()
        pump(0.2)
        print("Paged animation window: visible=\(window.isVisible), occlusion=\(window.occlusionState.rawValue), active=\(NSApplication.shared.isActive)")
        _ = evaluate("""
            if(document.fonts) await document.fonts.ready;
            await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
            await new Promise(resolve=>setTimeout(resolve,200));
            window.__folioPagedGo(0);
            """, in: view)
        // Inspect the real animated paper overlay while it is folded, and save
        // a frame for visual review without adding a production test API.
        let curlReport = evaluate("""
            const errors=[];
            const onError=event=>errors.push(String(event.error || event.message));
            window.addEventListener('error',onError);
            const content=document.getElementById('folio-paged-content');
            const hook=window.__folioPagedCurl;
            let hookResult=null, hookError=null;
            window.__folioPagedCurl=options=>{
              try {hookResult=hook(options);return hookResult;}
              catch(error) {hookError=String(error);throw error;}
            };
            window.__folioPagedTurn(1);
            const immediateCount=document.querySelectorAll('[data-folio-curl]').length;
            await new Promise(resolve=>setTimeout(resolve,130));
            const overlay=document.querySelector('[data-folio-curl]');
            const fold=document.querySelector('[data-folio-curl-fold]');
            const valid=!!overlay && !!fold && overlay.getAttribute('aria-hidden')==='true' &&
              overlay.hasAttribute('inert') && overlay.dataset.folioCurlCorner==='right' &&
              getComputedStyle(overlay).pointerEvents==='none' &&
              document.querySelectorAll('#paragraph-50').length===1;
            window.__folioPagedCurl=hook;
            window.removeEventListener('error',onError);
            return JSON.stringify({valid,hookType:typeof hook,hookResult,hookError,errors,
              motion:window.matchMedia('(prefers-reduced-motion: reduce)').matches,
              visibility:document.visibilityState,metrics:window.__folioPagedMetrics(),
              contentElements:content.querySelectorAll('*').length,contentIDs:content.querySelectorAll('[id]').length,
              immediateCount,overlayCount:document.querySelectorAll('[data-folio-curl]').length,
              overlayAria:overlay?.getAttribute('aria-hidden'),inert:overlay?.hasAttribute('inert'),
              corner:overlay?.dataset.folioCurlCorner,progress:overlay?.dataset.folioCurlProgress,
              pointerEvents:overlay ? getComputedStyle(overlay).pointerEvents : null,
              duplicateAnchorCount:document.querySelectorAll('#paragraph-50').length,
              foldPoints:fold?.getAttribute('points')});
            """, in: view) as? String
        print("Paged corner-fold rendering: \(curlReport ?? "missing report")")
        let curlData = curlReport?.data(using: .utf8)
        let curl = curlData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        expect((evaluate("return window.matchMedia('(prefers-reduced-motion: reduce)').matches", in: view) as? Bool) == false,
            "normal-motion test is independent of the host accessibility preference")
        expect(curl?["valid"] as? Bool == true, "page turn creates an inert triangular paper-fold overlay")
        saveSnapshot(of: view, named: "reader-paged-corner-fold")
        eventually("fold overlay is removed after the turn") {
            (evaluate("return document.querySelectorAll('[data-folio-curl]').length", in: view) as? Int) == 0
        }
        assertTextBounds(in: view, context: "spread after an animated page turn");
        _ = evaluate("window.__folioPagedGo(0);window.__folioPagedTurn(1);window.__folioPagedTurn(1);window.__folioPagedTurn(-1)", in: view)
        eventually("rapid opposing turns retain the final requested spread") { pagination.location.page == 3 && pagination.location.endPage == 4 }
        expect((evaluate("return document.querySelectorAll('[data-folio-curl]').length <= 1", in: view) as? Bool) == true,
            "rapid turns never stack paper overlays")
        window.setContentSize(NSSize(width: 620, height: 440))
        configure(font: 29, dark: true)
        eventually("reflow removes an unfinished fold") {
            (evaluate("return document.querySelectorAll('[data-folio-curl]').length === 0 && window.__folioPagedMetrics().visiblePages === 1", in: view) as? Bool) == true
        }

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
        window.setContentSize(NSSize(width: 1040, height: 700))
        _ = evaluate("window.__folioPagedSetStyle(29,true,true);window.__folioPagedGo(0)", in: restoredView)
        eventually("RTL spread presents its first two reading-order pages") {
            pagination.location.isRightToLeft && pagination.location.page == 1 && pagination.location.endPage == 2 &&
                (evaluate("return window.__folioPagedMetrics().visiblePages", in: restoredView) as? Int) == 2
        }
        assertTextBounds(in: restoredView, context: "large-font RTL spread")
        saveSnapshot(of: restoredView, named: "reader-paged-spread-rtl-dark")
        _ = evaluate("window.dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowLeft',bubbles:true}))", in: restoredView)
        eventually("left arrow advances an RTL spread") { pagination.location.page == 3 && pagination.location.endPage == 4 }

        // Book styles frequently prescribe screen-wide headings, tables or
        // preformatted lines. Verify every resulting page, not just paragraphs.
        _ = evaluate("""
            document.documentElement.dir='ltr';
            const content=document.getElementById('folio-paged-content');
            content.innerHTML=`
              <h2 style="white-space:nowrap;width:1600px">${'UnbrokenHeading'.repeat(12)}</h2>
              <div style="width:1800px;min-width:1500px;margin:40px 160px;padding:0 90px;position:relative;left:120px">
                ${'An oversized book container must reflow inside the page margins. '.repeat(7)}
              </div>
              <table style="width:1700px;min-width:1600px"><tbody><tr>
                <th style="width:900px;white-space:nowrap">${'WideHeading'.repeat(10)}</th>
                <th style="width:900px;white-space:nowrap">${'SecondHeading'.repeat(10)}</th>
              </tr><tr>
                <td style="white-space:nowrap">${'UnbrokenTableValue'.repeat(13)}</td>
                <td style="white-space:nowrap">${'OtherTableValue'.repeat(13)}</td>
              </tr></tbody></table>
              <pre style="width:1800px;white-space:pre">${'unbroken_preformatted_text_'.repeat(24)}</pre>
              <p>End of the oversized-content fixture.</p>`;
            window.__folioPagedSetStyle(19,false,true);window.__folioPagedGo(0);
            """, in: restoredView)
        for (width, height, font, spreads) in [(1040.0, 700.0, 19, true), (620.0, 440.0, 29, false)] {
            window.setContentSize(NSSize(width: width, height: height))
            _ = evaluate("window.__folioPagedSetStyle(\(font),false,\(spreads));window.__folioPagedGo(0)", in: restoredView)
            eventually("oversized-content fixture finishes resizing") {
                (evaluate("return window.__folioPagedMetrics().width === \(Int(width)) && window.__folioPagedMetrics().visiblePages === \(spreads ? 2 : 1)", in: restoredView) as? Bool) == true
            }
            let pages = evaluate("return window.__folioPagedMetrics().count", in: restoredView) as? Int ?? 0
            expect(pages > 1 && pages < 40, "oversized content produces a bounded number of pages")
            for page in stride(from: 0, to: pages, by: spreads ? 2 : 1) {
                _ = evaluate("window.__folioPagedGo(\(page))", in: restoredView)
                assertTextBounds(in: restoredView, context: "oversized elements, \(spreads ? "spread" : "large-font single"), page \(page + 1)", minimumLines: 1)
            }
        }
        window.setContentSize(NSSize(width: 1040, height: 700))

        // A three-page chapter makes the final unpaired page deterministic.
        // This changes only the test DOM; source preservation is checked below.
        _ = evaluate("""
            document.documentElement.dir='ltr';
            const content=document.getElementById('folio-paged-content');
            content.innerHTML='<p>First page.</p><p style="break-before:column">Second page.</p><p style="break-before:column">Third page.</p>';
            window.__folioPagedSetStyle(19,false,true);window.__folioPagedGo(100000);
            """, in: restoredView)
        eventually("odd chapter ends with one page in a two-page spread") {
            pagination.location.count == 3 && pagination.location.page == 3 && pagination.location.endPage == 3 &&
                pagination.location.visiblePages == 2
        }
        expect((evaluate("""
            const content=document.getElementById('folio-paged-content');
            const visible=Array.from(content.querySelectorAll('p')).filter(p=>{
              const r=p.getBoundingClientRect();return r.right>0 && r.left<innerWidth;
            }).map(p=>p.textContent).join(' ');
            return visible.includes('Third page.') && !visible.includes('Second page.');
            """, in: restoredView) as? Bool) == true, "unpaired final page leaves the other page blank without repeating text")
        EPUBPagedReader.dismantleNSView(restoredView, coordinator: restoredCoordinator)

        let reducedCoordinator = EPUBPagedReader.Coordinator()
        let reducedPagination = ReaderPaginationController()
        let reducedView = EPUBPagedReader.makeWebView(coordinator: reducedCoordinator)
        reducedView.configuration.userContentController.addUserScript(WKUserScript(source: """
            const originalMatchMedia=window.matchMedia.bind(window);
            window.matchMedia=value=>{
              const query=originalMatchMedia(value);
              if(value.includes('prefers-reduced-motion')) Object.defineProperty(query,'matches',{get:()=>true});
              return query;
            };
            """, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        reducedView.frame = restoredView.frame
        window.contentView = reducedView
        reducedCoordinator.configure(root: alias, chapters: chapterURLs, allowedDocuments: chapterURLs, revision: 1,
            style: EPUBReaderStyle(fontSize: 19, dark: false), target: first, pagination: reducedPagination,
            spreads: true, onNavigate: { _ in })
        eventually("reduced-motion reader is ready") { !reducedPagination.location.isLoading && reducedPagination.location.count > 3 }
        let reduced = evaluate("""
            window.__folioPagedTurn(1);
            const content=document.getElementById('folio-paged-content');
            return window.matchMedia('(prefers-reduced-motion: reduce)').matches &&
              document.querySelectorAll('[data-folio-curl]').length===0 &&
              getComputedStyle(content).transitionDuration.split(',').every(value=>parseFloat(value)===0);
            """, in: reducedView) as? Bool
        expect(reduced == true, "reduced motion changes pages without a fold or sliding text")
        eventually("reduced motion still advances by two pages") { reducedPagination.location.page == 3 && reducedPagination.location.endPage == 4 }
        EPUBPagedReader.dismantleNSView(reducedView, coordinator: reducedCoordinator)
        try checkTextRestoration(in: window, book: book)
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
        print("PASS: \(assertions) paged reader WebKit checks (text margins, single/two-page and RTL spreads, narrow reflow, odd final pages, corner folds/reduced motion, keyboard/swipe, chapter anchors, source and script safety)")
    }
}
#endif
