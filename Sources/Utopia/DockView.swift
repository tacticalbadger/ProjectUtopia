import AppKit
// The layout tree is a module of its own; this makes it known to the whole app.
@_exported import UtopiaDock

extension NSPasteboard.PasteboardType {
    static let utopiaPane = NSPasteboard.PasteboardType("app.utopia.pane")
}

// MARK: - Splitter

/// Lays views out in a row or a column, sized by fractions, with draggable dividers.
final class SplitView: FlippedView {
    let vertical: Bool
    private(set) var fractions: [Double]
    private let panes: [NSView]
    private var handles: [DividerHandle] = []
    var onChange: (([Double]) -> Void)?
    /// A drag that began with ⌥ held, on the divider with this index. The dock
    /// carries it out, because it may regroup the panes and replace this view.
    var onIndividualDrag: ((Int, NSEvent) -> Void)?
    var minimum: CGFloat = CGFloat(DockLayout.minimumPane)

    init(vertical: Bool, views: [NSView], fractions: [Double]) {
        self.vertical = vertical
        self.panes = views
        let even = Array(repeating: 1.0 / Double(max(views.count, 1)), count: views.count)
        self.fractions = fractions.count == views.count ? fractions : even
        super.init(frame: .zero)
        views.forEach(addSubview)
        for i in 0..<max(views.count - 1, 0) {
            let h = DividerHandle(split: self, index: i)
            handles.append(h)
            addSubview(h)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private var length: CGFloat { vertical ? bounds.height : bounds.width }

    override func layout() {
        super.layout()
        arrange()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        arrange()
    }

    private func arrange() {
        guard !panes.isEmpty else { return }
        // The same arithmetic the layout's own rules use, so that what is
        // drawn and what a drag decides cannot disagree.
        let sizes = DockLayout.sizes(length: Double(length), fractions: fractions)
        var position: CGFloat = 0
        for (i, pane) in panes.enumerated() {
            let size = CGFloat(sizes[i])
            pane.frame = vertical
                ? NSRect(x: 0, y: position, width: bounds.width, height: size)
                : NSRect(x: position, y: 0, width: size, height: bounds.height)
            position += size
            if i < handles.count {
                handles[i].frame = vertical
                    ? NSRect(x: 0, y: position - 3, width: bounds.width, height: 7)
                    : NSRect(x: position - 3, y: 0, width: 7, height: bounds.height)
                position += 1
            }
        }
    }

    /// Shows fractions that a rule of the layout changed.
    func setFractions(_ new: [Double]) {
        guard new.count == panes.count, new != fractions else { return }
        fractions = new
        arrange()
    }

    fileprivate func drag(divider i: Int, from event: NSEvent) {
        guard let window, length > 0 else { return }
        let start = convert(event.locationInWindow, from: nil)
        let total = fractions.reduce(0, +)
        let initial = fractions.map { $0 / (total > 0 ? total : 1) }
        let pair = initial[i] + initial[i + 1]
        let floor = min(Double(minimum / length), pair / 2)
        while let e = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if e.type == .leftMouseUp { break }
            let now = convert(e.locationInWindow, from: nil)
            let delta = Double(((vertical ? now.y : now.x) - (vertical ? start.y : start.x)) / length)
            let first = min(max(initial[i] + delta, floor), pair - floor)
            var next = initial
            next[i] = first
            next[i + 1] = pair - first
            fractions = next
            arrange()
            displayIfNeeded()
        }
        onChange?(fractions)
    }
}

private final class DividerHandle: NSView {
    fileprivate unowned let split: SplitView
    fileprivate let index: Int
    /// The part of the line a drag with ⌥ would move by itself, drawn in the
    /// accent colour while ⌥ is held with the pointer here.
    private var highlight: NSRect? {
        didSet { if highlight != oldValue { needsDisplay = true } }
    }
    private var tracking: NSTrackingArea?
    private var flagsMonitor: Any?

    init(split: SplitView, index: Int) {
        self.split = split
        self.index = index
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        T[.border].setFill()
        let line = split.vertical
            ? NSRect(x: 0, y: bounds.midY - 0.5, width: bounds.width, height: 1)
            : NSRect(x: bounds.midX - 0.5, y: 0, width: 1, height: bounds.height)
        line.fill()
        if let highlight {
            T[.accent].setFill()
            highlight.fill()
        }
    }

    // MARK: The stretch a drag with ⌥ would move

    private var dock: DockView? {
        var view = superview
        while let current = view {
            if let dock = current as? DockView { return dock }
            view = current.superview
        }
        return nil
    }

