import AppKit
import ObjectiveC

/// Installs a window-owned close guard. SwiftUI may replace its background views
/// while AppKit removes a tab; the guard must outlive those views.
@MainActor
enum FolioWindowLifecycle {
    private static var associationKey: UInt8 = 0
    private final class WeakWindow {
        weak var value: NSWindow?
        init(_ value: NSWindow) { self.value = value }
    }
    private static var windows: [WeakWindow] = []
    static let tabbingIdentifier = "com.zel0th.Folio.books"

    enum BackResult { case closedWindow, returnedToLibrary, cancelled, unavailable }

    @discardableResult
    static func install(on window: NSWindow, isLibrary: @escaping () -> Bool = { false }, shouldClose: @escaping () -> Bool) -> FolioWindowDelegate {
        if let guardDelegate = objc_getAssociatedObject(window, &associationKey) as? FolioWindowDelegate {
            guardDelegate.update(on: window, isLibrary: isLibrary, shouldClose: shouldClose)
            return guardDelegate
        }
        let guardDelegate = FolioWindowDelegate(window: window, original: window.delegate, isLibrary: isLibrary, shouldClose: shouldClose)
        objc_setAssociatedObject(window, &associationKey, guardDelegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        windows.removeAll { $0.value == nil }
        windows.append(WeakWindow(window))
        window.delegate = guardDelegate
        // Configure before the window is displayed. AppKit owns tab insertion and
        // removal; never enqueue addTabbedWindow from viewDidMoveToWindow. Those
        // callbacks also run during teardown, when a tab group is inconsistent.
        window.tabbingIdentifier = tabbingIdentifier
        window.tabbingMode = .preferred
        return guardDelegate
    }

    /// Back removes this book's native tab through the same close guard as ⌘W.
    /// Only the last Folio window returns to a library in place, keeping the app
    /// available. The fallback performs its own save/discard/cancel decision.
    @discardableResult
    static func goBack(from window: NSWindow?, returnToLibraryIfLastWindow: () -> Bool) -> BackResult {
        guard let window,
              let guardDelegate = objc_getAssociatedObject(window, &associationKey) as? FolioWindowDelegate,
              guardDelegate.phase == .open else { return .unavailable }
        windows.removeAll { $0.value == nil }
        let others = windows.compactMap(\.value).filter { other in
            guard other !== window,
                  let delegate = objc_getAssociatedObject(other, &associationKey) as? FolioWindowDelegate else { return false }
            return delegate.phase == .open
        }
        guard !others.isEmpty else {
            return guardDelegate.returnToLibrary(returnToLibraryIfLastWindow) ? .returnedToLibrary : .cancelled
        }
        let library = others.first { other in
            (objc_getAssociatedObject(other, &associationKey) as? FolioWindowDelegate)?.representsLibrary == true
        }
        // Do not clear the editor or substitute a LibraryView before AppKit has
        // removed this window from its tab group.
        window.performClose(nil)
        guard guardDelegate.phase == .closed else { return .cancelled }
        if let library {
            if library.isMiniaturized { library.deminiaturize(nil) }
            library.makeKeyAndOrderFront(nil)
        }
        return .closedWindow
    }
}

@MainActor
final class FolioWindowDelegate: NSObject, NSWindowDelegate {
    enum Phase { case open, confirming, closing, closed }
    private(set) var phase: Phase = .open
    private weak var window: NSWindow?
    // Retain SwiftUI's delegate while interposing, then restore it on close.
    private var original: NSWindowDelegate?
    private var shouldClose: (() -> Bool)?
    private var isLibrary: (() -> Bool)?
    fileprivate var representsLibrary: Bool { isLibrary?() ?? false }

    fileprivate init(window: NSWindow, original: NSWindowDelegate?, isLibrary: @escaping () -> Bool, shouldClose: @escaping () -> Bool) {
        self.window = window
        self.original = original
        self.shouldClose = shouldClose
        self.isLibrary = isLibrary
        super.init()
    }

    fileprivate func update(on window: NSWindow, isLibrary: @escaping () -> Bool, shouldClose: @escaping () -> Bool) {
        guard phase == .open || phase == .confirming else { return }
        self.shouldClose = shouldClose
        self.isLibrary = isLibrary
        if window.delegate !== self {
            original = window.delegate
            window.delegate = self
        }
    }

    fileprivate func returnToLibrary(_ action: () -> Bool) -> Bool {
        guard phase == .open else { return false }
        phase = .confirming
        defer { if phase == .confirming { phase = .open } }
        return action()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === window, phase == .open else { return false }
        phase = .confirming
        defer { if phase == .confirming { phase = .open } }
        // A refusal must not call SwiftUI's close handler or change navigation.
        guard shouldClose?() ?? true else { return false }
        guard original?.windowShouldClose?(sender) ?? true else { return false }
        phase = .closing
        return true
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === self.window, phase != .closed else { return }
        phase = .closed
        let original = self.original
        // Keep the proxy alive through any synchronous SwiftUI teardown.
        withExtendedLifetime(self) {
            original?.windowWillClose?(notification)
            if window.delegate === self { window.delegate = original }
            self.original = nil
            self.shouldClose = nil
            self.isLibrary = nil
            // Keep this empty, closed marker associated until NSWindow itself
            // dies. A late SwiftUI view callback must not install a fresh guard
            // or change tabbing configuration on the window being torn down.
        }
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || (original?.responds(to: selector) ?? false)
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
        original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector)
    }
}
