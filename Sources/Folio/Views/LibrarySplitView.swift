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
    private var sidebarWidthConstraint: NSLayoutConstraint?
    private var inspectorWidthConstraint: NSLayoutConstraint?
    private var pendingSidebarWidth: CGFloat?
    private var pendingInspectorWidth: CGFloat?
    private var widthUpdateScheduled = false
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
        ) { [weak self] notification in
            MainActor.assumeIsolated { self?.didResize(notification) }
        }
    }

    func update(sidebar: AnyView, collection: AnyView, inspector: AnyView,
                environment: EnvironmentValues, sidebarVisible: Bool, inspectorVisible: Bool) {
        guard !isInvalidated else { return }
        _ = view
        sidebarHost.rootView = AnyView(sidebar.environment(\.self, environment))
        if #available(macOS 27, *) {
            // The surrounding scene already draws its toolbar and tab-bar
            // backing. Avoid a second opaque top scroll-edge mask inside the
            // hosted collection and inspector panes.
            collectionHost.rootView = AnyView(collection.environment(\.self, environment)
                .scrollEdgeEffectHidden(true, for: .top))
            inspectorHost.rootView = AnyView(inspector.environment(\.self, environment)
                .scrollEdgeEffectHidden(true, for: .top))
        } else {
            collectionHost.rootView = AnyView(collection.environment(\.self, environment))
            inspectorHost.rootView = AnyView(inspector.environment(\.self, environment))
        }
        let visibilityChanged = requestedSidebarVisible != sidebarVisible || requestedInspectorVisible != inspectorVisible
        if visibilityChanged { capturePaneWidths(dividerIndex: nil) }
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
            self.installWidthConstraints()
            self.sidebarWidthConstraint?.constant = self.rememberedSidebarWidth
            self.inspectorWidthConstraint?.constant = self.rememberedInspectorWidth
            self.sidebarWidthConstraint?.isActive = self.requestedSidebarVisible
            self.inspectorWidthConstraint?.isActive = self.requestedInspectorVisible
            self.pendingSidebarWidth = nil
            self.pendingInspectorWidth = nil
            self.sidebarItem.isCollapsed = !self.requestedSidebarVisible
            self.inspectorItem.isCollapsed = !self.requestedInspectorVisible
            self.view.layoutSubtreeIfNeeded()
            self.traceGeometry("after width preferences")
            self.hasInitialGeometry = true
            self.applyingGeometry = false
        }
    }

    private func installWidthConstraints() {
        guard sidebarWidthConstraint == nil else { return }
        let panes = splitView.arrangedSubviews
        guard panes.count == 3 else { return }
        let sidebar = panes[0].widthAnchor.constraint(equalToConstant: rememberedSidebarWidth)
        let inspector = panes[2].widthAnchor.constraint(equalToConstant: rememberedInspectorWidth)
        for constraint in [sidebar, inspector] {
            // Below native divider-drag priorities (490/510), but above the
            // split items' holding priorities. These preserve an explicit pane
            // width after the next Auto Layout pass without preventing a drag.
            constraint.priority = NSLayoutConstraint.Priority(450)
        }
        sidebar.identifier = "Folio.library.sidebar.preferredWidth"
        inspector.identifier = "Folio.library.inspector.preferredWidth"
        sidebarWidthConstraint = sidebar
        inspectorWidthConstraint = inspector
    }

    private func capturePaneWidths(dividerIndex: Int?) {
        guard hasInitialGeometry, !applyingGeometry, !isInvalidated else { return }
        let panes = splitView.arrangedSubviews
        guard panes.count == 3 else { return }
        // Frame changes notify synchronously during a native drag/setPosition.
        // Capture both sequential divider moves before the queued flush. An
        // intervening solver reset to the OLD constant must not erase a target.
        if dividerIndex == nil || dividerIndex == 0,
           !sidebarItem.isCollapsed, sidebarHost.view.frame.width >= 210,
           let constraint = sidebarWidthConstraint,
           constraint.isActive,
           abs(panes[0].frame.width - constraint.constant) > 0.5 {
            pendingSidebarWidth = panes[0].frame.width
            rememberedSidebarWidth = panes[0].frame.width
        }
        if dividerIndex == nil || dividerIndex == 1,
           !inspectorItem.isCollapsed, inspectorHost.view.frame.width >= 255,
           let constraint = inspectorWidthConstraint,
           constraint.isActive,
           abs(panes[2].frame.width - constraint.constant) > 0.5 {
            pendingInspectorWidth = panes[2].frame.width
            rememberedInspectorWidth = panes[2].frame.width
        }
        if pendingSidebarWidth != nil || pendingInspectorWidth != nil { scheduleWidthUpdate() }
    }

    private func scheduleWidthUpdate() {
        guard !isInvalidated, !widthUpdateScheduled else { return }
        widthUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.widthUpdateScheduled = false
            guard !self.isInvalidated, !self.geometryScheduled else { return }
            self.applyingGeometry = true
            if let width = self.pendingSidebarWidth { self.sidebarWidthConstraint?.constant = width }
            if let width = self.pendingInspectorWidth { self.inspectorWidthConstraint?.constant = width }
            self.pendingSidebarWidth = nil
            self.pendingInspectorWidth = nil
            self.sidebarWidthConstraint?.isActive = !self.sidebarItem.isCollapsed
            self.inspectorWidthConstraint?.isActive = !self.inspectorItem.isCollapsed
            self.view.layoutSubtreeIfNeeded()
            self.applyingGeometry = false
        }
    }

    private func didResize(_ notification: Notification) {
        guard !isInvalidated, !applyingGeometry, !geometryScheduled, hasInitialGeometry else { return }
        let dividerIndex = (notification.userInfo?["NSSplitViewDividerIndex"] as? NSNumber)?.intValue
        if ProcessInfo.processInfo.environment["FOLIO_SPLIT_DIAGNOSTICS"] == "1" {
            print("SPLIT resize notification: \(notification.userInfo ?? [:]), panes=\(splitView.arrangedSubviews.map(\.frame))")
        }
        capturePaneWidths(dividerIndex: dividerIndex)
        let sidebar = !sidebarItem.isCollapsed, inspector = !inspectorItem.isCollapsed
        guard sidebar != requestedSidebarVisible || inspector != requestedInspectorVisible else { return }
        requestedSidebarVisible = sidebar
        requestedInspectorVisible = inspector
        // Native collapse/expand also enables/disables width preferences, but
        // only after AppKit has left the resize/layout notification callback.
        scheduleWidthUpdate()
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
        pendingSidebarWidth = nil
        pendingInspectorWidth = nil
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