    /// Shows the stretch a drag with ⌥ at a point of the dock would move, or
    /// with nil stops showing one.
    fileprivate func showStretch(at point: NSPoint?) {
        guard let point, let dock, let rect = dock.stretchRect(at: point) else {
            highlight = nil
            return
        }
        highlight = convert(rect, from: dock).intersection(bounds)
    }

    private func pointerMoved(option: Bool) {
        guard option, let window, let dock else {
            showStretch(at: nil)
            return
        }
        showStretch(at: dock.convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        // The keyboard's events go to whatever has the keyboard, so ⌥ going
        // down or up while the pointer rests here is watched for separately.
        if flagsMonitor == nil {
            flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                self?.pointerMoved(option: event.modifierFlags.contains(.option))
                return event
            }
        }
        pointerMoved(option: event.modifierFlags.contains(.option))
    }

    override func mouseMoved(with event: NSEvent) {
        pointerMoved(option: event.modifierFlags.contains(.option))
    }

    override func mouseExited(with event: NSEvent) {
        stopWatching()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { stopWatching() }
        super.viewWillMove(toWindow: newWindow)
    }

    private func stopWatching() {
        if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
        flagsMonitor = nil
        showStretch(at: nil)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: split.vertical ? .resizeUpDown : .resizeLeftRight)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.option), let individual = split.onIndividualDrag {
            individual(index, event)
        } else {
            split.drag(divider: index, from: event)
        }
    }
}

// MARK: - Dock host

/// What the dock asks of the workspace that owns its panes.
protocol DockHost: AnyObject {
    func paneView(for ref: PaneRef) -> NSView
    func paneTitle(for ref: PaneRef) -> String
    func paneIsDirty(_ ref: PaneRef) -> Bool
    /// A picture of the pane's own for its tab, in place of the symbol for its kind.
    func paneIcon(_ ref: PaneRef) -> NSImage?
    func paneDidShow(_ ref: PaneRef)
    func focusPane(_ ref: PaneRef)
    func requestClose(_ refs: [PaneRef])
    func dockChanged()
    func addTabMenuItems(for ref: PaneRef, to menu: NSMenu)
    /// Adds what extensions offer to open, to a menu that was opened in a group.
    func addExtensionItems(to menu: NSMenu, dock: DockView, group: DockNode)
    /// A pane drag is starting: every dock of the workspace shows where it could land.
    func beginPaneDrag()
    /// The drag ended at a point on screen; `dropped` says whether a dock took the pane.
    func endPaneDrag(_ ref: PaneRef, from source: DockView, at screenPoint: NSPoint, dropped: Bool)
    /// A pane was dropped into a different dock from the one it came from.
    func paneMoved(from source: DockView, to target: DockView)
    func moveToNewWindow(_ ref: PaneRef)
}

/// The pane being dragged, while a drag is under way.
enum DockDrag {
    static var ref: PaneRef?
    static var sourceGroupID: String?
    static var source: TabButton?
    static weak var dock: DockView?
    static var dropped = false
}

// MARK: - Dock view

final class DockView: FlippedView {
    enum DropTarget {
        case center(String)
        case tab(String, Int)
        case groupEdge(String, DockEdge)
        case rootEdge(DockEdge)
    }

    let model: DockLayout
    weak var host: DockHost?
    private var rootView: NSView?
    private(set) var groupViews: [String: DockGroupView] = [:]
    /// The view of each split, by its node's id.
    private(set) var splitViews: [String: SplitView] = [:]
    private var overlay: DockDropOverlay?
    var activeGroupID: String?

    init(model: DockLayout) {
        self.model = model
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        T[.bg].setFill()
        bounds.intersection(dirtyRect).fill()
    }

    // MARK: Building

    /// Rebuilds the views from the layout tree. Pane views themselves are
    /// kept by the host and simply moved to their new place.
    func rebuild() {
        rootView?.removeFromSuperview()
        groupViews = [:]
        splitViews = [:]
        let view = build(model.root)
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        if let overlay {
            addSubview(view, positioned: .below, relativeTo: overlay)
        } else {
            addSubview(view)
        }
        rootView = view
        groupViews.values.forEach { $0.showActive() }
        if activeGroupID == nil || groupViews[activeGroupID!] == nil {
            activeGroupID = model.editorHome().id
        }
    }

