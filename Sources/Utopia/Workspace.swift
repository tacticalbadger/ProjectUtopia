import AppKit

/// One dockable pane. Subclasses supply the view.
class Pane: NSObject {
    unowned let workspace: WorkspaceController
    let ref: PaneRef

    init(workspace: WorkspaceController, ref: PaneRef) {
        self.workspace = workspace
        self.ref = ref
    }

    var view: NSView { fatalError("subclasses provide the view") }
    var title: String { ref.defaultTitle }
    var isDirty: Bool { false }

    func applyTheme() {}
    /// The pane came to the front of its group.
    func didShow() {}
    func focus() { view.window?.makeFirstResponder(view) }
    /// Return false to keep the pane open (for example, unsaved changes).
    func confirmClose() -> Bool { true }
    func dispose() {}
    /// The repository's state was read again.
    func gitChanged() {}
    /// Files under the workspace changed on disk.
    func filesChanged(_ paths: [String]) {}
}

/// A window holding panes that were pulled out of the main window. It has a
/// dock of its own, so more panes can be dropped into it and arranged there.
final class FloatingDock: NSObject, NSWindowDelegate {
    let window: NSWindow
    let dock: DockView
    private unowned let workspace: WorkspaceController

    init(workspace: WorkspaceController, root: DockNode, frame: NSRect) {
        self.workspace = workspace
        dock = DockView(model: DockLayout(root: root))
        window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.minSize = NSSize(width: 300, height: 200)
        window.setFrame(frame, display: false)
        window.contentView = dock
        window.delegate = self
        dock.host = workspace
        dock.rebuild()
        applyTheme()
    }

    func applyTheme() {
        window.backgroundColor = T[.bg]
        dock.applyTheme()
    }

    func updateTitle() {
        let pane = dock.activePane.map { workspace.paneTitle(for: $0) } ?? "Panes"
        window.title = "\(pane) — \(workspace.name)"
    }

    var record: FloatRecord { FloatRecord(frame: NSStringFromRect(window.frame), layout: dock.model.root.copy()) }

    // Closing the window puts its panes back in the main window; nothing is lost.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        workspace.floatClosed(self)
        return true
    }

    func windowDidResize(_ notification: Notification) { workspace.dockChanged() }
    func windowDidMove(_ notification: Notification) { workspace.dockChanged() }
    func windowDidBecomeKey(_ notification: Notification) { workspace.window?.workspaceUpdated(workspace) }
}

/// One open folder or repository: its layout, its panes and its git state.
/// Switching workspace swaps this whole object into the window, so open
/// files, terminals and layout all stay exactly as they were left.
final class WorkspaceController: DockHost {
    let id: String
    let path: String
    var name: String
    /// The dock in the main window.
    let dock: DockView
    private(set) var floats: [FloatingDock] = []
    weak var window: MainWindowController?

    private var panes: [PaneRef: Pane] = [:]
    private(set) var git: GitStatus = .none
    private var watcher: FileWatcher?
    private var pendingPaths = Set<String>()
    private let fileDebounce = Debouncer(0.3)
    private let indexDebounce = Debouncer(2.0)
    private var gitBusy = false
    private var gitStale = false
    private(set) var isActive = false
    private var lastEditorGroup: String?
    var breakpoints: [String: [Int]]
    /// Language servers, problems and output for this workspace.
    private(set) lazy var intelligence = Intelligence(workspace: self)
    /// Runs this workspace's extensions.
    private(set) lazy var extensionHost = ExtensionHost(workspace: self)
    private(set) lazy var debugger = Debugger(workspace: self)
    private var extensionsStarted = false

    /// Starts the extensions the first time the workspace comes on screen.
    private func startExtensions() {
        guard !extensionsStarted else { return }
        extensionsStarted = true
        Shell.whenReady { [weak self] in
            guard let self, self.isActive || self.extensionsStarted else { return }
            self.extensionHost.start()
        }
        onShutdown { [weak self] in self?.extensionHost.stop() }
        onDiskChange { [weak self] paths in self?.extensionHost.filesChanged(paths) }
    }

    /// Stops the extensions and starts the set that is installed and enabled now.
    func restartExtensions() {
        guard extensionsStarted else { return }
        extensionHost.restart()
    }

