import AppKit

@MainActor
private final class OriginalWindowDelegate: NSObject, NSWindowDelegate {
    var permitsClose = true
    var decisions = 0
    var closed = 0
    var resized = 0
    func windowShouldClose(_ sender: NSWindow) -> Bool { decisions += 1; return permitsClose }
    func windowWillClose(_ notification: Notification) { closed += 1 }
    func windowDidResize(_ notification: Notification) { resized += 1 }
}

@main
private struct WindowLifecycleRegression {
    @MainActor
    static func main() {
        setbuf(stdout, nil)
        _ = NSApplication.shared
        var assertions = 0
        func check(_ condition: @autoclosure () -> Bool, _ description: String) {
            assertions += 1
            guard condition() else { fatalError("FAIL: \(description)") }
        }
        func makeWindow() -> NSWindow {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.title = "Book"
            return window
        }

        let window = makeWindow()
        let original = OriginalWindowDelegate()
        window.delegate = original
        var confirms = 0
        let bridge = FolioWindowLifecycle.install(on: window) { confirms += 1; return false }
        check(window.tabbingMode == .preferred, "native tabbing is preferred")
        check(window.tabbingIdentifier == FolioWindowLifecycle.tabbingIdentifier, "native tabs share identifier")
        check(!bridge.windowShouldClose(window), "unsaved cancellation keeps window")
        check(window.title == "Book", "confirmation does not navigate to Library")
        check(original.decisions == 0 && confirms == 1, "cancellation precedes original delegate")
        check(bridge.phase == .open, "cancellation permits later attempt")

        let sameBridge = FolioWindowLifecycle.install(on: window) { confirms += 1; return true }
        check(sameBridge === bridge, "SwiftUI redraw reuses the window-owned delegate")
        window.delegate?.windowDidResize?(Notification(name: NSWindow.didResizeNotification, object: window))
        check(original.resized == 1, "unintercepted native notifications reach original delegate")
        original.permitsClose = false
        check(!bridge.windowShouldClose(window), "original delegate refusal is respected")
        check(bridge.phase == .open, "original refusal permits a later attempt")

        original.permitsClose = true
        check(bridge.windowShouldClose(window), "approved window closes")
        check(bridge.phase == .closing, "approved close remains in progress until willClose")
        check(!bridge.windowShouldClose(window), "repeated callback cannot prompt twice")
        check(confirms == 3 && original.decisions == 2, "approval and forwarding happen once per attempt")
        window.close()
        check(bridge.phase == .closed && original.closed == 1, "native close is forwarded once")
        check(window.delegate === original, "original delegate restored after native close")
        bridge.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: window))
        check(original.closed == 1, "duplicate willClose is ignored")

        let reentrantWindow = makeWindow()
        var reentrantBridge: FolioWindowDelegate!
        var reentrantDecision: Bool?
        reentrantBridge = FolioWindowLifecycle.install(on: reentrantWindow) {
            reentrantDecision = reentrantBridge.windowShouldClose(reentrantWindow)
            return true
        }
        check(reentrantBridge.windowShouldClose(reentrantWindow), "outer confirmation succeeds")
        check(reentrantDecision == false, "nested confirmation is refused")
        reentrantWindow.close()

        // With no view or controller holding the proxy, the NSWindow retains it
        // until native close. Afterwards only an empty closed marker remains,
        // so late SwiftUI callbacks cannot reattach a fresh guard during teardown.
        let lifetimeWindow = makeWindow()
        weak var weakBridge: FolioWindowDelegate?
        weak var weakOriginal: OriginalWindowDelegate?
        autoreleasepool {
            let delegate = OriginalWindowDelegate()
            weakOriginal = delegate
            lifetimeWindow.delegate = delegate
            weakBridge = FolioWindowLifecycle.install(on: lifetimeWindow) { true }
            check(weakBridge != nil && weakOriginal != nil, "window owns proxy and original through view teardown")
            lifetimeWindow.close()
        }
        check(weakBridge?.phase == .closed && weakOriginal == nil, "native close releases original and retains only a closed marker")
        let lateBridge = FolioWindowLifecycle.install(on: lifetimeWindow) { fatalError("A closed window must not ask to close again") }
        check(lateBridge === weakBridge && lateBridge.phase == .closed, "late view callback reuses closed marker")
        check(lifetimeWindow.delegate == nil, "late callback does not replace delegate on a closed window")

        // Model the regression's three-to-two-to-one close order without showing
        // UI or making manual tab-group mutations during removal.
        var windows: [NSWindow] = []
        var delegates: [OriginalWindowDelegate] = []
        for _ in 0..<3 {
            let nativeWindow = makeWindow()
            let delegate = OriginalWindowDelegate()
            nativeWindow.delegate = delegate
            FolioWindowLifecycle.install(on: nativeWindow) { true }
            windows.append(nativeWindow)
            delegates.append(delegate)
        }
        for index in [1, 2, 0] {
            check(windows[index].delegate?.windowShouldClose?(windows[index]) == true, "tab close approved")
            windows[index].close()
            check(delegates[index].closed == 1, "tab close forwarded exactly once")
        }

        // Exercise the actual AppKit stack that crashed when the penultimate tab
        // was removed. Explicit insertion belongs only to this fixture setup;
        // production delegates never insert tabs while a window is closing.
        let library = makeWindow()
        library.title = "Library"
        let firstBook = makeWindow()
        firstBook.title = "First book"
        let secondBook = makeWindow()
        secondBook.title = "Second book"
        let tabWindows = [library, firstBook, secondBook]
        let tabDelegates = tabWindows.map { window -> OriginalWindowDelegate in
            let delegate = OriginalWindowDelegate()
            window.delegate = delegate
            FolioWindowLifecycle.install(on: window) { true }
            return delegate
        }
        library.addTabbedWindow(firstBook, ordered: .above)
        library.addTabbedWindow(secondBook, ordered: .above)
        check(library.tabbedWindows?.count == 3, "fixture creates a real three-window native tab group")
        firstBook.performClose(nil)
        check(tabDelegates[1].closed == 1, "native middle tab closes once")
        check(library.tabbedWindows?.count == 2, "middle tab is removed rather than renamed")
        check(firstBook.title == "First book" && library.title == "Library", "native close preserves scene titles")
        secondBook.performClose(nil)
        check(tabDelegates[2].closed == 1, "native penultimate tab closes once")
        check((library.tabbedWindows?.count ?? 1) == 1, "penultimate close leaves only the library")
        check(tabDelegates[0].closed == 0, "remaining library stays open")
        library.performClose(nil)
        check(tabDelegates[0].closed == 1, "last native tab closes normally")
        print("PASS: \(assertions) native window lifecycle checks (cancel, forwarding, reentrancy, ownership and real tab-group close ordering)")
    }
}
