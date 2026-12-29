import AppKit
import Darwin
import SwiftUI
import FolioCore

/// Exercises the actual application views in SwiftUI-created windows. This
/// intentionally runs a display cycle between mutations: model-only tests do
/// not exercise NSHostingView's min/max-size negotiation with AppKit.
@main
private struct LayoutRegressionApp: App {
    @NSApplicationDelegateAdaptor(LayoutRegressionDelegate.self) private var delegate
    @StateObject private var driver: LayoutRegressionDriver

    init() {
        setbuf(stdout, nil)
        print("START layout regression: initializing SwiftUI App, bundle=\(Bundle.main.bundleIdentifier ?? "none")")
        // Install before fixture setup or creation of the first scene. A test
        // with no first window must fail as reliably as a later layout hang.
        // The complete 18-cycle macOS 27 regression previously took 88.5s;
        // leave bounded headroom for slower hosted Window Server runs.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 150) {
            fputs("FAIL layout regression: 150-second startup/layout watchdog expired\n", stderr)
            exit(2)
        }
        do {
            let driver = try LayoutRegressionDriver()
            _driver = StateObject(wrappedValue: driver)
            print("START layout regression: fixture driver initialized")
        } catch {
            fputs("FAIL layout setup: \(error)\n", stderr)
            exit(1)
        }
    }

    var body: some Scene {
        primaryWindow.defaultLaunchBehavior(.presented)
        secondaryWindows.defaultLaunchBehavior(.suppressed)
    }

    private var primaryWindow: some Scene {
        // The first test window has no data prerequisite. Secondary windows
        // still use the real SwiftUI openWindow(value:) presentation path.
        WindowGroup("Folio layout regression", id: "layout-root") {
            LayoutRegressionRoot(driver: driver, index: 0)
        }
        .defaultSize(width: 1260, height: 820)
    }

    private var secondaryWindows: some Scene {
        WindowGroup("Folio layout regression", id: "layout", for: Int.self) { index in
            LayoutRegressionRoot(driver: driver, index: index.wrappedValue ?? 0)
        }
        .defaultSize(width: 1260, height: 820)
    }
}

@MainActor
private final class LayoutRegressionDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        print("START layout regression: applicationWillFinishLaunching, activationPolicy=\(NSApp.activationPolicy().rawValue)")
        // This disposable test app is launched directly by the runner rather
        // than by Launch Services. Give its real SwiftUI windows normal status.
        NSApp.setActivationPolicy(.regular)
        NSWindow.allowsAutomaticWindowTabbing = true
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        print("START layout regression: applicationDidFinishLaunching, windows=\(NSApp.windows.count)")
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

private struct LayoutRegressionRoot: View {
    @ObservedObject var driver: LayoutRegressionDriver
    let index: Int
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        LayoutRegressionScene(store: driver.stores[index])
            .environmentObject(AppPreferences.shared)
            .environment(\.locale, Locale(identifier: "ru"))
            .preferredColorScheme(driver.dark ? .dark : .light)
            .tint(.orange)
            .frame(minWidth: 1000, minHeight: 660)
            .background(LayoutWindowCapture(driver: driver, index: index))
            .onAppear {
                if index == 0 { driver.start { value in openWindow(id: "layout", value: value) } }
            }
    }
}

private struct LayoutRegressionScene: View {
    @ObservedObject var store: LibraryStore
    var body: some View {
        Group {
            if let editor = store.editor {
                EditorWorkspace(editor: editor).navigationTitle(editor.metadata.title)
            } else {
                LibraryView()
            }
        }
        .environmentObject(store)
    }
}

private struct LayoutWindowCapture: NSViewRepresentable {
    let driver: LayoutRegressionDriver
    let index: Int
    func makeNSView(context: Context) -> CaptureView { CaptureView(driver: driver, index: index) }
    func updateNSView(_ nsView: CaptureView, context: Context) {}

    final class CaptureView: NSView {
        weak var driver: LayoutRegressionDriver?
        let index: Int
        init(driver: LayoutRegressionDriver, index: Int) {
            self.driver = driver
            self.index = index
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DispatchQueue.main.async { [weak driver] in driver?.attach(window: window, index: self.index) }
        }
    }
}

@MainActor
private final class LayoutRegressionDriver: ObservableObject {
    @Published var dark = false
    let stores: [LibraryStore]
    private let root: URL
    private let booksDirectory: URL
    private let originalBooks: [String: Data]
    private var windows: [Int: NSWindow] = [:]
    private var started = false
    private var steps = 0
    private var closedWindows = Set<ObjectIdentifier>()
    private var previewRoots = Set<URL>()
    private var closeObserver: NSObjectProtocol?

