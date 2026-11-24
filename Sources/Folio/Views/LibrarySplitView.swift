import AppKit
import SwiftUI

/// Own the library's split geometry in AppKit. SwiftUI's inspector/split child
/// controllers can repeatedly invalidate each other's min/max constraints when
/// the selected book changes on macOS 27. The three hosting controllers here
/// never derive constraints from their changing SwiftUI content.
struct LibrarySplitView: NSViewControllerRepresentable {
    @Binding var sidebarVisible: Bool
    @Binding var inspectorVisible: Bool
    let sidebar: AnyView
    let collection: AnyView
    let inspector: AnyView

    func makeNSViewController(context: Context) -> LibrarySplitController {
        LibrarySplitController()
    }

    func updateNSViewController(_ controller: LibrarySplitController, context: Context) {
        controller.onVisibilityChange = { sidebar, inspector in
            if sidebarVisible != sidebar { sidebarVisible = sidebar }
            if inspectorVisible != inspector { inspectorVisible = inspector }
        }
        controller.update(sidebar: sidebar, collection: collection, inspector: inspector,
                          environment: context.environment,
                          sidebarVisible: sidebarVisible, inspectorVisible: inspectorVisible)
    }

    static func dismantleNSViewController(_ controller: LibrarySplitController, coordinator: ()) {
        controller.invalidate()
    }
}

@MainActor
final class LibrarySplitController: NSSplitViewController {
    let sidebarHost = NSHostingController(rootView: AnyView(EmptyView()))
    let collectionHost = NSHostingController(rootView: AnyView(EmptyView()))
    let inspectorHost = NSHostingController(rootView: AnyView(EmptyView()))
    private(set) var sidebarItem: NSSplitViewItem!
    private(set) var collectionItem: NSSplitViewItem!
    private(set) var inspectorItem: NSSplitViewItem!
    private(set) var rememberedSidebarWidth: CGFloat = 255
    private(set) var rememberedInspectorWidth: CGFloat = 320
    private(set) var isInvalidated = false
    var onVisibilityChange: ((Bool, Bool) -> Void)?

    private var requestedSidebarVisible = true
    private var requestedInspectorVisible = true
    private var hasInitialGeometry = false
    private var geometryScheduled = false
    private var applyingGeometry = false
    private var resizeObserver: NSObjectProtocol?
    private var closeObserver: NSObjectProtocol?
    private weak var observedWindow: NSWindow?
    private var notificationGeneration = 0

    private func traceGeometry(_ phase: String) {
        guard ProcessInfo.processInfo.environment["FOLIO_SPLIT_DIAGNOSTICS"] == "1" else { return }
        let panes = splitView.arrangedSubviews
        print("SPLIT \(phase): bounds=\(splitView.bounds), panes=\(panes.map(\.frame)), remembered=\(rememberedSidebarWidth)/\(rememberedInspectorWidth), collapsed=\(sidebarItem.isCollapsed)/\(inspectorItem.isCollapsed)")
        if panes.count == 3 {
            print("SPLIT divider limits: 0=[\(splitView.minPossiblePositionOfDivider(at: 0)), \(splitView.maxPossiblePositionOfDivider(at: 0))], 1=[\(splitView.minPossiblePositionOfDivider(at: 1)), \(splitView.maxPossiblePositionOfDivider(at: 1))]")
        }
        if phase == "before positions" {
            print("SPLIT effective holding priorities: \((0..<panes.count).map { splitView.holdingPriorityForSubview(at: $0).rawValue }), arrangesAllSubviews=\(splitView.arrangesAllSubviews)")
            for (name, host) in [("sidebar", sidebarHost), ("collection", collectionHost), ("inspector", inspectorHost)] {
                print("SPLIT \(name) autoresizing: translates=\(host.view.translatesAutoresizingMaskIntoConstraints), mask=\(host.view.autoresizingMask.rawValue); horizontal constraints: \(host.view.constraintsAffectingLayout(for: .horizontal))")
            }
        }
    }

