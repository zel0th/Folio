import AppKit
import SwiftUI
import Darwin
import FolioCore

/// Full library window: actual LibraryView, NSSplitViewController, store,
/// scrolling inspector and fixed validation footer with packaged EPUBCheck.
@main
@MainActor
private enum EPUBCheckUIRegressionApp {
    static func main() {
        setbuf(stdout, nil)
        print("START EPUBCheck UI: explicit AppKit application")
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 180) {
            fputs("FAIL EPUBCheck UI: watchdog expired\n", stderr)
            exit(2)
        }
        let app = NSApplication.shared
        let delegate = EPUBCheckUIRegressionDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
        fatalError("AppKit event loop returned before assertions completed")
    }
}

@MainActor
private final class EPUBCheckUIRegressionDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    private var driver: EPUBCheckUIDriver?

    func applicationDidFinishLaunching(_ notification: Notification) {
        print("START EPUBCheck UI: constructing native window")
        let driver = EPUBCheckUIDriver()
        self.driver = driver
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1260, height: 820),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered, defer: false)
        window.title = "Folio repeat-check regression"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ValidationInspectorHost(driver: driver))
        window.center()
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        print("START EPUBCheck UI: explicit window ordered front, visible=\(window.isVisible)")
        DispatchQueue.main.async { driver.start(window) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@MainActor
private struct ValidationInspectorHost: View {
    @ObservedObject var driver: EPUBCheckUIDriver

    var body: some View {
        LibraryView(validationSession: driver.session, sourceRequestHandler: { driver.sourceRequest = $0 })
            .environmentObject(driver.store)
            .environmentObject(AppPreferences.shared)
            .frame(minWidth: 980, minHeight: 650)
    }
}

@MainActor
private final class EPUBCheckUIDriver: ObservableObject {
    let session: LibraryValidationSession
    let store: LibraryStore
    let directory: URL
    private var original: [URL: Data] = [:]
    var sourceRequest: BookOpenRequest?
    private var repairMode: Bool { CommandLine.arguments.contains("--repair-actions") }
    private var started = false
    private var model: EPUBCheckModel { session.standard }

    init() {
        let args = CommandLine.arguments
        session = LibraryValidationSession(runner: EPUBCheckRunner(resources: URL(fileURLWithPath: args[1])))
        directory = URL(fileURLWithPath: args[2], isDirectory: true)
        setenv("FOLIO_LIBRARY", directory.path, 1)
        setenv("FOLIO_DATA_DIRECTORY", directory.deletingLastPathComponent().appendingPathComponent("Data").path, 1)
        UserDefaults.standard.setVolatileDomain([
            "folio.language": "ru", "folio.appearance": "auto",
            "excludedBookPaths": [String](), "ApplePersistenceIgnoreState": true,
            "NSQuitAlwaysKeepsWindows": false, "NSShouldRestoreWindows": false
        ], forName: UserDefaults.argumentDomain)
        store = LibraryStore(loadLibrary: false)
    }

    func start(_ window: NSWindow) {
        guard !started else { return }
        started = true
        print("START EPUBCheck UI: captured native window")
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        Task { @MainActor in
            do {
                let catalog = await LibraryCatalogCache.shared.scan(directory)
                guard catalog.failures.isEmpty, catalog.books.count >= (repairMode ? 1 : 2) else { throw failure("native library fixture catalog failed") }
                for book in catalog.books { original[book.id] = try Data(contentsOf: book.id) }
                let expanded = catalog.books.enumerated().map { index, book -> BookItem in
                    var metadata = book.metadata
                    if index == 0 {
                        metadata.description = String(repeating: "Длинное описание для проверки прокрутки инспектора. ", count: 160)
                    }
                    return BookItem(id: book.id, metadata: metadata, coverData: book.coverData, fileSize: book.fileSize)
                }
                store.books = expanded
                store.selection = expanded[0].id
                try await settle(window)
                if repairMode {
                    try await repairActions(window, book: expanded[0].id)
                    print("PASS native repair controls: physical source, preview, discard and confirmed apply clicks")
                    exit(0)
                }
                for index in 0..<6 {
                    print("START EPUBCheck UI: full library click cycle \(index + 1)")
                    if index == 1 { window.setContentSize(NSSize(width: 1000, height: 680)) }
                    if index == 2 { window.setContentSize(NSSize(width: 1380, height: 900)) }
                    if index == 4 { store.selection = expanded[1].id }
                    try await settle(window)
                    guard let book = store.selection else { throw failure("no current library selection") }
                    let before = model.lastCheckedAt
                    let button = try await actionButton(window)
                    print("START EPUBCheck UI: native button found, enabled=\(button.isEnabled)")
                    guard button.isEnabled else { throw failure("button disabled before click \(index)") }
                    guard button.window === window, !button.isHiddenOrHasHiddenAncestor,
                          button.visibleRect.contains(NSPoint(x: button.bounds.midX, y: button.bounds.midY)) else {
                        throw failure("fixed action is not visible in the library window")
                    }
                    if index != 5 {
                        // AppKit sends the event at the actual visible button
                        // position in the test window; exercise hit testing,
                        // not a direct call to the validation model.
                        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
                        print("START EPUBCheck UI: posting native mouse events at \(point)")
                        let time = ProcessInfo.processInfo.systemUptime
                        for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                            guard let event = NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                                timestamp: time, windowNumber: window.windowNumber, context: nil,
                                eventNumber: index + 1, clickCount: 1, pressure: 1) else {
                                throw failure("failed to create native test mouse event")
                            }
                            NSApp.postEvent(event, atStart: false)
                        }
                        // A fast validation may already have completed by the
                        // time the event loop returns; require a fresh report.
                        for _ in 0..<20 {
                            if model.isRunning || model.lastCheckedAt.map({ stamp in before.map { stamp > $0 } ?? true }) == true {
                                break
                            }
                            try await Task.sleep(nanoseconds: 50_000_000)
                        }
                    } else {
                        // Also exercise AppKit's target/action path directly.
                        print("START EPUBCheck UI: performing native action")
                        button.performClick(nil)
                    }
                    print("START EPUBCheck UI: action returned running=\(model.isRunning)")
                    guard model.isRunning || model.lastCheckedAt.map({ stamp in before.map { stamp > $0 } ?? true }) == true else {
                        throw failure("button did not initiate validation \(index)")
                    }
                    if index == 2 {
                        // Replace the real inspector root by publishing fresh
                        // book metadata while the selected book stays the same.
                        // A per-window validation must not be cancelled.
                        var changed = expanded
                        let first = expanded[0]
                        var metadata = first.metadata
                        metadata.description += " Дополнительное описание."
                        changed[0] = BookItem(id: first.id, metadata: metadata, coverData: first.coverData, fileSize: first.fileSize)
                        store.books = changed
                    }
                    for _ in 0..<600 {
                        if !model.isRunning { break }
                        try await Task.sleep(nanoseconds: 100_000_000)
                    }
                    guard !model.isRunning, model.result?.url == book.standardizedFileURL,
                          let report = model.result, !report.messages.isEmpty,
                          let checked = model.lastCheckedAt, (before.map { checked > $0 } ?? true) else {
                        throw failure("validation did not return a fresh report \(index): \(model.error ?? "no error")")
                    }
                    try await settle(window)
                    let next = try await actionButton(window)
                    guard next.isEnabled else { throw failure("button did not re-enable \(index)") }
                    for (url, bytes) in original {
                        guard try Data(contentsOf: url) == bytes else { throw failure("fixture changed") }
                    }
                    print("PASS native validation action \(index + 1)/6, fresh timestamp and enabled control")
                }
                print("PASS native EPUBCheck repeated full-library window regression")
                exit(0)
            } catch {
                fputs("FAIL EPUBCheck UI: \(error)\n", stderr)
                exit(1)
            }
        }
    }

    private func repairActions(_ window: NSWindow, book: URL) async throws {
        guard let bytes = original[book] else { throw failure("missing fixture bytes") }
        // Same user-visible full-check control, under the real scrolling inspector.
        try await click(window, id: "library-epubcheck")
        try await wait("initial repair report") { self.model.result != nil && !self.model.isRunning }
        guard let report = model.result, report.summary.nError == 4,
              let quote = report.messages.first(where: { $0.ID == "RSC-005" && $0.locations?.contains(where: { $0.line == 4 }) == true }),
              let quoteLocation = quote.locations?.first(where: { $0.line == 4 }),
              let unrelated = report.messages.first(where: { $0.ID == "RSC-005" && $0.locations?.contains(where: { $0.line == 6 }) == true }),
              let unrelatedLocation = unrelated.locations?.first(where: { $0.line == 6 }) else { throw failure("repair fixture diagnostics differ") }
        print("START repair gate: quoting line 4, deliberately unsupported RSC-005 at line 6")
        try await settle(window)
        // A visible footer source action must route a real resource request to the
        // library scene; using another store exercises BookEditor navigation.
        try await click(window, id: "library-repair-footer-source")
        try await wait("footer source request") { self.sourceRequest != nil }
        guard let requested = sourceRequest, requested.url == book, requested.sourcePath == quoteLocation.path, requested.sourceLine == 4 else { throw failure("invalid source request") }
        let editorStore = LibraryStore(loadLibrary: false)
        editorStore.openDocument(requested)
        guard editorStore.editor?.selectedResource == requested.sourcePath,
              editorStore.editor?.sourceJumpLine == requested.sourceLine else { throw failure("source click did not select exact resource/line") }
        editorStore.editor = nil
        sourceRequest = nil
        // Exercise the previously unresponsive controls in the actual report.
        try await click(window, id: libraryDiagnosticActionID("library-repair-source", issue: quote, location: quoteLocation), scroll: true)
        try await wait("row source request") { self.sourceRequest?.sourcePath == quoteLocation.path && self.sourceRequest?.sourceLine == 4 }
        sourceRequest = nil
        // The first report entry is an unsupported attribute at line 6.
        // Click it too: refusal is intentional, visible, and must not write.
        try await click(window, id: libraryDiagnosticActionID("library-repair-preview", issue: unrelated, location: unrelatedLocation), scroll: true)
        try await wait("unsafe preview refusal") { self.session.repair.error != nil && !self.session.repair.busy }
        guard session.repair.preview == nil, try Data(contentsOf: book) == bytes else { throw failure("unsupported diagnostic changed original") }
        print("PASS native unsupported diagnostic refused without writing")
        try await click(window, id: libraryDiagnosticActionID("library-repair-preview", issue: quote, location: quoteLocation), scroll: true)
        try await wait("row preview started/completed") { self.session.repair.busy || self.session.repair.preview != nil || self.session.repair.error != nil }
        try await wait("row preview completed") { !self.session.repair.busy }
        guard session.repair.preview?.removed == 2, try Data(contentsOf: book) == bytes else { throw failure("row preview did not verify unchanged original: \(session.repair.error ?? "none")") }
        try await click(window, id: "library-repair-discard")
        try await wait("discard") { self.session.repair.preview == nil }
        // The large explicit action must also work after a resize and after a
        // report/preview has populated the inspector; no scroll necessary.
        window.setContentSize(NSSize(width: 1000, height: 680))
        try await settle(window)
        try await click(window, id: "library-repair-start")
        try await wait("repair preview") { self.session.repair.preview != nil || self.session.repair.error != nil }
        guard let preview = session.repair.preview, preview.removed == 2,
              try Data(contentsOf: book) == bytes else { throw failure("fixed repair action did not preview: \(session.repair.error ?? "none")") }
        try await click(window, id: "library-repair-apply")
        try await wait("apply confirmation sheet") { window.attachedSheet != nil }
        guard let sheet = window.attachedSheet else { throw failure("confirmation missing") }
        let dismiss = try await actionButton(sheet, id: nil, title: L("Отмена"))
        try await clickButton(sheet, dismiss, scroll: false)
        try await wait("cancel confirmation") { window.attachedSheet == nil }
        guard session.repair.preview?.stagedFingerprint == preview.stagedFingerprint,
              try Data(contentsOf: book) == bytes else { throw failure("cancelled confirmation changed original") }
        try await click(window, id: "library-repair-apply")
        try await wait("second apply confirmation sheet") { window.attachedSheet != nil }
        guard let nextSheet = window.attachedSheet else { throw failure("second confirmation missing") }
        let confirm = try await actionButton(nextSheet, id: nil, title: L("Применить исправление"))
        try await clickButton(nextSheet, confirm, scroll: false)
        try await wait("apply/recheck") { !self.session.repair.applying && !self.model.isRunning && self.session.repair.backup != nil && self.model.result != nil }
        guard let backup = session.repair.backup, let after = model.result,
              after.summary.nError == 2,
              try Data(contentsOf: backup) == bytes,
              try Data(contentsOf: book) == preview.candidate.archive else { throw failure("confirmed apply/backup/recheck failed") }
        print("PASS native repair actual clicks; source exact, verified preview, confirmed apply, backup, fresh report")
    }

    private func wait(_ label: String, _ condition: () -> Bool) async throws {
        for _ in 0..<600 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw failure("timed out: \(label)")
    }

    private func click(_ window: NSWindow, id: String, scroll: Bool = false) async throws {
        let button = try await actionButton(window, id: id)
        try await clickButton(window, button, scroll: scroll)
    }

    private func clickButton(_ window: NSWindow, _ button: NSButton, scroll: Bool) async throws {
        if scroll {
            _ = button.scrollToVisible(button.bounds)
            try await settle(window)
        }
        guard button.isEnabled, button.window === window, !button.isHiddenOrHasHiddenAncestor,
              button.visibleRect.contains(NSPoint(x: button.bounds.midX, y: button.bounds.midY)) else {
            throw failure("repair control not visible/enabled: \(button.title)")
        }
        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1) else { throw failure("could not create repair click") }
            NSApp.postEvent(event, atStart: false)
        }
        try await settle(window)
    }

    private func settle(_ window: NSWindow) async throws {
        try await Task.sleep(nanoseconds: 250_000_000)
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
    }

    private func actionButton(_ window: NSWindow, id: String? = "library-epubcheck", title: String? = nil) async throws -> NSButton {
        func find(_ view: NSView?) -> NSButton? {
            guard let view else { return nil }
            if let button = view as? NSButton, (id != nil && button.accessibilityIdentifier() == id) || (title != nil && button.title == title) {
                return button
            }
            for child in view.subviews {
                if let found = find(child) { return found }
            }
            return nil
        }
        for _ in 0..<40 {
            if let button = find(window.contentView) { return button }
            try await settle(window)
        }
        throw failure("native validation action not found in rendered inspector")
    }

    private func failure(_ text: String) -> NSError {
        NSError(domain: "Folio EPUBCheck native regression", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
    }
}
