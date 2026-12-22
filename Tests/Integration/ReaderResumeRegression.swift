import AppKit
import SwiftUI
import WebKit

/// Launches the production workspace. The parent runner starts this executable
/// with the same EPUB and app-data directory but a fresh process for every phase.
@main
@MainActor
private enum ReaderResumeRegression {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    static func main() {
        setbuf(stdout, nil)
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        Task { @MainActor in
            do {
                try await run()
                exit(0)
            } catch {
                print("FAIL reader resume: \(error)")
                exit(1)
            }
        }
        app.run()
    }

    static func run() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let phase = env["FOLIO_TEST_PHASE"], let path = env["FOLIO_TEST_BOOK"],
              let oracle = env["FOLIO_TEST_EXPECTED"],
              Bundle.main.bundleIdentifier?.hasPrefix("com.zel0th.Folio.ReaderResumeTests.") == true
        else { throw Failure("Run via Scripts/test-reader-resume.py") }
        print("START reader resume \(phase)")
        let prefs = AppPreferences.shared
        prefs.language = "ru"
        prefs.readerLayout = phase == "continuous" ? "continuous" : "paged"
        prefs.readerPageSpread = false

        let store = LibraryStore(loadLibrary: false)
        store.openDocument(BookOpenRequest(url: URL(fileURLWithPath: path), mode: "reader"))
        guard let editor = store.editor else { throw Failure(store.errorMessage ?? "Cannot open EPUB") }
        editor.readerShowsChapters = false
        editor.readerFontSize = phase == "write" ? 19 : phase == "continuous" ? 17 : 28

        let expectedURL = URL(fileURLWithPath: oracle)
        let startupPosition = editor.readingPosition
        if phase == "write" {
            guard startupPosition == nil else { throw Failure("Unexpected position in a fresh profile") }
        } else {
            let saved = try JSONDecoder().decode(ReaderPosition.self, from: Data(contentsOf: expectedURL))
            guard startupPosition == saved, editor.readerPath == saved.chapter else {
                throw Failure("On launch expected \(saved), received \(String(describing: startupPosition))")
            }
        }
        let workspace = EditorWorkspace(editor: editor)
            .environmentObject(store).environmentObject(prefs)
            .frame(minWidth: 1000, minHeight: 660)
        let window = NSWindow(contentRect: NSRect(x: 20, y: 20, width: 1100, height: 760),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: workspace)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        defer { window.close() }