    /// A terminal an extension or a debugger asked for.
    func newExtensionTerminal(name: String, directory: String?, shell: String?, arguments: [String], environment: [String: String]) -> PaneRef {
        let ref = PaneRef.newTerminal()
        let pane = TerminalPane(workspace: self, ref: ref)
        pane.directory = directory
        pane.fixedTitle = name
        if let shell, !shell.isEmpty { pane.customLaunch = (shell, arguments) }
        pane.extraEnvironment = environment
        pane.applyTheme()
        panes[ref] = pane
        show(ref, focus: false)
        return ref
    }
    private var breakpointListeners: [(String) -> Void] = []

    func onBreakpointsChange(_ listener: @escaping (String) -> Void) { breakpointListeners.append(listener) }

    /// The breakpoints of one file were changed in its editor.
    func breakpointsChanged(in file: String) {
        breakpointListeners.forEach { $0(file) }
        dockChanged()
    }

    init(record: WorkspaceRecord) {
        id = record.id
        path = record.path
        name = record.name
        breakpoints = record.breakpoints
        let isRepo = FileManager.default.fileExists(atPath: record.path.appendingPath(".git"))
        let root = record.layout?.copy()
            ?? AppState.shared.file.defaultLayout.map { WorkspaceController.fresh(from: $0, isRepo: isRepo) }
            ?? DockLayout.standard(isRepo: isRepo)
        WorkspaceController.prune(root)
        dock = DockView(model: DockLayout(root: root))
        dock.host = self
        dock.rebuild()
        for saved in record.floats {
            let layout = saved.layout.copy()
            WorkspaceController.prune(layout)
            guard !DockLayout(root: layout).allTabs.isEmpty else { continue }
            var frame = NSRectFromString(saved.frame)
            if frame.width < 200 || frame.height < 150 { frame = NSRect(x: 200, y: 200, width: 720, height: 520) }
            floats.append(FloatingDock(workspace: self, root: layout, frame: frame))
        }
    }

    /// Files deleted since the layout was saved are not reopened, nor are
    /// diffs between documents that an extension held.
    private static func prune(_ node: DockNode) {
        if node.isSplit {
            node.children.forEach(prune)
        } else {
            node.tabs.removeAll { $0.kind == .extensionDiff || ($0.kind == .editor && !FileManager.default.fileExists(atPath: $0.id)) }
            node.active = min(node.active, max(0, node.tabs.count - 1))
        }
    }

    /// A saved default layout holds another workspace's files and terminals;
    /// only the arrangement of the tool panes is carried over.
    private static func fresh(from template: DockNode, isRepo: Bool) -> DockNode {
        let node = template.copy()
        func strip(_ n: DockNode) {
            if n.isSplit {
                n.children.forEach(strip)
            } else {
                n.tabs = n.tabs.compactMap { ref in
                    switch ref.kind {
                    case .editor, .diff, .webview, .extensionDiff: return nil
                    case .terminal: return .newTerminal()
                    case .gitGraph, .sourceControl: return isRepo ? ref : nil
                    default: return ref
                    }
                }
                n.active = 0
            }
        }
        strip(node)
        return node
    }

    /// The repository root when this is a repository, else the folder itself.
    var gitRoot: String { git.root ?? path }
    var isRepo: Bool { git.repo }

    // MARK: Docks

    /// Every dock of this workspace: the main window's, then each pane window's.
    var docks: [DockView] { [dock] + floats.map(\.dock) }

    func dock(holding ref: PaneRef) -> DockView? { docks.first { $0.model.contains(ref) } }

    func contains(_ ref: PaneRef) -> Bool { dock(holding: ref) != nil }

    var allTabs: [PaneRef] { docks.flatMap { $0.model.allTabs } }

    /// The dock the user is working in: a pane window if one has the keyboard.
    var activeDock: DockView {
        if let key = NSApp.keyWindow, let float = floats.first(where: { $0.window === key }) { return float.dock }
        return dock
    }

    /// Brings a pane that is somewhere in the layout to the front.
    func activate(_ ref: PaneRef, focus: Bool = true) {
        guard let holder = dock(holding: ref) else { return }
        if let float = floats.first(where: { $0.dock === holder }), isActive {
            float.window.makeKeyAndOrderFront(nil)
        } else if isActive, focus, let main = dock.window, !main.isKeyWindow, NSApp.isActive {
            main.makeKeyAndOrderFront(nil)
        }
        holder.activate(ref, focus: focus)
    }

