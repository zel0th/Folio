import AppKit
import SwiftUI
import WebKit

private final class SplitFixtureWindow: NSWindow {
    // Hosted macOS runners can expose a 1024-point desktop. The controller must
    // still be tested at the requested wide/narrow sizes, independent of that
    // desktop's bounds. Only this synthetic fixture can extend offscreen.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

private struct SplitEnvironmentProbe: NSViewRepresentable {
    let observed: (String) -> Void
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) { observed(context.environment.locale.identifier) }
}

private struct SplitWebContent: NSViewRepresentable {
    let chapter: Int
    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        return WKWebView(frame: .zero, configuration: configuration)
    }
    func updateNSView(_ view: WKWebView, context: Context) {
        view.loadHTMLString("<html><body><h1>Chapter \(chapter)</h1>" + String(repeating: "<p>Native split layout fixture.</p>", count: 40) + "</body></html>", baseURL: nil)
    }
    static func dismantleNSView(_ view: WKWebView, coordinator: ()) { view.stopLoading() }
}

@main
@MainActor
enum LibrarySplitRegression {
    static var assertions = 0
    static var mainQueueTurns = 0
    static weak var diagnosticController: LibrarySplitController?
    static weak var diagnosticWindow: NSWindow?

    static func columnWidth(_ controller: LibrarySplitController, _ index: Int) -> CGFloat {
        let columns = controller.splitView.arrangedSubviews
        expect(columns.indices.contains(index), "native arranged column \(index) exists")
        return columns[index].frame.width
    }

    static func dumpGeometry(_ context: String) {
        guard let controller = diagnosticController, let window = diagnosticWindow else { return }
        let split = controller.splitView
        print("GEOMETRY \(context): mainQueueTurns=\(mainQueueTurns), runLoopMode=\(RunLoop.current.currentMode?.rawValue ?? "nil"), windowVisible=\(window.isVisible), attached=\(controller.view.window === window)")
        print("  splitItems=\(controller.splitViewItems.count), subviews=\(split.subviews.count), arrangedSubviews=\(split.arrangedSubviews.count)")
        print("  window=\(window.frame), content=\(String(describing: window.contentView?.frame)), controller=\(controller.view.frame), split=\(split.frame), bounds=\(split.bounds), divider=\(split.dividerThickness)")
        print("  screen=\(String(describing: window.screen?.frame)), visibleScreen=\(String(describing: window.screen?.visibleFrame))")
        print("  remembered sidebar=\(controller.rememberedSidebarWidth), inspector=\(controller.rememberedInspectorWidth), invalidated=\(controller.isInvalidated)")
        for index in 0..<max(0, split.arrangedSubviews.count - 1) {
            print("  divider[\(index)] minPossible=\(split.minPossiblePositionOfDivider(at: index)), maxPossible=\(split.maxPossiblePositionOfDivider(at: index))")
        }
        for (index, item) in controller.splitViewItems.enumerated() {
            let view = item.viewController.view
            print("  item[\(index)] collapsed=\(item.isCollapsed), min=\(item.minimumThickness), max=\(item.maximumThickness), frame=\(view.frame), ambiguous=\(view.hasAmbiguousLayout), hidden=\(view.isHidden)")
        }
        for (index, view) in split.subviews.enumerated() {
            print("  subview[\(index)] \(view.identifier?.rawValue ?? String(describing: type(of: view))) frame=\(view.frame), hidden=\(view.isHidden)")
        }
        for (index, view) in split.arrangedSubviews.enumerated() {
            print("  arranged[\(index)] frame=\(view.frame), hidden=\(view.isHidden)")
        }
    }