    init() throws {
        setbuf(stdout, nil)
        let manager = FileManager.default
        guard let fixturePath = ProcessInfo.processInfo.environment["FOLIO_LAYOUT_FIXTURES"],
              !fixturePath.isEmpty else {
            throw FolioError.message("Set FOLIO_LAYOUT_FIXTURES to the generated EPUB fixture directory.")
        }
        root = manager.temporaryDirectory.appendingPathComponent("Folio-Layout-\(UUID().uuidString)", isDirectory: true)
        booksDirectory = root.appendingPathComponent("Books", isDirectory: true)
        setenv("FOLIO_TEXT_CACHE_DIRECTORY", root.appendingPathComponent("TextSearchCache", isDirectory: true).path, 1)
        try manager.createDirectory(at: booksDirectory, withIntermediateDirectories: true)
        let fixtureDirectory = URL(fileURLWithPath: fixturePath, isDirectory: true)
        let fixtures = try manager.contentsOfDirectory(at: fixtureDirectory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "epub" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard fixtures.count >= 2 else { throw FolioError.message("Layout regression needs at least two EPUB fixtures.") }
        for fixture in fixtures { try manager.copyItem(at: fixture, to: booksDirectory.appendingPathComponent(fixture.lastPathComponent)) }
        originalBooks = try Self.snapshot(booksDirectory)
        setenv("FOLIO_LIBRARY", booksDirectory.path, 1)
        setenv("FOLIO_DATA_DIRECTORY", root.appendingPathComponent("Data", isDirectory: true).path, 1)
        // Scripts/test.sh isolates preferences before this process starts.
        // Changing CFFIXED_USER_HOME here would be too late if AppKit has
        // already initialized its defaults domain while creating the App.
        // Initial overrides are volatile. Later spread changes exercise the
        // real preference binding only inside this disposable app's domain.
        UserDefaults.standard.setVolatileDomain([
            "folio.language": "ru", "folio.appearance": "auto",
            "folio.readerLayout": "paged", "folio.readerPageSpread": false, "folio.syntaxTheme": "auto",
            "excludedBookPaths": [String](), "ApplePersistenceIgnoreState": true,
            "NSQuitAlwaysKeepsWindows": false, "NSShouldRestoreWindows": false,
        ], forName: UserDefaults.argumentDomain)
        stores = (0..<3).map { _ in LibraryStore(loadLibrary: false) }
    }

    func attach(window: NSWindow, index: Int) {
        guard windows[index] !== window else { return }
        print("START layout regression: attached window \(index)")
        windows[index] = window
        window.isReleasedWhenClosed = false
        FolioWindowLifecycle.install(on: window) { true }
    }

    func start(openWindow: @escaping (Int) -> Void) {
        guard !started else { return }
        started = true
        print("START layout regression: first scene appeared; starting scenarios")
        Task { @MainActor in
            do { try await run(openWindow: openWindow) }
            catch { finish(success: false, message: "\(error)") }
        }
    }

    private func settle(_ milliseconds: UInt64 = 110) async throws {
        try await Task.sleep(nanoseconds: milliseconds * 1_000_000)
        for window in windows.values where window.isVisible {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
        steps += 1
    }

    private func require(_ condition: @autoclosure () -> Bool, _ description: String) throws {
        guard condition() else { throw FolioError.message(description) }
    }

    private func run(openWindow: @escaping (Int) -> Void) async throws {
        let catalog = await LibraryCatalogCache.shared.scan(booksDirectory)
        try require(catalog.failures.isEmpty && catalog.books.count == originalBooks.count, "Fixture catalog did not load")
        let expanded = catalog.books.enumerated().map { index, book -> BookItem in
            var metadata = book.metadata
            if index == 0 {
                metadata.title = String(repeating: "Длинное название книги — ", count: 16)
                metadata.authors = ["Автор с очень длинным именем и фамилией", "Второй автор"]
                metadata.series = String(repeating: "Название цикла ", count: 10)
                metadata.description = String(repeating: "Длинное описание для проверки изменения размеров инспектора. ", count: 120)
                metadata.subjects = [String(repeating: "Жанр ", count: 24)]
            }
            return BookItem(id: book.id, metadata: metadata, coverData: book.coverData, fileSize: book.fileSize)
        }
        for store in stores { store.books = expanded; store.selection = expanded.first?.id }
        if let library = windows[0] {
            library.setContentSize(NSSize(width: 1000, height: 680))
            dark = false
            try await settle(250)
            try await captureContent(of: library, name: "library-standalone")
        }
        openWindow(1)
        openWindow(2)
        for _ in 0..<80 {
            if windows.count == 3 { break }
            try await settle(50)
        }
        try require(windows.count == 3, "SwiftUI did not create all three test windows")
        guard let library = windows[0], let middle = windows[1], let last = windows[2] else {
            throw FolioError.message("Captured native windows missing")
        }
        // Explicit grouping is fixture setup only; production never inserts tabs
        // while a window closes or a SwiftUI view leaves the window hierarchy.
        for window in [middle, last] where !(library.tabbedWindows ?? []).contains(where: { $0 === window }) {
            library.addTabbedWindow(window, ordered: .above)
        }
        try await settle()
        try require(library.tabbedWindows?.count == 3, "Native test tab group does not contain three windows")
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] note in
            guard let window = note.object as? NSWindow else { return }
            MainActor.assumeIsolated {
                _ = self?.closedWindows.insert(ObjectIdentifier(window))
            }
        }

        // Capture one stable library window in each appearance before the
        // resize/navigation stress sequence starts. Keep both images comparable.
        library.makeKeyAndOrderFront(nil)
        library.setContentSize(NSSize(width: 1000, height: 680))
        for darkAppearance in [false, true] {
            dark = darkAppearance
            try await settle(250)
            try await captureContent(of: library, name: darkAppearance ? "library-dark" : "library-light")
        }

        // Exercise the real SwiftUI search sheet body with a completed local
        // text search in a native window, independently of the tab controller.
        let searchBooks = expanded.prefix(3).map {
            LibraryTextSearchBook(url: $0.id, title: $0.metadata.title, author: $0.metadata.authors.joined(separator: ", "))
        }
        let searchModel = LibraryTextSearchModel()
        searchModel.start(books: searchBooks, query: "тишины")
        for _ in 0..<200 {
            if !searchModel.isSearching { break }
            try await settle(20)
        }
        try require(searchModel.report?.hits.isEmpty == false, "Search sheet model failed to find synthetic book text")
        let searchWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 600),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        searchWindow.tabbingMode = .disallowed
        searchWindow.isReleasedWhenClosed = false
        searchWindow.title = "Folio search regression"
        searchWindow.contentView = NSHostingView(rootView: LibraryTextSearchView(books: searchBooks,
            onClose: {}, open: { _ in }, model: searchModel, initialQuery: "тишины").tint(.orange))
        searchWindow.makeKeyAndOrderFront(nil)
        try await settle(150)
        try await captureContent(of: searchWindow, name: "library-text-search-results")
        searchWindow.close()
        library.makeKeyAndOrderFront(nil)
        try await settle()
        print("PASS native full-text search results view with synthetic books")