    /// Pulls a pane out into a window of its own.
    func moveToNewWindow(_ ref: PaneRef) {
        tearOff(ref, at: nil)
    }

    func tearOff(_ ref: PaneRef, at point: NSPoint?) {
        guard let source = dock(holding: ref) else { return }
        // A window that holds only this pane is already on its own.
        if source !== dock, source.model.allTabs.count == 1 { return }
        let current = paneView(for: ref).bounds.size
        let size = NSSize(width: min(max(current.width, 520), 1100),
                          height: min(max(current.height + DockGroupView.tabHeight, 340), 800))
        source.remove(ref)
        var origin: NSPoint
        if let point {
            origin = NSPoint(x: point.x - 70, y: point.y - size.height + 16)
        } else {
            let base = dock.window?.frame ?? NSRect(x: 100, y: 100, width: 1200, height: 800)
            let step = CGFloat(floats.count % 6) * 26
            origin = NSPoint(x: base.midX - size.width / 2 + step, y: base.midY - size.height / 2 - step)
        }
        if let screen = (NSScreen.screens.first { $0.frame.contains(point ?? origin) } ?? NSScreen.main)?.visibleFrame {
            origin.x = min(max(origin.x, screen.minX), max(screen.minX, screen.maxX - size.width))
            origin.y = min(max(origin.y, screen.minY), max(screen.minY, screen.maxY - size.height))
        }
        let float = FloatingDock(workspace: self, root: DockNode(group: [ref], editorHome: true),
                                 frame: NSRect(origin: origin, size: size))
        floats.append(float)
        float.updateTitle()
        if isActive { float.window.makeKeyAndOrderFront(nil) }
        focusPane(ref)
        dockChanged()
    }

    /// The user closed a pane window: its panes go back to the main window.
    fileprivate func floatClosed(_ float: FloatingDock) {
        let refs = float.dock.model.allTabs
        floats.removeAll { $0 === float }
        for ref in refs { insertIntoMain(ref) }
        dock.rebuild()
        dockChanged()
    }

    private func closeIfEmpty(_ holder: DockView) {
        guard holder !== dock, holder.model.allTabs.isEmpty,
              let float = floats.first(where: { $0.dock === holder }) else { return }
        floats.removeAll { $0 === float }
        float.window.orderOut(nil)
        float.window.close()
        dockChanged()
    }

    /// Puts every pane window's panes back in the main window.
    func gatherFloats() {
        guard !floats.isEmpty else { return }
        for float in floats {
            float.dock.model.allTabs.forEach(insertIntoMain)
            float.window.orderOut(nil)
            float.window.close()
        }
        floats = []
        dock.rebuild()
        dockChanged()
    }

    /// Adds a pane to the main dock's layout in the place its kind belongs.
    private func insertIntoMain(_ ref: PaneRef) {
        let model = dock.model
        guard !model.contains(ref) else { return }
        let sideKinds: [PaneKind] = [.explorer, .search, .sourceControl]
        let bottomKinds: [PaneKind] = [.terminal, .problems, .output, .debug]
        if sideKinds.contains(ref.kind) {
            if let g = model.groups.first(where: { g in g.tabs.contains { sideKinds.contains($0.kind) } }) {
                model.add(ref, to: g)
            } else {
                model.dockAtRoot(edge: .left, with: ref)
            }
        } else if ref.kind == .claude {
            model.dockAtRoot(edge: .right, with: ref)
        } else if ref.kind == .remoteClaude || ref.kind == .extensionView {
            // Beside the Claude that runs here, when that is in the layout.
            if let g = model.groups.first(where: { g in g.tabs.contains { $0.kind == .claude } }) {
                model.add(ref, to: g)
            } else {
                model.dockAtRoot(edge: .right, with: ref)
            }
        } else if bottomKinds.contains(ref.kind) {
            if let g = model.groups.first(where: { g in g.tabs.contains { bottomKinds.contains($0.kind) } }) {
                model.add(ref, to: g)
            } else {
                let home = model.editorHome(preferred: lastEditorGroup)
                model.add(ref, to: home)
                if home.tabs.count > 1 { model.split(groupID: home.id, edge: .bottom, with: ref) }
            }
        } else {
            model.add(ref, to: model.editorHome(preferred: lastEditorGroup))
        }
    }