    private func build(_ node: DockNode) -> NSView {
        guard node.isSplit else {
            let view = DockGroupView(node: node, dock: self)
            groupViews[node.id] = view
            return view
        }
        let split = SplitView(vertical: node.vertical, views: node.children.map(build), fractions: node.fractions)
        splitViews[node.id] = split
        split.onChange = { [weak self, weak node] fractions in
            node?.fractions = fractions
            self?.host?.dockChanged()
        }
        split.onIndividualDrag = { [weak self, weak node] index, event in
            guard let self, let node else { return }
            self.individualDrag(of: DockLine(splitID: node.id, index: index), from: event)
        }
        return split
    }

    // MARK: Resizing one pane at a time

    /// The line whose handle is at a point of the dock.
    func line(at point: NSPoint) -> DockLine? {
        guard let handle = rootView?.hitTest(point) as? DividerHandle,
              let id = splitViews.first(where: { $0.value === handle.split })?.key else { return nil }
        return DockLine(splitID: id, index: handle.index)
    }

    /// The stretch of a line that a drag with ⌥ at a point of the dock would
    /// move by itself, as a bar three points thick over the line. Nil away
    /// from a line.
    func stretchRect(at point: NSPoint) -> NSRect? {
        let size = bounds.size
        guard let line = line(at: point), let split = model.node(id: line.splitID),
              let stretch = model.stretch(of: line, at: point, in: size),
              let at = model.position(of: line, in: size) else { return nil }
        let length = stretch.to - stretch.from
        return split.vertical
            ? NSRect(x: stretch.from, y: at - 1, width: length, height: 3)
            : NSRect(x: at - 1, y: stretch.from, width: 3, height: length)
    }

    /// Shows that stretch on its line, as holding ⌥ with the pointer there does.
    func showStretch(at point: NSPoint) {
        (rootView?.hitTest(point) as? DividerHandle)?.showStretch(at: point)
    }

