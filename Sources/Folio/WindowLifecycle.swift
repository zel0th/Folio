import AppKit
import ObjectiveC

/// Installs a window-owned close guard. SwiftUI may replace its background views
/// while AppKit removes a tab; the guard must outlive those views.
@MainActor
enum FolioWindowLifecycle {
    private static var associationKey: UInt8 = 0
    static let tabbingIdentifier = "com.zel0th.Folio.books"

    @discardableResult
    static func install(on window: NSWindow, shouldClose: @escaping () -> Bool) -> FolioWindowDelegate {
        if let guardDelegate = objc_getAssociatedObject(window, &associationKey) as? FolioWindowDelegate {
            guardDelegate.update(on: window, shouldClose: shouldClose)
            return guardDelegate
        }
        let guardDelegate = FolioWindowDelegate(window: window, original: window.delegate, shouldClose: shouldClose)
        objc_setAssociatedObject(window, &associationKey, guardDelegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        window.delegate = guardDelegate
        // Configure before the window is displayed. AppKit owns tab insertion and
        // removal; never enqueue addTabbedWindow from viewDidMoveToWindow. Those
        // callbacks also run during teardown, when a tab group is inconsistent.
        window.tabbingIdentifier = tabbingIdentifier
        window.tabbingMode = .preferred
        return guardDelegate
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

    fileprivate init(window: NSWindow, original: NSWindowDelegate?, shouldClose: @escaping () -> Bool) {
        self.window = window
        self.original = original
        self.shouldClose = shouldClose
        super.init()
    }

    fileprivate func update(on window: NSWindow, shouldClose: @escaping () -> Bool) {
        guard phase == .open || phase == .confirming else { return }
        self.shouldClose = shouldClose
        if window.delegate !== self {
            original = window.delegate
            window.delegate = self
        }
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
