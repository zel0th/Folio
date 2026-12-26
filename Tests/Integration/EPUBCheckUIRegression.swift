import AppKit
import SwiftUI
import Darwin

/// A real native SwiftUI host with the scrolling validation inspector and
/// actual signed EPUBCheck binary. Only a disposable fixture is opened.
@main
@MainActor
private struct EPUBCheckUIRegressionApp: App {
    @NSApplicationDelegateAdaptor(EPUBCheckUIRegressionDelegate.self) private var delegate
    @StateObject private var driver: EPUBCheckUIDriver

    init() {
        setbuf(stdout, nil)
        print("START EPUBCheck UI: initializing native fixture, bundle=\(Bundle.main.bundleIdentifier ?? "none")")
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 180) {
            fputs("FAIL EPUBCheck UI: watchdog expired\n", stderr)
            exit(2)
        }
        let driver = EPUBCheckUIDriver()
        _driver = StateObject(wrappedValue: driver)
        print("START EPUBCheck UI: initialized fixture")
    }

    var body: some Scene {
        WindowGroup("Folio repeat-check regression") {
            ScrollView {
                LibraryValidationView(bookURL: driver.book, standard: driver.model)
                    .padding(16)
                    .id(driver.identity)
            }
            .frame(minWidth: 350, minHeight: 450)
            .background(ValidationWindowCapture(driver: driver))
        }
        .defaultSize(width: 475, height: 680)
        .defaultLaunchBehavior(.presented)
    }
}

@MainActor
private final class EPUBCheckUIRegressionDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        print("START EPUBCheck UI: applicationWillFinishLaunching")
        NSApp.setActivationPolicy(.regular)
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        print("START EPUBCheck UI: applicationDidFinishLaunching windows=\(NSApp.windows.count)")
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@MainActor
private struct ValidationWindowCapture: NSViewRepresentable {
    let driver: EPUBCheckUIDriver
    func makeNSView(context: Context) -> Capture { Capture(driver) }
    func updateNSView(_ nsView: Capture, context: Context) {}
    final class Capture: NSView {
        weak var driver: EPUBCheckUIDriver?
        init(_ driver: EPUBCheckUIDriver) { self.driver = driver; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError("not supported") }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DispatchQueue.main.async { [weak driver] in driver?.start(window) }
        }
    }
}

@MainActor
private final class EPUBCheckUIDriver: ObservableObject {
    @Published var identity = UUID()
    @Published private(set) var model: EPUBCheckModel
    let book: URL
    private let runner: EPUBCheckRunner
    private let original: Data
    private var started = false

    init() {
        let args = CommandLine.arguments
        runner = EPUBCheckRunner(resources: URL(fileURLWithPath: args[1]))
        model = EPUBCheckModel(runner: runner)
        book = URL(fileURLWithPath: args[2])
        original = try! Data(contentsOf: book)
    }

    func start(_ window: NSWindow) {
        guard !started else { return }
        started = true
        print("START EPUBCheck UI: captured native window")
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        Task { @MainActor in
            do {
                for index in 0..<4 {
                    print("START EPUBCheck UI: click cycle \(index + 1)")
                    if index == 2 {
                        // Recreate the entire validation view and its model.
                        model = EPUBCheckModel(runner: runner)
                        identity = UUID()
                    }
                    try await settle(window)
                    let before = model.lastCheckedAt
                    let button = try await actionButton(window)
                    print("START EPUBCheck UI: native button found, enabled=\(button.isEnabled)")
                    guard button.isEnabled else { throw failure("button disabled before click \(index)") }
                    button.scrollToVisible(button.bounds)
                    try await settle(window)
                    if index.isMultiple(of: 2) {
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
                    for _ in 0..<600 {
                        if !model.isRunning { break }
                        try await Task.sleep(nanoseconds: 100_000_000)
                    }
                    guard !model.isRunning, model.result?.url == book.standardizedFileURL,
                          let checked = model.lastCheckedAt, (before.map { checked > $0 } ?? true) else {
                        throw failure("validation did not return a fresh report \(index): \(model.error ?? "no error")")
                    }
                    try await settle(window)
                    let next = try await actionButton(window)
                    guard next.isEnabled else { throw failure("button did not re-enable \(index)") }
                    guard try Data(contentsOf: book) == original else { throw failure("fixture changed") }
                    print("PASS native validation action \(index + 1)/4, fresh timestamp and enabled control")
                }
                print("PASS native EPUBCheck repeat and recreated inspector regression")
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