    /// A drag with ⌥ held. Only the panes that touch the stretch of the line
    /// under the pointer change size: the stretch is made a line of its own,
    /// and the panes beyond it keep their sizes.
    func individualDrag(of line: DockLine, from event: NSEvent) {
        guard let window, let split = model.node(id: line.splitID) else { return }
        let size = bounds.size
        let vertical = split.vertical
        let start = convert(event.locationInWindow, from: nil)
        guard let stretch = model.stretch(of: line, at: start, in: size) else { return }
        var own: DockLine?
        var origin = 0.0
        // The views the drag began in, once regrouping has replaced them.
        var outgoing: NSView?
        while let e = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if e.type == .leftMouseUp { break }
            let now = convert(e.locationInWindow, from: nil)
            let moved = Double(vertical ? now.y - start.y : now.x - start.x)
            if own == nil {
                // Nothing is regrouped by a click, only by a drag that has begun.
                guard abs(moved) >= 2 else { continue }
                let line = model.isolate(stretch, in: size)
                if stretch.band != nil { outgoing = rebuildDuringDrag() }
                guard let at = model.position(of: line, in: size) else { break }
                own = line
                origin = at
            }
            guard let own, let target = model.settle(own, at: origin + moved, in: size) else { continue }
            model.move(own, to: target, in: size)
            for (id, view) in splitViews {
                if let node = model.node(id: id) { view.setFractions(node.fractions) }
            }
            displayIfNeeded()
        }
        if own != nil { host?.dockChanged() }
        // The handle and split that received the press are still running
        // further up. Their views are kept for the whole drag, and let go
        // only when the press has been dealt with: work queued for the main
        // thread runs while a drag waits for the mouse, so queueing this any
        // earlier would let them go in the middle of it.
        if let outgoing { DispatchQueue.main.async { withExtendedLifetime(outgoing) {} } }
    }

    /// Rebuilds the views while the mouse is still down on one of them, and
    /// returns the old ones for the drag to keep until it is over. The
    /// keyboard stays with whatever had it.
    private func rebuildDuringDrag() -> NSView? {
        let outgoing = rootView
        let focused = window?.firstResponder as? NSView
        rebuild()
        if let focused, let window, focused.window === window, window.firstResponder !== focused {
            window.makeFirstResponder(focused)
        }
        return outgoing
    }

    func refreshTabs() {
        groupViews.values.forEach { $0.tabBar.refresh() }
    }

    func applyTheme() {
        needsDisplay = true
        func redraw(_ v: NSView) {
            v.needsDisplay = true
            v.subviews.forEach(redraw)
        }
        if let rootView { redraw(rootView) }
        groupViews.values.forEach { $0.applyTheme() }
    }

    // MARK: Panes

    var activeGroup: DockNode? {
        if let id = activeGroupID, let g = model.group(id: id) { return g }
        return model.groups.first
    }

    var activePane: PaneRef? { activeGroup?.activeTab }

    /// Brings a pane that is already in the layout to the front.
    func activate(_ ref: PaneRef, focus: Bool = true) {
        guard let group = model.group(containing: ref), let i = group.tabs.firstIndex(of: ref) else { return }
        let changed = group.active != i
        group.active = i
        activeGroupID = group.id
        if let view = groupViews[group.id] {
            if changed || view.shownRef != ref { view.showActive() } else { view.tabBar.refresh() }
        }
        groupViews.values.forEach { $0.tabBar.needsDisplay = true }
        if focus { host?.focusPane(ref) }
        if changed { host?.dockChanged() }
    }

    /// Adds a pane to a group (the active one by default) and shows it.
    func open(_ ref: PaneRef, in group: DockNode? = nil, focus: Bool = true) {
        if model.contains(ref) {
            activate(ref, focus: focus)
            return
        }
        let target = group ?? activeGroup ?? model.editorHome()
        model.add(ref, to: target)
        activeGroupID = target.id
        if let view = groupViews[target.id] {
            view.tabBar.rebuild()
            view.showActive()
        } else {
            rebuild()
        }
        if focus { host?.focusPane(ref) }
        host?.dockChanged()
    }

    /// Opens a pane in a new group to the right of another.
    func openBeside(_ ref: PaneRef, _ group: DockNode, focus: Bool) {
        model.split(groupID: group.id, edge: .right, with: ref)
        if focus { activeGroupID = model.group(containing: ref)?.id }
        rebuild()
        if focus { host?.focusPane(ref) }
        host?.dockChanged()
    }

    /// Removes a pane from the layout. The host disposes of the pane itself.
    func remove(_ ref: PaneRef) {
        guard model.contains(ref) else { return }
        model.remove(ref)
        rebuild()
        host?.dockChanged()
        if let next = activePane { host?.focusPane(next) }
    }

    /// Moves the active pane into a new group beside its current one.
    func splitActive(_ edge: DockEdge) {
        guard let group = activeGroup, let ref = group.activeTab, group.tabs.count > 1 else { return }
        model.split(groupID: group.id, edge: edge, with: ref)
        activeGroupID = model.group(containing: ref)?.id
        rebuild()
        host?.dockChanged()
        host?.focusPane(ref)
    }

    func cycleTab(_ delta: Int) {
        guard let group = activeGroup, group.tabs.count > 1 else { return }
        let next = (group.active + delta + group.tabs.count) % group.tabs.count
        activate(group.tabs[next])
    }

    func closeGroup(_ node: DockNode) {
        guard node.tabs.isEmpty else { return }
        node.isEditorHome = false
        model.tidy()
        rebuild()
        host?.dockChanged()
    }

    /// Notes which group the user is working in, from a click inside it.
    func noteClick(in view: NSView?) {
        var v = view
        while let current = v {
            if let group = current as? DockGroupView {
                if activeGroupID != group.node.id {
                    activeGroupID = group.node.id
                    groupViews.values.forEach { $0.tabBar.needsDisplay = true }
                }
                return
            }
            v = current.superview
        }
    }

    // MARK: Drag and drop

    func beginDrag() {
        guard overlay == nil else { return }
        let o = DockDropOverlay(dock: self)
        o.frame = bounds
        o.autoresizingMask = [.width, .height]
        addSubview(o)
        overlay = o
    }

    func endDrag() {
        overlay?.removeFromSuperview()
        overlay = nil
    }

    func dropTarget(at p: NSPoint) -> (DropTarget, NSRect)? {
        guard DockDrag.ref != nil else { return nil }
        let b = bounds
        let all = model.groups
        // Docking the only pane of this dock against its own edge would change nothing.
        let lonePane = DockDrag.dock === self && all.count == 1 && all[0].tabs.count == 1
        let band: CGFloat = 16
        if !lonePane {
            let share: CGFloat = 0.24
            if p.x < band { return (.rootEdge(.left), NSRect(x: 0, y: 0, width: b.width * share, height: b.height)) }
            if p.x > b.width - band {
                return (.rootEdge(.right), NSRect(x: b.width * (1 - share), y: 0, width: b.width * share, height: b.height))
            }
            if p.y > b.height - band {
                return (.rootEdge(.bottom), NSRect(x: 0, y: b.height * (1 - share), width: b.width, height: b.height * share))
            }
            if p.y < 5 { return (.rootEdge(.top), NSRect(x: 0, y: 0, width: b.width, height: b.height * share)) }
        }
        for (id, view) in groupViews {
            let f = view.convert(view.bounds, to: self)
            guard f.contains(p) else { continue }
            let node = view.node
            let fromHere = node.id == DockDrag.sourceGroupID
            let onlyTab = fromHere && node.tabs.count == 1
            let bar = view.tabBar.convert(view.tabBar.bounds, to: self)
            if bar.contains(p) {
                if onlyTab { return nil }
                let index = view.tabBar.insertionIndex(at: view.tabBar.convert(p, from: self))
                let x = view.tabBar.insertionX(for: index)
                return (.tab(id, index), NSRect(x: bar.minX + x - 1.5, y: bar.minY + 3, width: 3, height: bar.height - 6))
            }
            let rx = (p.x - f.minX) / max(f.width, 1)
            let ry = (p.y - f.minY) / max(f.height, 1)
            let edges: [(DockEdge, CGFloat)] = [(.left, rx), (.right, 1 - rx), (.top, ry), (.bottom, 1 - ry)]
            if let nearest = edges.min(by: { $0.1 < $1.1 }), nearest.1 < 0.26 {
                if onlyTab { return nil }
                var r = f
                switch nearest.0 {
                case .left: r.size.width = f.width / 2
                case .right: r.origin.x = f.midX; r.size.width = f.width / 2
                case .top: r.size.height = f.height / 2
                case .bottom: r.origin.y = f.midY; r.size.height = f.height / 2
                }
                return (.groupEdge(id, nearest.0), r)
            }
            return fromHere ? nil : (.center(id), f)
        }
        return nil
    }

    func performDrop(_ target: DropTarget) {
        guard let ref = DockDrag.ref else { return }
        // A pane arriving from another window leaves that window's layout first.
        let source = DockDrag.dock
        if let source, source !== self, source.model.contains(ref) {
            source.model.remove(ref)
            source.rebuild()
        }
        DockDrag.dropped = true
        defer {
            if let source, source !== self { host?.paneMoved(from: source, to: self) }
        }
        switch target {
        case .center(let id): model.move(ref, toGroup: id)
        case .tab(let id, let index): model.move(ref, toGroup: id, at: index)
        case .groupEdge(let id, let edge): model.split(groupID: id, edge: edge, with: ref)
        case .rootEdge(let edge): model.dockAtRoot(edge: edge, with: ref)
        }
        model.tidy()
        activeGroupID = model.group(containing: ref)?.id
        rebuild()
        host?.dockChanged()
        host?.focusPane(ref)
    }
}