        let reader = Reader(window: window, editor: editor)
        var position: ReaderPosition
        if let startupPosition {
            position = startupPosition
        } else {
            position = try await reader.afterMovement(beyond: -1)
        }
        var web = try await reader.verify(position)
        switch phase {
        case "write":
            let targetOffset = try await turn(web, times: 5)
            position = try await reader.afterMovement(beyond: max(500, targetOffset - 1))
            web = try await reader.verify(position, page: 6)
            // Select a real DOM passage in the isolated reader world, then
            // use the same typed bridge payload as the SwiftUI toolbar.
            guard let raw = try await web.probe("""
                const root = document.getElementById('folio-paged-content');
                const paragraph = root.querySelector('[data-line="115"]');
                const text = Array.from(paragraph?.childNodes || []).find(node => node.nodeType === Node.TEXT_NODE && node.length >= 20);
                if (!text || text.nodeType !== Node.TEXT_NODE || text.length < 20) return null;
                const range = document.createRange();
                range.setStart(text,0); range.setEnd(text,18);
                const selection = document.getSelection();
                selection.removeAllRanges(); selection.addRange(range);
                return window.__folioTextAnchor(root).choose();
                """),
                let preview = editor.previewRootURL,
                let selection = ReaderSelection(source: preview.appendingPathComponent(position.chapter), message: raw),
                editor.addAnnotation(kind: .highlight, selection: selection),
                editor.addAnnotation(kind: .note, selection: selection, note: "Persistent note"),
                editor.addAnnotation(kind: .bookmark)
            else { throw Failure("Could not record a real reader selection and local notes") }
            try await verifyAnnotationRendering(web, frame: nil)
            editor.readerFontSize = 26
            _ = try await reader.verify(position)
            prefs.readerLayout = "continuous"
            web = try await reader.verify(position)
            guard let frame = (web.navigationDelegate as? EPUBContinuousReader.Coordinator)?.frameForRegression(index: 0),
                  let target = try await web.probe("""
                      return document.querySelector('[data-line="115"]').getBoundingClientRect().top + scrollY;
                      """, frame: frame) as? Double
            else { throw Failure("Cannot find the continuous chapter") }
            try await verifyAnnotationRendering(web, frame: frame)
            _ = try await web.probe("""
                window.dispatchEvent(new WheelEvent('wheel',{deltaY:90}));
                window.scrollTo(0, target - 5);
                """, arguments: ["target": target])
            position = try await reader.afterMovement(beyond: position.anchor.offset)
            _ = try await reader.verify(position, paragraph: 115)
        case "continuous":
            guard editor.positionFile.annotations.count == 3,
                  editor.positionFile.annotations.contains(where: { $0.note == "Persistent note" }),
                  let frame = (web.navigationDelegate as? EPUBContinuousReader.Coordinator)?.frameForRegression(index: 0)
            else { throw Failure("Annotations were not restored after relaunch") }
            try await verifyAnnotationRendering(web, frame: frame)
            editor.readerFontSize = 22
            _ = try await reader.verify(position)
            prefs.readerPageSpread = true
            prefs.readerLayout = "paged"
            web = try await reader.verify(position)
            _ = try await turn(web, times: 1)
            position = try await reader.afterMovement(beyond: position.anchor.offset)
            _ = try await reader.verify(position)
        case "paged":
            guard editor.positionFile.annotations.count == 3 else { throw Failure("Annotations were not restored in paged reader") }
            try await verifyAnnotationRendering(web, frame: nil)
            prefs.readerLayout = "continuous"
            _ = try await reader.verify(position)
        default: throw Failure("Unknown phase \(phase)")
        }
        guard LibraryStore.prepareToQuit() else { throw Failure("Reader cannot quit") }
        try JSONEncoder().encode(position).write(to: expectedURL)
        print("PASS reader resume \(phase), offset \(position.anchor.offset)")
    }

    static func verifyAnnotationRendering(_ web: WKWebView, frame: WKFrameInfo?) async throws {
        for _ in 0..<100 {
            if let value = try? await web.probe("return window.CSS.highlights?.get('folio-reading-highlight')?.size || 0", frame: frame),
               let count = value as? Int, count >= 1 { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw Failure("Persisted reading marks did not render in the active WebKit document")
    }

    static func turn(_ web: WKWebView, times: Int) async throws -> Int {
        guard let target = try await web.probe("""
            for (let i=0; i<times; ++i)
                window.dispatchEvent(new KeyboardEvent('keydown', {key:'ArrowRight',bubbles:true}));
            return window.__folioPagedMetrics().anchor.offset;
            """, arguments: ["times": times]) as? Int else { throw Failure("Page turn failed") }
        return target
    }

    @MainActor
    struct Reader {
        let window: NSWindow
        let editor: BookEditor

        func findWebView(_ view: NSView?) -> WKWebView? {
            if let web = view as? WKWebView { return web }
            for child in view?.subviews ?? [] {
                if let web = findWebView(child) { return web }
            }
            return nil
        }

        func afterMovement(beyond offset: Int) async throws -> ReaderPosition {
            for _ in 0..<300 {
                if let position = editor.readingPosition, position.anchor.offset > offset { return position }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            throw Failure("No reader callback past \(offset), received \(String(describing: editor.readingPosition))")
        }

        /// Check the actual glyph in the WKWebView, independently of the
        /// reader's anchor resolver. SwiftUI can still be replacing the view.
        func verify(_ position: ReaderPosition, page: Int = 0, paragraph: Int = -1) async throws -> WKWebView {
            let prefs = AppPreferences.shared
            let paged = prefs.readerLayout == "paged"
            let label = "\(prefs.readerLayout) \(editor.readerFontSize)pt @ \(position.anchor.offset)"
            var last = "waiting for WebKit"
            for _ in 0..<300 {
                try await Task.sleep(nanoseconds: 50_000_000)
                guard let web = findWebView(window.contentView), !web.isLoading else { continue }
                var frame: WKFrameInfo?
                var args: [String: Any] = ["expected": position.anchor.arguments, "paged": paged,
                    "columns": prefs.readerPageSpread ? 2 : 1, "font": editor.readerFontSize,
                    "page": page, "paragraph": paragraph, "frameTop": 0, "height": 0]
                do {
                    if !paged {
                        guard let coordinator = web.navigationDelegate as? EPUBContinuousReader.Coordinator,
                              let chapter = coordinator.frameForRegression(index: 0),
                              let shell = try await web.probe("return window.__folioReadMetrics?.()") as? [String: Any],
                              let top = shell["top"] as? Double, let height = shell["height"] as? Double
                        else { continue }
                        frame = chapter
                        args["frameTop"] = top
                        args["height"] = height
                    }
                    let result = try await web.probe(Self.checkGlyph, arguments: args, frame: frame)
                    last = result as? String ?? "no result"
                } catch {
                    last = String(describing: error)
                    continue
                }
                if last == "visible", editor.readingPosition == position {
                    print("PASS visible text \(label)")
                    return web
                }
            }
            throw Failure("\(label): \(last), model \(String(describing: editor.readingPosition))")
        }

        static let checkGlyph = """
        const m = paged ? window.__folioPagedMetrics?.() : window.__folioReadLocation?.();
        if (!m?.anchor || m.anchor.offset !== expected.offset) return 'anchor ' + m?.anchor?.offset;
        if (paged && (m.visiblePages !== columns || (page && m.page !== page))) return JSON.stringify(m);
        const root = paged ? document.getElementById('folio-paged-content') : document.body;
        if (parseFloat(getComputedStyle(root).fontSize) !== font) return 'font ' + getComputedStyle(root).fontSize;
        const nodes = document.createTreeWalker(root,NodeFilter.SHOW_TEXT);
        let text = '', part, node, index;
        while (part = nodes.nextNode()) {
            if (!part.parentElement.closest('[data-line]') || part.parentElement.closest('[hidden],[style*="display:none"]')) continue;
            if (!node && text.length + part.length > expected.offset) {
                node = part;
                index = expected.offset - text.length;
            }
            text += part.data;
        }
        if (!node || !text.slice(0, expected.offset).endsWith(expected.prefix) ||
            !text.slice(expected.offset).startsWith(expected.suffix)) return 'UTF-16 text/context mismatch';
        const line = Number(node.parentElement.closest('[data-line]').dataset.line);
        if (paragraph >= 0 && line !== paragraph) return 'paragraph ' + line;
        const glyph = document.createRange();
        glyph.setStart(node,index);
        glyph.setEnd(node,index + (node.data.codePointAt(index) > 0xffff ? 2 : 1));
        const rect = glyph.getBoundingClientRect();
        let visible = rect.width > 0 && rect.height > 0;
        if (paged) {
            const column = Math.floor((rect.left - m.canvasLeft) / m.stride);
            const left = m.canvasLeft + column*m.stride + m.gutter;
            visible &&= column >= 0 && column < columns && rect.left >= left-2 && rect.right <= left+m.contentWidth+2
                && rect.top >= m.top-2 && rect.bottom <= m.bottom+2;
        } else {
            visible &&= rect.top+frameTop >= -2 && rect.bottom+frameTop <= height+2;
        }
        return visible ? 'visible' : JSON.stringify({rect,line,frameTop,height,m});
        """
    }
}

private extension WKWebView {
    func probe(_ script: String, arguments: [String: Any] = [:], frame: WKFrameInfo? = nil) async throws -> Any? {
        try await withCheckedThrowingContinuation { continuation in
            callAsyncJavaScript(script, arguments: arguments, in: frame, in: .defaultClient) {
                continuation.resume(with: $0)
            }
        }
    }
}