    static func expect(_ value: @autoclosure () -> Bool, _ label: String) {
        assertions += 1
        guard value() else {
            dumpGeometry("failure: " + label)
            fatalError("FAIL library split: \(label)")
        }
    }
    static func pump(_ seconds: TimeInterval = 0.05) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }
    static func settle(_ window: NSWindow, diagnosticLabel: String? = nil) {
        DispatchQueue.main.async { mainQueueTurns += 1 }
        if let diagnosticLabel { dumpGeometry(diagnosticLabel + " before first run-loop turn") }
        pump()
        if let diagnosticLabel { dumpGeometry(diagnosticLabel + " after first run-loop turn") }
        window.contentView?.layoutSubtreeIfNeeded()
        pump()
        if let diagnosticLabel { dumpGeometry(diagnosticLabel + " after explicit layout and second run-loop turn") }
    }

    static func main() {
        setbuf(stdout, nil)
        // A recursive AppKit/SwiftUI layout can block the main thread. Fail
        // from another queue instead of relying on the workflow-wide timeout.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 45) {
            fputs("FAIL library split: 45-second watchdog expired\n", stderr)
            exit(2)
        }
        NSApplication.shared.setActivationPolicy(.accessory)
        let controller = LibrarySplitController()
        let window = SplitFixtureWindow(contentRect: NSRect(x: 80, y: 80, width: 1320, height: 840),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentMinSize = NSSize(width: 1000, height: 660)
        window.contentViewController = controller
        // Installing a content controller can adopt its initial fitting size.
        // Apply the fixture's requested size after that installation, as the
        // real SwiftUI WindowGroup does when it applies defaultSize.
        window.setContentSize(NSSize(width: 1320, height: 840))
        window.orderFrontRegardless()
        diagnosticController = controller
        diagnosticWindow = window
        dumpGeometry("window shown before first content update")
        defer { controller.invalidate(); window.close() }

        var localeSeen = ""
        var visibilityEvents: [(Bool, Bool)] = []
        controller.onVisibilityChange = { visibilityEvents.append(($0, $1)) }
        var environment = EnvironmentValues()
        environment.locale = Locale(identifier: "de_DE")

        func update(_ index: Int, sidebar: Bool = true, inspector: Bool = true) {
            let sidebarView = AnyView(VStack(spacing: 0) {
                List(0..<30, id: \.self) { Text("Author \($0)") }
                Divider()
                Text("Library folder").padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .windowBackgroundColor))
            })
            let content: AnyView
            switch index % 3 {
            case 0:
                content = AnyView(ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 145, maximum: 205))]) {
                        ForEach(0..<20, id: \.self) { value in
                            VStack { Rectangle().fill(Color.orange).aspectRatio(0.68, contentMode: .fit); Text("Book \(value)") }
                        }
                    }.padding(24)
                })
            case 1:
                content = AnyView(SplitWebContent(chapter: index))
            default:
                content = AnyView(ContentUnavailableView("No books", systemImage: "books.vertical"))
            }
            let inspectorView = AnyView(ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Rectangle().fill(Color.orange).aspectRatio(index % 2 == 0 ? 0.68 : 1.2, contentMode: .fit)
                    Text("Title \(index)").font(.title)
                    Text(String(repeating: "Long book description. ", count: index % 2 == 0 ? 5 : 250))
                    SplitEnvironmentProbe { localeSeen = $0 }.frame(height: 1)
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            })
            controller.update(sidebar: sidebarView, collection: content, inspector: inspectorView,
                              environment: environment, sidebarVisible: sidebar, inspectorVisible: inspector)
        }

        update(0)
        settle(window, diagnosticLabel: "initial visible columns")
        let originalItems = controller.splitViewItems.map(ObjectIdentifier.init)
        let originalHosts = controller.children.map(ObjectIdentifier.init)
        expect(originalItems.count == 3 && originalHosts.count == 3, "three stable native columns")
        expect(controller.sidebarHost.sizingOptions.isEmpty && controller.collectionHost.sizingOptions.isEmpty && controller.inspectorHost.sizingOptions.isEmpty,
               "hosting roots never generate content-derived min/max constraints")
        if #available(macOS 27, *) {
            expect([controller.sidebarHost, controller.collectionHost, controller.inspectorHost].allSatisfy { $0.safeAreaRegions.isEmpty },
                   "nested panes leave toolbar and tab safe areas to the outer scene")
        }
        expect(localeSeen == "de_DE", "environment reaches nested representables across hosting roots")
        expect(abs(controller.splitView.bounds.width - 1320) < 2, "fixture preserves requested 1320-point content width")
        // A native sidebar may wrap its hosting view in an inset material view.
        // Divider positions and user-resized widths belong to arranged columns,
        // not the potentially inset NSHostingView inside those columns.
        let initialSidebarWidth = columnWidth(controller, 0)
        let initialInspectorWidth = columnWidth(controller, 2)
        if abs(initialSidebarWidth - 255) >= 2 || abs(initialInspectorWidth - 320) >= 2 {
            // Keep the original failing measurements. A direct public-API drag
            // provides evidence about constraint negotiation, but must never
            // make an incorrect initial layout pass its assertions.
            print("INITIAL SIZE FAILURE: sidebar=\(initialSidebarWidth) expected 255, inspector=\(initialInspectorWidth) expected 320; probing manual drag")
            controller.splitView.setPosition(302, ofDividerAt: 0)
            dumpGeometry("immediately after direct sidebar drag to 302")
            let panes = controller.splitView.arrangedSubviews
            let gap = max(0, panes[2].frame.minX - panes[1].frame.maxX)
            controller.splitView.setPosition(controller.splitView.bounds.maxX - 410 - gap, ofDividerAt: 1)
            dumpGeometry("immediately after direct inspector drag to 410")
            settle(window, diagnosticLabel: "manual drag after initial-size failure")
        }
        expect(abs(initialSidebarWidth - 255) < 2, "initial sidebar column width (expected 255, actual \(initialSidebarWidth))")
        expect(abs(initialInspectorWidth - 320) < 2, "initial inspector column width (expected 320, actual \(initialInspectorWidth))")

        // SwiftUI may first create this bridge while either column is hidden.
        // Verify those initial bindings before testing normal visible updates.
        let hiddenController = LibrarySplitController()
        let hiddenWindow = SplitFixtureWindow(contentRect: NSRect(x: 100, y: 100, width: 1200, height: 760),
                                    styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        hiddenWindow.isReleasedWhenClosed = false
        hiddenWindow.tabbingMode = .disallowed
        hiddenController.update(sidebar: AnyView(Text("Authors")), collection: AnyView(Text("Books")),
                                inspector: AnyView(Text("Details")), environment: environment,
                                sidebarVisible: false, inspectorVisible: false)
        hiddenWindow.contentViewController = hiddenController
        hiddenWindow.setContentSize(NSSize(width: 1200, height: 760))
        hiddenWindow.orderFrontRegardless()
        diagnosticController = hiddenController
        diagnosticWindow = hiddenWindow
        settle(hiddenWindow, diagnosticLabel: "initial hidden columns")
        expect(hiddenController.sidebarItem.isCollapsed && hiddenController.inspectorItem.isCollapsed,
               "initial hidden bindings collapse both columns")
        expect(abs(columnWidth(hiddenController, 1) - hiddenController.splitView.bounds.width) <= 2,
               "collection uses available width with both columns initially hidden")
        hiddenController.update(sidebar: AnyView(Text("Authors")), collection: AnyView(Text("Books")),
                                inspector: AnyView(Text("Details")), environment: environment,
                                sidebarVisible: true, inspectorVisible: true)
        settle(hiddenWindow)
        expect(!hiddenController.sidebarItem.isCollapsed && !hiddenController.inspectorItem.isCollapsed,
               "initially hidden columns can be restored")
        expect(abs(columnWidth(hiddenController, 0) - 255) < 2
               && abs(columnWidth(hiddenController, 2) - 320) < 2,
               "initially hidden columns restore their default widths")
        hiddenController.invalidate()
        hiddenWindow.close()
        diagnosticController = controller
        diagnosticWindow = window

        // Simulate native divider changes. Content replacement must not restore
        // default widths or rebuild the view controllers.
        let columns = controller.splitView.arrangedSubviews
        let inspectorDividerGap = max(0, columns[2].frame.minX - columns[1].frame.maxX)
        controller.splitView.setPosition(302, ofDividerAt: 0)
        controller.splitView.setPosition(controller.splitView.bounds.maxX - 410 - inspectorDividerGap, ofDividerAt: 1)
        settle(window)
        let chosenSidebarWidth = columnWidth(controller, 0)
        let chosenInspectorWidth = columnWidth(controller, 2)
        expect(abs(chosenSidebarWidth - 302) < 2 && abs(chosenInspectorWidth - 410) < 2, "native dividers accept user widths")
        for index in 1...18 {
            update(index)
            settle(window)
            expect(controller.splitViewItems.map(ObjectIdentifier.init) == originalItems, "content update preserves native split items")
            expect(controller.children.map(ObjectIdentifier.init) == originalHosts, "content update preserves hosting controllers")
            expect(abs(columnWidth(controller, 0) - chosenSidebarWidth) < 2, "content does not resize sidebar")
            expect(abs(columnWidth(controller, 2) - chosenInspectorWidth) < 2, "content does not resize inspector")
        }

        update(20, inspector: false)
        settle(window)
        expect(controller.inspectorItem.isCollapsed, "inspector hides without removing a controller")
        update(21)
        settle(window)
        expect(!controller.inspectorItem.isCollapsed && abs(columnWidth(controller, 2) - chosenInspectorWidth) < 2,
               "inspector restores the user width")
        update(22, sidebar: false)
        settle(window)
        expect(controller.sidebarItem.isCollapsed, "sidebar hides without removing a controller")
        update(23)
        settle(window)
        expect(!controller.sidebarItem.isCollapsed && abs(columnWidth(controller, 0) - chosenSidebarWidth) < 2,
               "sidebar restores the user width")

        for index in 0..<12 {
            window.setContentSize(NSSize(width: index % 2 == 0 ? 1000 : 1480, height: index % 2 == 0 ? 660 : 900))
            environment.locale = Locale(identifier: index % 2 == 0 ? "fr_FR" : "es_ES")
            update(index, sidebar: index % 3 != 0, inspector: index % 4 != 0)
            settle(window)
            expect(controller.collectionHost.view.frame.width >= 279, "resizing preserves a usable collection width")
            expect(controller.splitViewItems.map(ObjectIdentifier.init) == originalItems, "resize and collapse retain column identities")
        }

        let eventsBeforeRapidUpdates = visibilityEvents.count
        update(24, sidebar: false, inspector: false)
        update(25, sidebar: true, inspector: false)
        update(26, sidebar: false, inspector: true)
        update(27, sidebar: true, inspector: true)
        settle(window)
        expect(!controller.sidebarItem.isCollapsed && !controller.inspectorItem.isCollapsed,
               "rapid visibility changes apply the latest requested state")
        expect(visibilityEvents.count == eventsBeforeRapidUpdates,
               "programmatic visibility changes do not echo stale owner callbacks")

        // A native collapse (menu or divider) is reflected to the SwiftUI owner
        // asynchronously, outside the AppKit layout callback.
        update(30)
        settle(window)
        let widthBeforeNativeCollapse = columnWidth(controller, 2)
        let eventsBeforeNativeCollapse = visibilityEvents.count
        controller.inspectorItem.isCollapsed = true
        expect(visibilityEvents.count == eventsBeforeNativeCollapse,
               "native collapse does not mutate the owner synchronously during layout")
        settle(window)
        expect(visibilityEvents.last?.1 == false, "native collapse updates the owner binding")

        // Expanding from the native divider/menu may first give the pane its
        // minimum width. That intermediate layout must not replace the user's
        // saved width before the preference constraint is re-enabled.
        let eventsBeforeNativeExpand = visibilityEvents.count
        controller.inspectorItem.isCollapsed = false
        expect(visibilityEvents.count == eventsBeforeNativeExpand,
               "native expansion does not mutate the owner synchronously during layout")
        settle(window)
        expect(!controller.inspectorItem.isCollapsed
               && visibilityEvents.count > eventsBeforeNativeExpand && visibilityEvents.last?.1 == true,
               "native expansion updates the owner binding to visible")
        expect(abs(columnWidth(controller, 2) - widthBeforeNativeCollapse) < 2,
               "native expansion restores the user's inspector width")
        expect(controller.splitViewItems.map(ObjectIdentifier.init) == originalItems
               && controller.children.map(ObjectIdentifier.init) == originalHosts,
               "native collapse and expansion preserve pane and controller identities")

        // A queued visibility update must not mutate layout after the window is
        // closing, even if SwiftUI delivers a final representable update.
        update(31, sidebar: false, inspector: false)
        window.close()
        pump()
        expect(controller.isInvalidated, "window close invalidates pending layout work")
        let eventsBeforeLateUpdate = visibilityEvents.count
        update(32)
        pump()
        expect(controller.splitViewItems.map(ObjectIdentifier.init) == originalItems, "late update does not reinsert closing columns")
        expect(visibilityEvents.count == eventsBeforeLateUpdate, "late update cannot notify a closing owner")
        print("PASS: \(assertions) native library split checks (stable hosting, environment, book/WebKit swaps, divider persistence, resize, collapse and close)")
    }
}