// MARK: - Drop overlay

/// Sits over the whole dock while a pane is dragged, showing where it would land.
final class DockDropOverlay: FlippedView {
    private unowned let dock: DockView
    private var target: DockView.DropTarget?
    private var highlight: NSRect? { didSet { needsDisplay = true } }

    init(dock: DockView) {
        self.dock = dock
        super.init(frame: .zero)
        registerForDraggedTypes([.utopiaPane])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let highlight else { return }
        let accent = T[.accent]
        let path = NSBezierPath(roundedRect: highlight.insetBy(dx: 1.5, dy: 1.5), xRadius: 5, yRadius: 5)
        accent.withAlphaComponent(0.22).setFill()
        path.fill()
        accent.withAlphaComponent(0.9).setStroke()
        path.lineWidth = 1.5
        path.stroke()
    }

    private func update(_ sender: NSDraggingInfo) -> NSDragOperation {
        let p = convert(sender.draggingLocation, from: nil)
        if let (t, rect) = dock.dropTarget(at: p) {
            target = t
            highlight = rect
            return .move
        }
        target = nil
        highlight = nil
        return []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { update(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { update(sender) }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        target = nil
        highlight = nil
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let target else { return false }
        highlight = nil
        dock.performDrop(target)
        return true
    }
}

// MARK: - Group

/// One group of panes: a tab bar and the active pane beneath it.
final class DockGroupView: FlippedView {
    static let tabHeight: CGFloat = 30

    let node: DockNode
    unowned let dock: DockView
    let tabBar: DockTabBar
    private let content = FlippedView()
    private let placeholder = makeLabel("", size: 12)
    private var shown: NSView?
    private(set) var shownRef: PaneRef?

    init(node: DockNode, dock: DockView) {
        self.node = node
        self.dock = dock
        tabBar = DockTabBar()
        super.init(frame: .zero)
        tabBar.groupView = self
        placeholder.alignment = .center
        placeholder.maximumNumberOfLines = 3
        placeholder.lineBreakMode = .byWordWrapping
        content.addSubview(placeholder)
        addSubview(content)
        addSubview(tabBar)
        tabBar.rebuild()
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let h = DockGroupView.tabHeight
        tabBar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: h)
        content.frame = NSRect(x: 0, y: h, width: bounds.width, height: max(0, bounds.height - h))
        shown?.frame = content.bounds
        placeholder.frame = NSRect(x: 16, y: max(20, content.bounds.height / 2 - 30), width: max(0, content.bounds.width - 32), height: 60)
    }

    func applyTheme() {
        content.fill = T[.bg]
        placeholder.textColor = T[.muted]
        placeholder.stringValue = node.isEditorHome
            ? "No file open\n⌘P opens a file · ⌃R switches workspace"
            : "Drop a pane here"
        tabBar.needsDisplay = true
    }

    /// The menu for a right click where the pane has no menu of its own.
    override func menu(for event: NSEvent) -> NSMenu? { makeMenu() }

    func makeMenu() -> NSMenu {
        dock.activeGroupID = node.id
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.add("Split Right", symbol: "rectangle.split.2x1") { [dock] in dock.splitActive(.right) }.isEnabled = node.tabs.count > 1
        menu.add("Split Down", symbol: "rectangle.split.1x2") { [dock] in dock.splitActive(.bottom) }.isEnabled = node.tabs.count > 1
        addExtensionItems(to: menu)
        return menu
    }

    func addExtensionItems(to menu: NSMenu) {
        dock.host?.addExtensionItems(to: menu, dock: dock, group: node)
    }

    /// Shows the group's active pane, moving its view here from wherever it was.
    func showActive() {
        let ref = node.activeTab
        if let ref, let host = dock.host {
            let view = host.paneView(for: ref)
            if view !== shown || view.superview !== content {
                shown?.removeFromSuperview()
                view.frame = content.bounds
                view.autoresizingMask = [.width, .height]
                content.addSubview(view)
                shown = view
            }
            shownRef = ref
            placeholder.isHidden = true
            host.paneDidShow(ref)
        } else {
            if let shown, shown.superview === content { shown.removeFromSuperview() }
            shown = nil
            shownRef = nil
            placeholder.isHidden = false
        }
        tabBar.refresh()
    }
}

// MARK: - Tab bar

final class DockTabBar: FlippedView {
    weak var groupView: DockGroupView?
    private var buttons: [TabButton] = []
    private lazy var menuButton = IconButton(symbol: "ellipsis", size: 12, tooltip: "Group actions") { [weak self] in
        self?.showGroupMenu()
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(menuButton)
    }

