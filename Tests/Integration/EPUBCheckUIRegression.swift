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
        LibraryView(validationSession: driver.session)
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
                guard catalog.failures.isEmpty, catalog.books.count >= 2 else { throw failure("native library fixture catalog failed") }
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

    private func settle(_ window: NSWindow) async throws {
        try await Task.sleep(nanoseconds: 250_000_000)
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
    }

    private func actionButton(_ window: NSWindow) async throws -> NSButton {
        func find(_ view: NSView?) -> NSButton? {
            guard let view else { return nil }
            if let button = view as? NSButton, button.accessibilityIdentifier() == "library-epubcheck" {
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