    // MARK: Lifecycle

    func activate() {
        isActive = true
        if watcher == nil {
            let w = FileWatcher(path: path) { [weak self] paths in self?.diskChanged(paths) }
            w.start()
            watcher = w
        }
        floats.forEach { $0.window.orderFront(nil) }
        refreshGit()
        reindex()
        startExtensions()
        panes.values.forEach { $0.filesChanged([]) }
        activationListeners.forEach { $0() }
        if let ref = dock.activePane { focusPane(ref) }
    }

    func deactivate() {
        isActive = false
        watcher?.stop()
        watcher = nil
        floats.forEach { $0.window.orderOut(nil) }
    }

    /// Asks what to do with each unsaved file. False means the user cancelled.
    func confirmUnsaved() -> Bool {
        for pane in panes.values where pane.isDirty {
            activate(pane.ref)
            if !pane.confirmClose() { return false }
        }
        return true
    }

    /// Ends everything the workspace runs. Unless forced, it first asks about
    /// unsaved files, and returns false if the user cancelled.
    func shutdown(force: Bool) -> Bool {
        if !force, !confirmUnsaved() { return false }
        deactivate()
        shutdownWork.forEach { $0() }
        shutdownWork = []
        panes.values.forEach { $0.dispose() }
        panes = [:]
        floats.forEach { $0.window.close() }
        return true
    }

    /// Work to stop when the workspace closes (language servers and the like).
    private var shutdownWork: [() -> Void] = []
    private var activationListeners: [() -> Void] = []

    func onShutdown(_ work: @escaping () -> Void) { shutdownWork.append(work) }
    func onActivate(_ work: @escaping () -> Void) { activationListeners.append(work) }

    func snapshot() -> DockNode { dock.model.root.copy() }

    func floatRecords() -> [FloatRecord] { floats.map(\.record) }

    var hasUnsavedChanges: Bool { panes.values.contains { $0.isDirty } }

    // MARK: Disk and git

    private func diskChanged(_ paths: [String]) {
        let relevant = paths.filter { p in
            guard let r = p.range(of: "/.git/") else { return !p.hasSuffix("/.git") }
            let rest = p[r.upperBound...]
            return rest == "HEAD" || rest == "index" || rest.hasPrefix("refs/") || rest == "MERGE_HEAD" || rest == "ORIG_HEAD"
        }
        guard !relevant.isEmpty else { return }
        pendingPaths.formUnion(relevant)
        fileDebounce.call { [weak self] in
            guard let self else { return }
            let changed = Array(self.pendingPaths)
            self.pendingPaths = []
            self.panes.values.forEach { $0.filesChanged(changed) }
            self.diskListeners.forEach { $0(changed) }
            self.refreshGit()
            self.indexDebounce.call { [weak self] in self?.reindex() }
        }
    }

    /// Called with the paths that changed on disk (extensions watch for these).
    private var diskListeners: [([String]) -> Void] = []

    func onDiskChange(_ listener: @escaping ([String]) -> Void) { diskListeners.append(listener) }

    private func reindex() {
        let root = path
        Core.background { _ = try? Core.call([String: Int].self, "files.index", ["root": root]) }
    }

    func refreshGit() {
        if gitBusy {
            gitStale = true
            return
        }
        gitBusy = true
        Core.async(GitStatus.self, "git.status", ["root": path]) { [weak self] result in
            guard let self else { return }
            self.gitBusy = false
            self.git = (try? result.get()) ?? .none
            self.panes.values.forEach { $0.gitChanged() }
            self.window?.workspaceUpdated(self)
            if self.gitStale {
                self.gitStale = false
                self.refreshGit()
            }
        }
    }

    /// Runs a git command that changes the repository, then reads its state
    /// again. Failures are shown to the user.
    func git(_ args: [String], status message: String? = nil, quiet: Bool = false, then: ((GitRun) -> Void)? = nil) {
        if let message { window?.setStatus(message, busy: true) }
        Git.run(gitRoot, args) { [weak self] result in
            guard let self else { return }
            if message != nil { self.window?.setStatus(nil) }
            if !result.ok && !quiet {
                Dialog.error("git \(args.first ?? "") did not succeed", result.message, in: self.dock.window)
            }
            self.refreshGit()
            then?(result)
        }
    }