    required init?(coder: NSCoder) { fatalError() }

    private var node: DockNode? { groupView?.node }
    private var dock: DockView? { groupView?.dock }

    override func draw(_ dirtyRect: NSRect) {
        T[.tabBarBg].setFill()
        bounds.fill()
        T[.border].setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
        menuButton.contentTintColor = T[.tabInactiveFg]
    }

    /// Recreates the tab buttons after tabs were added, removed or reordered.
    func rebuild() {
        buttons.forEach { $0.removeFromSuperview() }
        buttons = (node?.tabs ?? []).map { ref in
            let b = TabButton(ref: ref, bar: self)
            addSubview(b)
            return b
        }
        refresh()
        needsLayout = true
    }

    /// Updates titles, unsaved marks and which tab is active.
    func refresh() {
        guard let node, let dock else { return }
        if buttons.map(\.ref) != node.tabs {
            rebuild()
            return
        }
        for (i, b) in buttons.enumerated() {
            b.title = dock.host?.paneTitle(for: b.ref) ?? b.ref.defaultTitle
            b.isDirty = dock.host?.paneIsDirty(b.ref) ?? false
            b.isActive = i == node.active
            b.needsDisplay = true
        }
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        menuButton.frame = NSRect(x: bounds.width - 26, y: 4, width: 22, height: 22)
        let available = max(0, bounds.width - 30)
        var widths = buttons.map { min(max($0.naturalWidth, 72), 210) }
        let total = widths.reduce(0, +)
        if total > available, total > 0 {
            // When there is not room for every title, the active tab keeps
            // its own and the others share what is left.
            let active = buttons.firstIndex { $0.isActive }
            var rest = available
            var others = total
            if let active {
                widths[active] = min(widths[active], (available * 0.62).rounded(.down))
                rest -= widths[active]
                others -= min(max(buttons[active].naturalWidth, 72), 210)
            }
            let scale = others > 0 ? max(0, rest) / others : 0
            for i in widths.indices where i != active {
                widths[i] = max(34, (widths[i] * scale).rounded(.down))
            }
        }
        var x: CGFloat = 0
        for (b, w) in zip(buttons, widths) {
            b.frame = NSRect(x: x, y: 0, width: w, height: bounds.height - 1)
            x += w
        }
    }