    init() { super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.identifier = NSUserInterfaceItemIdentifier("Folio.library.columns")
        for host in [sidebarHost, collectionHost, inspectorHost] {
            host.sizingOptions = []
        }
        sidebarHost.view.identifier = NSUserInterfaceItemIdentifier("Folio.library.sidebar")
        collectionHost.view.identifier = NSUserInterfaceItemIdentifier("Folio.library.collection")
        inspectorHost.view.identifier = NSUserInterfaceItemIdentifier("Folio.library.inspector")

        sidebarItem = NSSplitViewItem(sidebarWithViewController:
            LibraryPaneController(host: sidebarHost, initialWidth: rememberedSidebarWidth))
        sidebarItem.minimumThickness = 210
        sidebarItem.maximumThickness = 420
        sidebarItem.canCollapse = true
        sidebarItem.canCollapseFromWindowResize = false
        sidebarItem.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        // Keep pane holding priorities below AppKit's divider-drag priorities.
        sidebarItem.holdingPriority = NSLayoutConstraint.Priority(200)

        collectionItem = NSSplitViewItem(viewController:
            LibraryPaneController(host: collectionHost, initialWidth: 745))
        collectionItem.minimumThickness = 280
        collectionItem.canCollapse = false
        collectionItem.holdingPriority = NSLayoutConstraint.Priority(199)

        inspectorItem = NSSplitViewItem(inspectorWithViewController:
            LibraryPaneController(host: inspectorHost, initialWidth: rememberedInspectorWidth))
        inspectorItem.minimumThickness = 255
        inspectorItem.maximumThickness = 720
        inspectorItem.canCollapse = true
        inspectorItem.canCollapseFromWindowResize = false
        inspectorItem.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        inspectorItem.holdingPriority = NSLayoutConstraint.Priority(200)
        // Install once. Neither a book change nor a visibility toggle replaces
        // these controllers or their place in the split hierarchy.
        addSplitViewItem(sidebarItem)
        addSplitViewItem(collectionItem)
        addSplitViewItem(inspectorItem)
        resizeObserver = NotificationCenter.default.addObserver(
            forName: NSSplitView.didResizeSubviewsNotification, object: splitView, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.didResize() }
        }
    }

    func update(sidebar: AnyView, collection: AnyView, inspector: AnyView,
                environment: EnvironmentValues, sidebarVisible: Bool, inspectorVisible: Bool) {
        guard !isInvalidated else { return }
        _ = view
        sidebarHost.rootView = AnyView(sidebar.environment(\.self, environment))
        collectionHost.rootView = AnyView(collection.environment(\.self, environment))
        inspectorHost.rootView = AnyView(inspector.environment(\.self, environment))
        let visibilityChanged = requestedSidebarVisible != sidebarVisible || requestedInspectorVisible != inspectorVisible
        if visibilityChanged { rememberWidths() }
        requestedSidebarVisible = sidebarVisible
        requestedInspectorVisible = inspectorVisible
        if visibilityChanged || !hasInitialGeometry { scheduleGeometry() }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        observeWindow()
        if !hasInitialGeometry { scheduleGeometry() }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        // Schedule, never mutate constraints while AppKit is measuring a view.
        if !hasInitialGeometry, view.window != nil { scheduleGeometry() }
    }

    private func observeWindow() {
        guard !isInvalidated, let window = view.window, observedWindow !== window else { return }
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        observedWindow = window
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.invalidate() }
        }
    }

    private func scheduleGeometry() {
        guard !isInvalidated, !geometryScheduled else { return }
        geometryScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.geometryScheduled = false
            guard !self.isInvalidated, self.view.window != nil, self.splitView.bounds.width > 2 else { return }
            self.observeWindow()
            self.applyingGeometry = true
            self.sidebarItem.isCollapsed = !self.requestedSidebarVisible
            self.inspectorItem.isCollapsed = !self.requestedInspectorVisible
            self.view.layoutSubtreeIfNeeded()
            // AppKit may add decoration/material subviews alongside the panes.
            // Divider indices belong to arrangedSubviews, not all subviews.
            if self.splitView.arrangedSubviews.count == 3 {
                let panes = self.splitView.arrangedSubviews
                self.traceGeometry("before positions")
                if self.requestedSidebarVisible {
                    self.splitView.setPosition(self.rememberedSidebarWidth, ofDividerAt: 0)
                    self.traceGeometry("after sidebar setPosition")
                    self.view.layoutSubtreeIfNeeded()
                    self.traceGeometry("after sidebar layout")
                }
                if self.requestedInspectorVisible {
                    // The modern AppKit design may use a zero-width divider
                    // even when dividerThickness reports a traditional pixel.
                    let gap = max(0, panes[2].frame.minX - panes[1].frame.maxX)
                    self.splitView.setPosition(self.splitView.bounds.maxX - self.rememberedInspectorWidth - gap,
                                               ofDividerAt: 1)
                    self.traceGeometry("after inspector setPosition")
                }
            }
            self.view.layoutSubtreeIfNeeded()
            self.traceGeometry("after final layout")
            self.hasInitialGeometry = true
            self.applyingGeometry = false
            self.rememberWidths()
        }
    }

    private func rememberWidths() {
        guard hasInitialGeometry, !applyingGeometry, !isInvalidated else { return }
        let panes = splitView.arrangedSubviews
        guard panes.count == 3 else { return }
        // Store the split panes' widths, which are the coordinates setPosition
        // accepts. Hosting views may be inset inside AppKit's material wrappers.
        // Remembering the host width would subtract that inset on every restore.
        if !sidebarItem.isCollapsed, sidebarHost.view.frame.width >= 210 {
            rememberedSidebarWidth = panes[0].frame.width
        }
        if !inspectorItem.isCollapsed, inspectorHost.view.frame.width >= 255 {
            rememberedInspectorWidth = panes[2].frame.width
        }
    }

    private func didResize() {
        guard !isInvalidated, !applyingGeometry, !geometryScheduled, hasInitialGeometry else { return }
        rememberWidths()
        let sidebar = !sidebarItem.isCollapsed, inspector = !inspectorItem.isCollapsed
        guard sidebar != requestedSidebarVisible || inspector != requestedInspectorVisible else { return }
        requestedSidebarVisible = sidebar
        requestedInspectorVisible = inspector
        notificationGeneration += 1
        let generation = notificationGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isInvalidated, self.notificationGeneration == generation,
                  !self.geometryScheduled else { return }
            self.onVisibilityChange?(sidebar, inspector)
        }
    }

    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        notificationGeneration += 1
        onVisibilityChange = nil
        if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        resizeObserver = nil
        closeObserver = nil
        // Pending callbacks see isInvalidated. Do not remove/reinsert columns or
        // replace hosting roots while the parent window is being torn down.
    }

    deinit {
        if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
    }
}

/// Present a plain AppKit pane to NSSplitViewController so its sizing stays
/// independent of SwiftUI hosting. The outer view owns its geometry; the host
/// follows that frame without supplying split size constraints when its SwiftUI
/// contents change.
@MainActor
private final class LibraryPaneController: NSViewController {
    private let host: NSHostingController<AnyView>
    private let initialWidth: CGFloat

    init(host: NSHostingController<AnyView>, initialWidth: CGFloat) {
        self.host = host
        self.initialWidth = initialWidth
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let pane = NSView(frame: NSRect(x: 0, y: 0, width: initialWidth, height: 800))
        addChild(host)
        host.view.frame = pane.bounds
        host.view.autoresizingMask = [.width, .height]
        pane.addSubview(host.view)
        view = pane
    }
}