    // MARK: Panes

    func existingPane(_ ref: PaneRef) -> Pane? { panes[ref] }

    var editors: [EditorPane] { panes.values.compactMap { $0 as? EditorPane } }
    var webviews: [WebviewPane] { panes.values.compactMap { $0 as? WebviewPane } }

    func pane(for ref: PaneRef) -> Pane {
        if let p = panes[ref] { return p }
        let p = PaneFactory.make(ref, in: self)
        panes[ref] = p
        p.applyTheme()
        return p
    }

    var activeEditor: EditorPane? {
        if let ref = activeDock.activePane, ref.kind == .editor { return panes[ref] as? EditorPane }
        // Otherwise the file on show in the group files open in.
        if let ref = dock.model.editorHome(preferred: lastEditorGroup).activeTab, ref.kind == .editor {
            return panes[ref] as? EditorPane
        }
        return nil
    }

    @discardableResult
    func openFile(_ file: String, line: Int? = nil, column: Int? = nil, select: Int = 0, focus: Bool = true) -> EditorPane? {
        guard !isDirectory(file) else { return nil }
        let ref = PaneRef.editor(file)
        if contains(ref) {
            activate(ref, focus: focus)
        } else {
            // Files open where the user is working, if that dock shows files.
            let active = activeDock
            let target = (active !== dock && active.model.allTabs.contains { $0.kind == .editor }) ? active : dock
            let preferred = target.activeGroup.flatMap { g in
                g.tabs.contains { $0.kind == .editor } || g.isEditorHome ? g.id : nil
            } ?? lastEditorGroup
            let home = target.model.editorHome(preferred: preferred)
            if target === dock { lastEditorGroup = home.id }
            target.open(ref, in: home, focus: focus)
        }
        let editor = pane(for: ref) as? EditorPane
        if let line { editor?.goTo(line: line, column: column ?? 0, select: select) }
        return editor
    }

    func openDiff(_ ref: PaneRef) {
        if contains(ref) {
            activate(ref)
            (panes[ref] as? DiffPane)?.reload()
        } else {
            dock.open(ref, in: dock.model.editorHome(preferred: lastEditorGroup))
        }
    }

    /// Brings a tool pane to the front, putting it back in the layout if it was closed.
    func showTool(_ kind: PaneKind, focus: Bool = true) {
        show(.tool(kind), focus: focus)
    }

    func show(_ ref: PaneRef, focus: Bool = true) {
        if !contains(ref) {
            insertIntoMain(ref)
            dock.rebuild()
            dockChanged()
        }
        activate(ref, focus: focus)
    }

    func newTerminal(directory: String? = nil) {
        let ref = PaneRef.newTerminal()
        if let directory {
            let p = TerminalPane(workspace: self, ref: ref)
            p.directory = directory
            p.applyTheme()
            panes[ref] = p
        }
        show(ref)
    }

    func showTerminal() {
        if let ref = allTabs.first(where: { $0.kind == .terminal }) {
            activate(ref)
        } else {
            newTerminal()
        }
    }

    /// Types text into the Claude pane, opening it first if need be.
    func sendToClaude(_ text: String) {
        showTool(.claude)
        (pane(for: .tool(.claude)) as? ClaudePane)?.type(text)
    }

    func saveAll() {
        editors.filter(\.isDirty).forEach { $0.save() }
    }

    func applyTheme() {
        dock.applyTheme()
        floats.forEach { $0.applyTheme() }
        panes.values.forEach { $0.applyTheme() }
        if extensionsStarted { extensionHost.themeChanged() }
    }

    func settingsChanged() {
        if extensionsStarted { extensionHost.configurationChanged() }
        editors.forEach { $0.applySettings() }
        (panes[.tool(.explorer)] as? ExplorerPane)?.reloadTree()
    }

    /// The tab title or unsaved mark of a pane changed.
    func paneChanged(_ pane: Pane) {
        docks.forEach { $0.refreshTabs() }
        floats.forEach { $0.updateTitle() }
        window?.workspaceUpdated(self)
    }

    // MARK: DockHost

    func paneView(for ref: PaneRef) -> NSView { pane(for: ref).view }