    /// The tab position a drop at `p` would take.
    func insertionIndex(at p: NSPoint) -> Int {
        for (i, b) in buttons.enumerated() where p.x < b.frame.midX { return i }
        return buttons.count
    }

    func insertionX(for index: Int) -> CGFloat {
        if buttons.isEmpty { return 2 }
        return index < buttons.count ? max(2, buttons[index].frame.minX) : buttons[buttons.count - 1].frame.maxX
    }

    fileprivate func select(_ ref: PaneRef) {
        dock?.activate(ref)
    }

    fileprivate func close(_ refs: [PaneRef]) {
        dock?.host?.requestClose(refs)
    }

    override func mouseDown(with event: NSEvent) {
        if let node { dock?.activeGroupID = node.id }
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        showGroupMenu(event: event)
    }

    private func showGroupMenu(event: NSEvent? = nil) {
        guard let groupView, let node, let dock else { return }
        let menu = groupView.makeMenu()
        menu.addSeparator()
        menu.add("Close All Tabs in Group") { [weak self] in self?.close(node.tabs) }.isEnabled = !node.tabs.isEmpty
        if node.tabs.isEmpty {
            menu.add("Close Empty Group") { dock.closeGroup(node) }
        }
        if let event {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        } else {
            menu.popUp(positioning: nil, at: NSPoint(x: menuButton.frame.minX, y: menuButton.frame.maxY + 2), in: self)
        }
    }

    fileprivate func showTabMenu(for ref: PaneRef, event: NSEvent) {
        guard let node, let dock else { return }
        dock.activate(ref)
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.add("Close") { [weak self] in self?.close([ref]) }
        menu.add("Close Others") { [weak self] in self?.close(node.tabs.filter { $0 != ref }) }.isEnabled = node.tabs.count > 1
        menu.add("Close All") { [weak self] in self?.close(node.tabs) }
        menu.addSeparator()
        menu.add("Split Right") { dock.splitActive(.right) }.isEnabled = node.tabs.count > 1
        menu.add("Split Down") { dock.splitActive(.bottom) }.isEnabled = node.tabs.count > 1
        menu.add("Move to New Window") { dock.host?.moveToNewWindow(ref) }
        dock.host?.addTabMenuItems(for: ref, to: menu)
        groupView?.addExtensionItems(to: menu)
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
}

// MARK: - Tab

final class TabButton: NSView, NSDraggingSource {
    let ref: PaneRef
    private weak var bar: DockTabBar?
    var title: String
    var isActive = false
    var isDirty = false
    private var hovering = false
    private var closeHover = false
    private var tracking: NSTrackingArea?

    init(ref: PaneRef, bar: DockTabBar) {
        self.ref = ref
        self.bar = bar
        title = ref.defaultTitle
        super.init(frame: .zero)
        toolTip = ref.kind == .editor ? ref.id.abbreviatingTilde : nil
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private var titleFont: NSFont { .systemFont(ofSize: 12, weight: isActive ? .medium : .regular) }

    var naturalWidth: CGFloat {
        let w = (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]).width
        return 10 + 15 + 6 + ceil(w) + 8 + 16 + 6
    }

    private var closeRect: NSRect { NSRect(x: bounds.width - 22, y: (bounds.height - 16) / 2, width: 16, height: 16) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; closeHover = false; needsDisplay = true }