        // Open the actual maintenance sheet with the disposable library
        // fixtures; its own onAppear must start the asynchronous scan.
        let duplicateModel = DuplicateReviewModel()
        let duplicateSheetWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 790, height: 580),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        duplicateSheetWindow.tabbingMode = .disallowed
        duplicateSheetWindow.isReleasedWhenClosed = false
        let duplicateSheetHost = NSHostingView(rootView: DuplicateBooksView(books: expanded,
            reveal: { _ in }, onClose: {}, model: duplicateModel))
        duplicateSheetWindow.contentView = duplicateSheetHost
        duplicateSheetWindow.makeKeyAndOrderFront(nil)
        for _ in 0..<200 {
            if duplicateModel.result != nil || duplicateModel.report != nil { break }
            try await settle(20)
        }
        try require(duplicateModel.result != nil && duplicateModel.isCurrent && !duplicateModel.isScanning,
                    "Opening duplicate search must finish a disposable-library scan without blocking the native window")
        duplicateSheetHost.layoutSubtreeIfNeeded()
        duplicateSheetWindow.displayIfNeeded()
        let sheetPoint = duplicateSheetWindow.convertToScreen(NSRect(x: 395, y: 290, width: 1, height: 1)).origin
        _ = duplicateSheetHost.accessibilityHitTest(sheetPoint)
        duplicateSheetWindow.close()
        try await settle()

        // Exercise the exact bounded result view the duplicate sheet uses,
        // with a synthetic group large enough to expose unbounded AX trees.
        let largeDuplicates = (0..<16_003).map { index in
            BookItem(id: booksDirectory.appendingPathComponent("catalog-only-\(index).epub"),
                     metadata: BookMetadata(title: "Long synthetic duplicate review \(index)", authors: ["Test"]),
                     coverData: nil, fileSize: Int64(index))
        }
        let duplicateIndex = DuplicateReviewIndex(groups: [DuplicateGroup(kind: .probable, books: largeDuplicates)])
        let duplicateWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 790, height: 580),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        duplicateWindow.tabbingMode = .disallowed
        duplicateWindow.isReleasedWhenClosed = false
        duplicateWindow.title = "Folio duplicate review regression"
        let duplicateHost = NSHostingView(rootView: DuplicateReviewResults(result: duplicateIndex,
            pageIndex: 0, showPage: { _ in }, reveal: { _ in }))
        duplicateWindow.contentView = duplicateHost
        duplicateWindow.makeKeyAndOrderFront(nil)
        for page in [0, duplicateIndex.pageCount - 1] {
            duplicateHost.rootView = DuplicateReviewResults(result: duplicateIndex, pageIndex: page,
                showPage: { _ in }, reveal: { _ in })
            try await settle(120)
            duplicateHost.layoutSubtreeIfNeeded()
            duplicateWindow.displayIfNeeded()
            try require(!containsNativeTable(duplicateHost), "Duplicate review must not build a nested native table")
            // The reported hang took place in NSHostingView.accessibilityHitTest.
            // Call that entry point at the window centre; the existing watchdog
            // must fail the process if accessibility graph construction stalls.
            let point = duplicateWindow.convertToScreen(NSRect(x: 395, y: 290, width: 1, height: 1)).origin
            _ = duplicateHost.accessibilityHitTest(point)
        }
        try await captureContent(of: duplicateWindow, name: "library-duplicate-review-last-page")
        duplicateWindow.close()
        library.makeKeyAndOrderFront(nil)
        try await settle()
        print("PASS native duplicate-review layout and accessibility hit-test, first and last of \(duplicateIndex.pageCount) bounded pages")


        for mode in 0...2 {
            let expectedSelection = stores.map(\.selection)
            UserDefaults.standard.set(mode, forKey: "folio.libraryViewStyle")
            UserDefaults.standard.set(mode == 2 ? 1.7 : 0.7, forKey: "folio.libraryBookScale")
            try await settle(250)
            try await captureContent(of: library, name: "library-mode-\(mode)")
            try require(stores.map(\.selection) == expectedSelection, "Changing library mode must retain each window's selected book")
            if mode == 1 {
                guard let collection = nativeView(library.contentView, identifier: "Folio.library.collection") else {
                    throw FolioError.message("Missing central library host during tree-mode regression")
                }
                try require(!containsNativeTable(collection), "Lazy central tree must not create a native NSTableView")
                print("PASS central library tree avoids NSTableView, with selection preserved in the tab group")
            }
        }

        for cycle in 0..<18 {
            let index = cycle % stores.count
            let store = stores[index]
            guard let window = windows[index] else { throw FolioError.message("Test window disappeared") }
            window.makeKeyAndOrderFront(nil)
            let width: CGFloat = [1000, 1120, 1500, 1880, 1260, 1040][cycle % 6]
            let height: CGFloat = cycle % 2 == 0 ? 680 : 940
            window.setContentSize(NSSize(width: width, height: height))
            dark = cycle % 2 != 0
            UserDefaults.standard.set(cycle % 3, forKey: "folio.libraryViewStyle")
            UserDefaults.standard.set(cycle % 2 == 0 ? 0.7 : 1.7, forKey: "folio.libraryBookScale")
            store.query = cycle % 3 == 0 ? "no matching title" : ""
            store.selection = cycle % 2 == 0 ? nil : expanded[cycle % expanded.count].id
            try await settle()
            store.query = ""
            store.selection = expanded[cycle % expanded.count].id
            try await settle()

            let bookURL = expanded[cycle % expanded.count].id
            store.openDocument(BookOpenRequest(url: bookURL, mode: "metadata"))
            try require(store.errorMessage == nil && store.editor != nil, "Editor failed to open")
            guard let editor = store.editor else { throw FolioError.message("Missing editor") }
            if let previewRoot = editor.previewRootURL { previewRoots.insert(previewRoot) }
            try await settle()
            editor.workspaceTab = "content"
            try await settle()
            if cycle == 0 {
                guard let resource = editor.resources.first(where: { $0.isEditable && $0.mediaType.contains("html") }),
                      let stamp = editor.openedValidationStamp else { throw FolioError.message("Source fixture missing") }
                editor.selectResource(resource.id)
                let original = editor.sourceText
                SourceCheckMarkers.shared.remember(EPUBCheckResult(summary: .init(checkerVersion: EPUBCheckRunner.version, nFatal: 0, nError: 0, nWarning: 1, nUsage: 0),
                    messages: [.init(ID: "FIXTURE-001", severity: "WARNING", message: "Synthetic EPUBCheck finding", additionalLocations: nil,
                                     locations: [.init(path: resource.id, line: 1, column: nil), .init(path: resource.id, line: nil, column: 2), .init(path: "different.xhtml", line: 1, column: 1)], suggestion: nil)], stamp: stamp, url: bookURL))
                try await settle()
                guard let source = findSourceEditor(window.contentView),
                      let scroll = source.enclosingScrollView, let host = scroll.superview as? SourceCodeEditor.SourceEditorContainer,
                      let index = source.lineIndex else { throw FolioError.message("Missing native source ruler") }
                let ruler = host.gutter
                try require(!scroll.hasVerticalRuler && !ruler.isHidden && ruler.bounds.width >= 40 && host.showsGutter, "Independent line gutter visible")
                try require(ruler.clipsToBounds, "Gutter drawing must be clipped to its bounds on macOS 14 and later")
                try require(!ruler.convert(ruler.bounds, to: nil).intersects(scroll.contentView.convert(scroll.contentView.bounds, to: nil)), "Gutter and clip must occupy separate horizontal regions")
                try require(ruler.diagnosticCount == 1, "Saved report marker must be present in exact resource")
                if let lineTwo = index.start(of: 2) {
                    source.setSelectedRange(NSRange(location: lineTwo, length: 0))
                    try await settle()
                    try require(source.activeLine == 2, "Native caret selection updates active line")
                }
                source.scrollRangeToVisible(NSRange(location: 0, length: 0))
                try await settle()
                guard let markerRect = ruler.visibleMarkerRect(line: 1),
                      let event = NSEvent.mouseEvent(with: .leftMouseDown, location: ruler.convert(NSPoint(x: markerRect.minX + 10, y: markerRect.midY), to: nil),
                                                     modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                     context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else {
                    throw FolioError.message("Marker row did not render")
                }
                ruler.mouseDown(with: event)
                try await settle()
                try require(source.selectedRange().location == 0 && source.activeLine == 1, "Native gutter click navigates to finding")
                // Verify actual glyphs, not just the native ruler. A previous
                // Window Server capture showed the ruler but no source text.
                try require(!original.isEmpty && source.string == original, "Native source must match the disposable XHTML")
                guard let manager = source.layoutManager, let container = source.textContainer else {
                    throw FolioError.message("Missing native TextKit layout")
                }
                manager.ensureLayout(for: container)
                window.makeFirstResponder(source)
                source.scrollRangeToVisible(NSRange(location: 0, length: 0))
                source.layoutSubtreeIfNeeded()
                source.displayIfNeeded()
                try await settle(400)
                let clip = scroll.contentView.convert(scroll.contentView.bounds, to: nil)
                let rulerWindowRect = ruler.convert(ruler.bounds, to: nil)
                let visibleTextRect = source.convert(source.visibleRect, to: nil).intersection(clip)
                let firstGlyphRect = manager.boundingRect(forGlyphRange: NSRange(location: 0, length: min(12, manager.numberOfGlyphs)), in: container)
                    .offsetBy(dx: source.textContainerOrigin.x, dy: source.textContainerOrigin.y)
                let firstGlyphWindowRect = source.convert(firstGlyphRect, to: nil)
                print("SOURCE VISUAL: sourceFrame=\(source.frame) visible=\(source.visibleRect) clip=\(clip) used=\(manager.usedRect(for: container)) glyphs=\(manager.numberOfGlyphs) origin=\(source.textContainerOrigin) ruler=\(rulerWindowRect) textWindowRect=\(visibleTextRect) glyphWindowRect=\(firstGlyphWindowRect)")
                try require(manager.numberOfGlyphs > 0 && clip.width > 40 && clip.height > 40 && source.visibleRect.width > 0 && source.visibleRect.height > 0, "Source layout must have visible glyphs")
                try await captureContent(of: window, name: "source-editor-line-navigation")
                let png = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
                    .appendingPathComponent("build/LayoutSnapshots/source-editor-line-navigation.png")
                guard let bitmap = NSBitmapImageRep(data: try Data(contentsOf: png)) else {
                    throw FolioError.message("Missing source-editor bitmap")
                }
                let sx = CGFloat(bitmap.pixelsWide) / max(window.frame.width, 1)
                let sy = CGFloat(bitmap.pixelsHigh) / max(window.frame.height, 1)
                // Window Server PNG rows start at the top. Restrict to the
                // first 100 points of the NSTextView viewport, excluding
                // the ruler, scrollers, divider and surrounding controls.
                // Do not assume the clip excludes the ruler: AppKit may
                // overlay it. The prior 116-pixel pass counted the ruler.
                let inkLeft = max(visibleTextRect.minX, rulerWindowRect.maxX) + 6
                let inkRight = visibleTextRect.maxX - 6
                let inkTop = visibleTextRect.maxY - 6
                let inkBottom = max(visibleTextRect.minY + 6, inkTop - 94)
                try require(inkRight > inkLeft + 20 && inkTop > inkBottom + 20,
                            "Code viewport must have space outside the ruler")
                let inkRect = NSRect(x: inkLeft, y: inkBottom, width: inkRight - inkLeft, height: inkTop - inkBottom)
                try require(!inkRect.intersects(rulerWindowRect), "Pixel gate must exclude line numbers and diagnostics")
                if let localBitmap = source.bitmapImageRepForCachingDisplay(in: source.visibleRect.intersection(source.bounds)) {
                    source.cacheDisplay(in: source.visibleRect.intersection(source.bounds), to: localBitmap)
                    if let imageData = localBitmap.representation(using: .png, properties: [:]) {
                        try imageData.write(to: png.deletingLastPathComponent().appendingPathComponent("source-editor-local-render.png"))
                    }
                }
                let x0 = max(0, Int(inkRect.minX * sx)), x1 = min(bitmap.pixelsWide, Int(inkRect.maxX * sx))
                let y0 = max(0, Int((window.frame.height - inkRect.maxY) * sy)), y1 = min(bitmap.pixelsHigh, Int((window.frame.height - inkRect.minY) * sy))
                try require(x1 > x0 && y1 > y0, "Code-only pixel crop must be inside the captured window")
                var ink = 0
                for y in y0..<y1 {
                    for x in x0..<x1 {
                        guard let rgb = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                        // Light fixture: actual syntax glyphs are much
                        // darker than the near-white panel. The active-line
                        // fill alone is deliberately not counted.
                        if min(rgb.redComponent, min(rgb.greenComponent, rgb.blueComponent)) < 0.65 { ink += 1 }
                    }
                }
                print("SOURCE VISUAL: code ink pixels=\(ink) crop=\(x0),\(y0),\(x1),\(y1)")
                if ink < 30 {
                    // Failure-only A/B diagnostics. None of these mutations are
                    // production code or a substitute for the original gate.
                    // Distinguish the hosted window path from TextKit drawing
                    // and from ruler/clip composition without another build.
                    print("SOURCE DIAGNOSTIC: original window active=\(NSApp.isActive) key=\(window.isKeyWindow) sourceLayer=\(source.wantsLayer) clipLayer=\(scroll.contentView.wantsLayer) scrollLayer=\(scroll.wantsLayer)")
                    // Paint the actual scroll hierarchy into a local bitmap,
                    // separately from the already saved document-only cache.
                    if let scrollBitmap = scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds) {
                        scroll.cacheDisplay(in: scroll.bounds, to: scrollBitmap)
                        if let data = scrollBitmap.representation(using: .png, properties: [:]) {
                            try data.write(to: png.deletingLastPathComponent().appendingPathComponent("source-editor-scroll-render.png"))
                        }
                    }
                    // Window Server capture of the same view with the ruler
                    // disabled. This must not be used to pass the real gate.
                    host.showsGutter = false
                    host.layoutSubtreeIfNeeded()
                    source.scrollRangeToVisible(NSRange(location: 0, length: 0))
                    source.needsDisplay = true
                    scroll.needsDisplay = true
                    window.display()
                    try await settle(300)
                    try? await captureContent(of: window, name: "source-editor-diagnostic-no-ruler")
                    host.showsGutter = true
                    host.layoutSubtreeIfNeeded()
                    // Ask AppKit to create explicit view backing layers; if
                    // this changes only the composited pixels it distinguishes
                    // an invalidation/backing issue from a glyph layout issue.
                    scroll.wantsLayer = true
                    scroll.contentView.wantsLayer = true
                    source.wantsLayer = true
                    source.needsDisplay = true
                    scroll.contentView.needsDisplay = true
                    scroll.needsDisplay = true
                    ruler.needsDisplay = true
                    window.display()
                    try await settle(300)
                    try? await captureContent(of: window, name: "source-editor-diagnostic-layer-backed")

                    // Put the unmodified production representable in a new,
                    // non-tabbed SwiftUI hosting window without a split view.
                    let diagnosticWindow = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 720, height: 420),
                        styleMask: [.titled, .closable], backing: .buffered, defer: false)
                    diagnosticWindow.isReleasedWhenClosed = false
                    diagnosticWindow.tabbingMode = .disallowed
                    diagnosticWindow.appearance = NSAppearance(named: .aqua)
                    diagnosticWindow.title = "Folio source editor standalone diagnostic"
                    diagnosticWindow.contentView = NSHostingView(rootView:
                        SourceCodeEditor(text: .constant(original), language: "application/xhtml+xml", theme: "auto")
                            .frame(maxWidth: .infinity, maxHeight: .infinity))
                    diagnosticWindow.makeKeyAndOrderFront(nil)
                    try await settle(350)
                    if let standalone = findSourceEditor(diagnosticWindow.contentView) {
                        standalone.scrollRangeToVisible(NSRange(location: 0, length: 0))
                        standalone.needsDisplay = true
                        print("SOURCE DIAGNOSTIC: standalone frame=\(standalone.frame) visible=\(standalone.visibleRect) stringMatches=\(standalone.string == original)")
                    }
                    try? await captureContent(of: diagnosticWindow, name: "source-editor-diagnostic-standalone")
                    // Reference native text view, same non-tabbed window,
                    // plain black text on white, no custom TextKit/ruler.
                    let referenceScroll = NSTextView.scrollableTextView()
                    if let reference = referenceScroll.documentView as? NSTextView {
                        reference.string = original
                        reference.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
                        reference.textColor = .black
                        reference.backgroundColor = .white
                        reference.textContainerInset = NSSize(width: 14, height: 14)
                        diagnosticWindow.contentView = referenceScroll
                        reference.scrollRangeToVisible(NSRange(location: 0, length: 0))
                        reference.needsDisplay = true
                        try await settle(300)
                        try? await captureContent(of: diagnosticWindow, name: "source-editor-diagnostic-native-reference")
                    }
                    diagnosticWindow.close()
                }
                try require(ink >= 30, "Code viewport contains no visible source glyphs")
                // Insert a line ABOVE the diagnostic; the saved on-disk stamp
                // stays unchanged but the old source position is no longer exact.
                editor.sourceText = "\n" + original
                try await settle()
                try require(ruler.diagnosticCount == 0, "Draft changes invalidate saved diagnostics")
                // A long disposable draft exercises the sibling gutter's
                // vertical synchronization without reintroducing a native ruler.
                editor.sourceText = original + String(repeating: "\n<!-- scroll fixture -->", count: 100)
                try await settle()
                guard let targetOffset = index.start(of: 80) else {
                    throw FolioError.message("Long source fixture has no line 80")
                }
                source.setSelectedRange(NSRange(location: targetOffset, length: 0))
                source.scrollRangeToVisible(NSRange(location: targetOffset, length: 0))
                try await settle(350)
                ruler.needsDisplay = true
                ruler.displayIfNeeded()
                try await settle(180)
                guard let row = ruler.visibleLineRect(line: 80), let fragment = source.fragmentRect(forLine: 80) else {
                    throw FolioError.message("Scrolled line number did not render")
                }
                let gutterMidY = ruler.convert(NSPoint(x: row.midX, y: row.midY), to: nil).y
                let sourceMidY = source.convert(NSPoint(x: fragment.midX, y: fragment.midY), to: nil).y
                try require(abs(gutterMidY - sourceMidY) < 1.5 && source.activeLine == 80, "Scrolled gutter aligns with native text fragment")
                try await captureContent(of: window, name: "source-editor-scrolled-gutter")
                // The actual formatting review view must show a native
                // before/after comparison without changing the live source.
                let formatFixture = #"<html xmlns="http://www.w3.org/1999/xhtml"><body><div id = 'sample'><p>one <em>two</em> three</p><p>four</p></div></body></html>"#
                editor.sourceText = formatFixture
                editor.optimizeCurrent()
                try require(editor.optimizationPreview?.first?.after.contains("<div id='sample'>\n") == true, "Source formatting preview exposes real structural changes")
                try require(editor.sourceText == formatFixture, "Showing a formatting preview must not modify source")
                let formatWindow = NSWindow(contentRect: NSRect(x: 60, y: 80, width: 1040, height: 640),
                    styleMask: [.titled, .closable], backing: .buffered, defer: false)
                formatWindow.isReleasedWhenClosed = false
                formatWindow.tabbingMode = .disallowed
                formatWindow.appearance = NSAppearance(named: .aqua)
                formatWindow.title = "Folio formatting preview regression"
                formatWindow.contentView = NSHostingView(rootView: OptimizationChangesView(editor: editor, onClose: {}))
                formatWindow.makeKeyAndOrderFront(nil)
                try await settle(180)
                try await captureContent(of: formatWindow, name: "source-formatting-preview")
                try require(editor.sourceText == formatFixture && editor.optimizationPreview?.isEmpty == false, "Native review view does not apply formatting")
                formatWindow.close()
                editor.cancelOptimizationPreview()
                window.makeKeyAndOrderFront(nil)
                editor.sourceText = original
                try await settle()
                SourceCheckMarkers.shared.forget(bookURL)
                print("PASS native source line ruler, caret highlight, report marker navigation and stale-draft exclusion")
            }
            // Actual NSTextView/WKWebView/image branches change within the same
            // native tab, including the blank/loaded preview transition.
            for resource in [editor.resources.first(where: { $0.mediaType.hasPrefix("image/") }),
                             editor.resources.first(where: { $0.mediaType == "text/css" }),
                             editor.document.readingOrder.first].compactMap({ $0 }) {
                editor.selectResource(resource.id)
                try await settle()
            }
            editor.readerShowsChapters = cycle % 2 == 0
            editor.readerFontSize = cycle % 2 == 0 ? 15 : 27
            AppPreferences.shared.readerPageSpread = cycle % 3 != 0
            editor.workspaceTab = "reader"
            try await settle(180)
            if cycle == 2 || cycle == 5 {
                try await captureContent(of: window, name: "reader-spread-controls-\(cycle)")
            }
            editor.workspaceTab = "metadata"
            try await settle()
            try require(editor.errorMessage == nil, "Editor preview produced an error")
            // No drafts are changed or saved. This mirrors successful navigation
            // back to the library without presenting a modal close confirmation.
            store.editor = nil
            try await settle()
            print("PASS layout interaction cycle \(cycle + 1)/18")
        }

        library.makeKeyAndOrderFront(nil)
        middle.performClose(nil)
        try await settle(160)
        try require(closedWindows.contains(ObjectIdentifier(middle)), "Middle native tab did not close")
        try require(library.tabbedWindows?.count == 2, "Middle native tab was not removed")
        last.performClose(nil)
        try await settle(160)
        try require(closedWindows.contains(ObjectIdentifier(last)), "Penultimate native tab did not close")
        try require((library.tabbedWindows?.count ?? 1) == 1, "Penultimate close did not leave one window")
        try require(!closedWindows.contains(ObjectIdentifier(library)), "Remaining library closed unexpectedly")
        let finalBooks = try Self.snapshot(booksDirectory)
        try require(finalBooks == originalBooks, "Layout work modified an EPUB or created a sidecar")
        finish(success: true, message: "actual SwiftUI library/editor views, 18 mode/resize/appearance cycles, \(steps) display turns, three native tabs and penultimate close; EPUBs unchanged")
    }

    private static func snapshot(_ directory: URL) throws -> [String: Data] {
        try Dictionary(uniqueKeysWithValues: FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
    }

    private func logWindowHierarchy(_ window: NSWindow, name: String) {
        guard let content = window.contentView else {
            print("VIEW TREE \(name): missing content view")
            return
        }
        let root = content.superview ?? content
        print("VIEW TREE \(name): window=\(window.windowNumber), appActive=\(NSApp.isActive), key=\(window.isKeyWindow), main=\(window.isMainWindow), frame=\(window.frame), contentLayoutRect=\(window.contentLayoutRect)")
        // Breadth-first traversal includes titlebar/material siblings before
        // deep SwiftUI content can consume the bounded diagnostic budget.
        var pending: [(view: NSView, depth: Int, path: String)] = [(root, 0, "0")]
        var cursor = 0
        var truncated = false
        while cursor < pending.count && cursor < 200 {
            let entry = pending[cursor]
            cursor += 1
            let view = entry.view
            let className = String(String(reflecting: type(of: view)).prefix(200))
            print("VIEW \(entry.path) class=\(className), frame=\(view.frame), bounds=\(view.bounds), windowRect=\(view.convert(view.bounds, to: nil)), hidden=\(view.isHidden), ancestorHidden=\(view.isHiddenOrHasHiddenAncestor), alpha=\(view.alphaValue), safeAreaInsets=\(view.safeAreaInsets)")
            if let scroll = view as? NSScrollView {
                let clip = scroll.contentView
                print("  SCROLL \(entry.path) contentInsets=\(scroll.contentInsets), scrollerInsets=\(scroll.scrollerInsets), automaticallyAdjustsContentInsets=\(scroll.automaticallyAdjustsContentInsets), contentSize=\(scroll.contentSize), clipClass=\(String(reflecting: type(of: clip))), clipFrame=\(clip.frame), clipBounds=\(clip.bounds), clipInsets=\(clip.contentInsets), documentFrame=\(String(describing: scroll.documentView?.frame))")
            }
            if let material = view as? NSVisualEffectView {
                print("  MATERIAL \(entry.path) material=\(material.material.rawValue), blendingMode=\(material.blendingMode.rawValue), state=\(material.state.rawValue), emphasized=\(material.isEmphasized)")
            }
            if entry.depth < 10 {
                for (index, child) in view.subviews.enumerated() {
                    guard pending.count < 200 else { truncated = true; break }
                    pending.append((child, entry.depth + 1, entry.path + ".\(index)"))
                }
            } else if !view.subviews.isEmpty {
                truncated = true
            }
        }
        print("END VIEW TREE \(name): views=\(cursor), maxDepth=10, truncated=\(truncated)")
    }

    private func nativeView(_ root: NSView?, identifier: String) -> NSView? {
        guard let root else { return nil }
        if root.identifier?.rawValue == identifier { return root }
        for child in root.subviews {
            if let match = nativeView(child, identifier: identifier) { return match }
        }
        return nil
    }

    private func findSourceEditor(_ view: NSView?) -> SourceCodeEditor.SourceTextView? {
        guard let view else { return nil }
        if let source = view as? SourceCodeEditor.SourceTextView { return source }
        for child in view.subviews { if let match = findSourceEditor(child) { return match } }
        return nil
    }

    private func containsNativeTable(_ view: NSView) -> Bool {
        view is NSTableView || view.subviews.contains(where: containsNativeTable)
    }

    private func captureContent(of window: NSWindow, name: String) async throws {
        // cacheDisplay misses SwiftUI's compositor-owned layers. Capture only
        // this fixture window by its Window Server ID, never the full desktop.
        try require(window.isVisible && window.windowNumber > 0, "Snapshot fixture window is not visible")
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        try await settle(250)
        logWindowHierarchy(window, name: name)
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            .appendingPathComponent("build/LayoutSnapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(name + ".png")
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let process = Process()
        let errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-o", "-l", String(window.windowNumber), destination.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        try process.run()
        let deadline = Date().addingTimeInterval(10)
        while process.isRunning && Date() < deadline {
            // Yield the main actor so AppKit/SwiftUI can finish compositing
            // while screencapture requests pixels from the Window Server.
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        if process.isRunning {
            process.terminate()
            for _ in 0..<20 {
                if !process.isRunning { break }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            if process.isRunning { _ = Darwin.kill(process.processIdentifier, SIGKILL) }
            throw FolioError.message("Window snapshot \(name) exceeded its 10-second timeout")
        }
        let detail = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        try require(process.terminationStatus == 0, "Window snapshot \(name) failed: \(detail)")
        let data = try Data(contentsOf: destination)
        guard let bitmap = NSBitmapImageRep(data: data), bitmap.pixelsWide > 200, bitmap.pixelsHigh > 200 else {
            throw FolioError.message("Window snapshot \(name) did not produce a usable PNG")
        }
        print("PASS layout snapshot: \(name), \(bitmap.pixelsWide)×\(bitmap.pixelsHigh), fixture window \(window.windowNumber)")
    }

    private func finish(success: Bool, message: String) -> Never {
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        for store in stores { store.editor = nil }
        for window in windows.values { window.orderOut(nil) }
        for previewRoot in previewRoots { try? FileManager.default.removeItem(at: previewRoot) }
        try? FileManager.default.removeItem(at: root)
        print("\(success ? "PASS" : "FAIL") layout regression: \(message)")
        exit(success ? 0 : 1)
    }
}