    func paneTitle(for ref: PaneRef) -> String { panes[ref]?.title ?? ref.defaultTitle }

    func paneIsDirty(_ ref: PaneRef) -> Bool { panes[ref]?.isDirty ?? false }

    func paneIcon(_ ref: PaneRef) -> NSImage? { (panes[ref] as? WebviewPane)?.icon }

    func paneDidShow(_ ref: PaneRef) {
        pane(for: ref).didShow()
        if ref.kind == .editor, let g = dock.model.group(containing: ref) { lastEditorGroup = g.id }
        floats.forEach { $0.updateTitle() }
        window?.workspaceUpdated(self)
    }

    func focusPane(_ ref: PaneRef) {
        guard isActive else { return }
        panes[ref]?.focus()
        window?.workspaceUpdated(self)
    }

    func requestClose(_ refs: [PaneRef]) {
        for ref in refs {
            if let pane = panes[ref] {
                if !pane.confirmClose() { break }
                pane.dispose()
                panes[ref] = nil
            }
            if let holder = dock(holding: ref) {
                holder.remove(ref)
                closeIfEmpty(holder)
            }
        }
        window?.workspaceUpdated(self)
    }

    func dockChanged() {
        window?.layoutChanged(in: self)
        if extensionsStarted { extensionHost.views.refresh() }
    }

    func addExtensionItems(to menu: NSMenu, dock: DockView, group: DockNode) {
        extensionHost.views.addItems(to: menu, dock: dock, group: group)
    }

    func beginPaneDrag() {
        docks.forEach { $0.beginDrag() }
    }

    func endPaneDrag(_ ref: PaneRef, from source: DockView, at screenPoint: NSPoint, dropped: Bool) {
        docks.forEach { $0.endDrag() }
        guard !dropped else { return }
        // Let go outside every window of the app: the pane becomes a window.
        let overAWindow = NSApp.windows.contains { $0.isVisible && $0.frame.contains(screenPoint) }
        if !overAWindow { tearOff(ref, at: screenPoint) }
    }

    func paneMoved(from source: DockView, to target: DockView) {
        closeIfEmpty(source)
        floats.forEach { $0.updateTitle() }
        if let float = floats.first(where: { $0.dock === target }) { float.window.makeKeyAndOrderFront(nil) }
        dockChanged()
    }

    func addTabMenuItems(for ref: PaneRef, to menu: NSMenu) {
        guard ref.kind == .editor else { return }
        let file = ref.id
        menu.addSeparator()
        menu.add("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file)]) }
        menu.add("Copy Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(file, forType: .string)
        }
        menu.add("Mention in Claude") { [weak self] in
            guard let self else { return }
            self.sendToClaude("@\(file.relative(to: self.path)) ")
        }
    }
}

/// Makes the pane for a reference.
enum PaneFactory {
    static func make(_ ref: PaneRef, in workspace: WorkspaceController) -> Pane {
        switch ref.kind {
        case .explorer: return ExplorerPane(workspace: workspace, ref: ref)
        case .search: return SearchPane(workspace: workspace, ref: ref)
        case .sourceControl: return SourceControlPane(workspace: workspace, ref: ref)
        case .gitGraph: return GitGraphPane(workspace: workspace, ref: ref)
        case .terminal: return TerminalPane(workspace: workspace, ref: ref)
        case .claude: return ClaudePane(workspace: workspace, ref: ref)
        case .editor: return EditorPane(workspace: workspace, ref: ref)
        case .diff: return DiffPane(workspace: workspace, ref: ref)
        case .settings: return SettingsPane(workspace: workspace, ref: ref)
        case .extensions: return ExtensionsPane(workspace: workspace, ref: ref)
        case .keys: return KeysPane(workspace: workspace, ref: ref)
        case .problems: return ProblemsPane(workspace: workspace, ref: ref)
        case .output: return OutputPane(workspace: workspace, ref: ref)
        case .debug: return DebugPane(workspace: workspace, ref: ref)
        case .alliance: return AlliancePane(workspace: workspace, ref: ref)
        case .remoteClaude: return RemoteClaudePane(workspace: workspace, ref: ref)
        case .webview, .extensionView: return WebviewPane(workspace: workspace, ref: ref)
        case .extensionDiff: return ExtensionDiffPane(workspace: workspace, ref: ref)
        }
    }
}