    override func mouseMoved(with event: NSEvent) {
        let inside = closeRect.contains(convert(event.locationInWindow, from: nil))
        if inside != closeHover {
            closeHover = inside
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = T
        let background = isActive ? theme[.tabActiveBg] : (hovering ? theme[.tabInactiveBg].mixed(theme[.fg], 0.06) : theme[.tabInactiveBg])
        background.setFill()
        bounds.fill()
        if isActive {
            let focused = bar?.groupView.map { $0.dock.activeGroupID == $0.node.id } ?? false
            (focused ? theme[.tabAccent] : theme[.tabAccent].withAlphaComponent(0.35)).setFill()
            NSRect(x: 0, y: 0, width: bounds.width, height: 2).fill()
        }
        theme[.border].setFill()
        NSRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height).fill()

        let color = isActive ? theme[.tabActiveFg] : theme[.tabInactiveFg]
        // A tab squeezed too narrow for a title shows its icon alone.
        let iconOnly = bounds.width < 62
        let showsClose = !iconOnly && (hovering || isActive || isDirty)
        var x: CGFloat = 10
        let own = bar?.groupView?.dock.host?.paneIcon(ref)
        if let icon = own ?? symbolImage(ref.symbol, size: 12) {
            let tinted = own ?? icon.tinted(ref.kind == .claude ? theme[.accent] : color)
            let size = tinted.size
            if iconOnly { x = ((bounds.width - size.width) / 2).rounded() }
            tinted.drawUpright(in: NSRect(x: x, y: (bounds.height - size.height) / 2, width: size.width, height: size.height))
            x += 15 + 6
        }
        if iconOnly {
            if isDirty {
                color.setFill()
                NSBezierPath(ovalIn: NSRect(x: bounds.width - 10, y: 5, width: 5, height: 5)).fill()
            }
            return
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [.font: titleFont, .foregroundColor: color, .paragraphStyle: style]
        let textHeight = ceil(titleFont.ascender - titleFont.descender)
        let textRect = NSRect(x: x, y: (bounds.height - textHeight) / 2 - 1, width: max(0, bounds.width - x - (showsClose ? 26 : 8)), height: textHeight + 2)
        (title as NSString).draw(with: textRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)

        let r = closeRect
        if closeHover {
            theme[.fg].withAlphaComponent(0.14).setFill()
            NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
        }
        if isDirty && !closeHover {
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: r.midX - 3.5, y: r.midY - 3.5, width: 7, height: 7)).fill()
        } else if showsClose {
            if let x = symbolImage("xmark", size: 8.5, weight: .semibold)?.tinted(color) {
                x.drawUpright(in: NSRect(x: r.midX - x.size.width / 2, y: r.midY - x.size.height / 2, width: x.size.width, height: x.size.height))
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let window, let bar else { return }
        let start = convert(event.locationInWindow, from: nil)
        if bounds.width >= 62, closeRect.contains(start) {
            // Close on release, if the pointer is still on the button.
            while let e = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
                if e.type == .leftMouseUp {
                    if closeRect.contains(convert(e.locationInWindow, from: nil)) { bar.close([ref]) }
                    break
                }
            }
            return
        }
        bar.select(ref)
        while let e = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            if e.type == .leftMouseUp { break }
            let now = convert(e.locationInWindow, from: nil)
            if hypot(now.x - start.x, now.y - start.y) > 6 {
                beginDrag(with: e)
                break
            }
        }
    }

    override func otherMouseDown(with event: NSEvent) {
        bar?.close([ref])
    }

    override func rightMouseDown(with event: NSEvent) {
        bar?.showTabMenu(for: ref, event: event)
    }

    private func beginDrag(with event: NSEvent) {
        guard let dock = bar?.groupView?.dock, let groupID = bar?.groupView?.node.id, self.window != nil else { return }
        let item = NSPasteboardItem()
        item.setString(ref.id, forType: .utopiaPane)
        let dragItem = NSDraggingItem(pasteboardWriter: item)
        let image = NSImage(size: bounds.size)
        if let rep = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: rep)
            image.addRepresentation(rep)
        }
        dragItem.setDraggingFrame(bounds, contents: image)
        DockDrag.ref = ref
        DockDrag.sourceGroupID = groupID
        DockDrag.source = self
        DockDrag.dock = dock
        DockDrag.dropped = false
        if let host = dock.host { host.beginPaneDrag() } else { dock.beginDrag() }
        let session = beginDraggingSession(with: [dragItem], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        // The drop may have rebuilt the tab bar this button belonged to, so the
        // dock is remembered separately.
        let dock = DockDrag.dock
        let ref = self.ref
        let dropped = DockDrag.dropped || operation != []
        DispatchQueue.main.async {
            if let dock, let host = dock.host {
                host.endPaneDrag(ref, from: dock, at: screenPoint, dropped: dropped)
            } else {
                dock?.endDrag()
            }
            DockDrag.ref = nil
            DockDrag.sourceGroupID = nil
            DockDrag.source = nil
            DockDrag.dock = nil
        }
    }
}

extension NSImage {
    /// A copy of a template image filled with one colour.
    func tinted(_ color: NSColor) -> NSImage {
        let image = NSImage(size: size, flipped: false) { rect in
            self.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        return image
    }

    /// Draws the right way up in flipped views too.
    func drawUpright(in rect: NSRect, fraction: CGFloat = 1) {
        draw(in: rect, from: .zero, operation: .sourceOver, fraction: fraction, respectFlipped: true, hints: nil)
    }
}
