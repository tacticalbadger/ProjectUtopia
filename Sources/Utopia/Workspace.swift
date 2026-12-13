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

/// One open folder or repository: its layout, its panes and its git state.
/// Switching workspace swaps this whole object into the window, so open
/// files, terminals and layout all stay exactly as they were left.
final class WorkspaceController: DockHost {
    let id: String
    let path: String
    var name: String
    let dock: DockView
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

    init(record: WorkspaceRecord) {
        id = record.id
        path = record.path
        name = record.name
        let isRepo = isDirectory(record.path.appendingPath(".git")) || FileManager.default.fileExists(atPath: record.path.appendingPath(".git"))
        let root = record.layout?.copy()
            ?? AppState.shared.file.defaultLayout.map { WorkspaceController.fresh(from: $0, isRepo: isRepo) }
            ?? DockLayout.standard(isRepo: isRepo)
        // Files deleted since the layout was saved are not reopened.
        func prune(_ n: DockNode) {
            if n.isSplit {
                n.children.forEach(prune)
            } else {
                n.tabs.removeAll { $0.kind == .editor && !FileManager.default.fileExists(atPath: $0.id) }
                n.active = min(n.active, max(0, n.tabs.count - 1))
            }
        }
        prune(root)
        dock = DockView(model: DockLayout(root: root))
        dock.host = self
        dock.rebuild()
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
                    case .editor, .diff: return nil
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

    // MARK: Lifecycle

    func activate() {
        isActive = true
        if watcher == nil {
            let w = FileWatcher(path: path) { [weak self] paths in self?.diskChanged(paths) }
            w.start()
            watcher = w
        }
        refreshGit()
        reindex()
        panes.values.forEach { $0.filesChanged([]) }
        if let ref = dock.activePane { focusPane(ref) }
    }

    func deactivate() {
        isActive = false
        watcher?.stop()
        watcher = nil
    }

    /// Asks what to do with each unsaved file. False means the user cancelled.
    func confirmUnsaved() -> Bool {
        for pane in panes.values where pane.isDirty {
            dock.activate(pane.ref)
            if !pane.confirmClose() { return false }
        }
        return true
    }

    /// Ends everything the workspace runs. Unless forced, it first asks about
    /// unsaved files, and returns false if the user cancelled.
    func shutdown(force: Bool) -> Bool {
        if !force, !confirmUnsaved() { return false }
        deactivate()
        panes.values.forEach { $0.dispose() }
        panes = [:]
        return true
    }

    func snapshot() -> DockNode { dock.model.root.copy() }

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
            self.refreshGit()
            self.indexDebounce.call { [weak self] in self?.reindex() }
        }
    }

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

    func pane(for ref: PaneRef) -> Pane {
        if let p = panes[ref] { return p }
        let p: Pane
        switch ref.kind {
        case .explorer: p = ExplorerPane(workspace: self, ref: ref)
        case .search: p = SearchPane(workspace: self, ref: ref)
        case .sourceControl: p = SourceControlPane(workspace: self, ref: ref)
        case .gitGraph: p = GitGraphPane(workspace: self, ref: ref)
        case .terminal: p = TerminalPane(workspace: self, ref: ref)
        case .claude: p = ClaudePane(workspace: self, ref: ref)
        case .editor: p = EditorPane(workspace: self, ref: ref)
        case .diff: p = DiffPane(workspace: self, ref: ref)
        case .settings: p = SettingsPane(workspace: self, ref: ref)
        case .extensions: p = ExtensionsPane(workspace: self, ref: ref)
        }
        panes[ref] = p
        p.applyTheme()
        return p
    }

    var activeEditor: EditorPane? {
        if let ref = dock.activePane, ref.kind == .editor { return panes[ref] as? EditorPane }
        // Otherwise the file on show in the group files open in.
        if let ref = dock.model.editorHome(preferred: lastEditorGroup).activeTab, ref.kind == .editor {
            return panes[ref] as? EditorPane
        }
        return nil
    }

    func openFile(_ file: String, line: Int? = nil, column: Int? = nil, select: Int = 0) {
        guard !isDirectory(file) else { return }
        let ref = PaneRef.editor(file)
        if dock.model.contains(ref) {
            dock.activate(ref)
        } else {
            let preferred = dock.activeGroup.flatMap { g in
                g.tabs.contains { $0.kind == .editor } || g.isEditorHome ? g.id : nil
            } ?? lastEditorGroup
            let home = dock.model.editorHome(preferred: preferred)
            lastEditorGroup = home.id
            dock.open(ref, in: home)
        }
        if let line, let editor = pane(for: ref) as? EditorPane {
            editor.goTo(line: line, column: column ?? 0, select: select)
        }
    }

    func openDiff(_ ref: PaneRef) {
        if dock.model.contains(ref) {
            dock.activate(ref)
            (panes[ref] as? DiffPane)?.reload()
        } else {
            dock.open(ref, in: dock.model.editorHome(preferred: lastEditorGroup))
        }
    }

    /// Brings a tool pane to the front, putting it back in the layout if it was closed.
    func showTool(_ kind: PaneKind) {
        let ref = PaneRef.tool(kind)
        if dock.model.contains(ref) {
            dock.activate(ref)
            return
        }
        let model = dock.model
        let sideKinds: [PaneKind] = [.explorer, .search, .sourceControl]
        switch kind {
        case .explorer, .search, .sourceControl:
            if let g = model.groups.first(where: { g in g.tabs.contains { sideKinds.contains($0.kind) } }) {
                dock.open(ref, in: g)
            } else {
                model.dockAtRoot(edge: .left, with: ref)
                dock.rebuild()
            }
        case .claude:
            model.dockAtRoot(edge: .right, with: ref)
            dock.rebuild()
        default:
            dock.open(ref, in: model.editorHome(preferred: lastEditorGroup))
        }
        dock.activate(ref)
        dockChanged()
    }

    func newTerminal(directory: String? = nil) {
        let ref = PaneRef.newTerminal()
        if let directory {
            let p = TerminalPane(workspace: self, ref: ref)
            p.directory = directory
            p.applyTheme()
            panes[ref] = p
        }
        let model = dock.model
        if let g = model.groups.first(where: { g in g.tabs.contains { $0.kind == .terminal } }) {
            dock.open(ref, in: g)
        } else {
            let home = model.editorHome(preferred: lastEditorGroup)
            model.add(ref, to: home)
            if home.tabs.count > 1 {
                model.split(groupID: home.id, edge: .bottom, with: ref)
            }
            dock.rebuild()
            dock.activate(ref)
            dockChanged()
        }
    }

    func showTerminal() {
        if let ref = dock.model.allTabs.first(where: { $0.kind == .terminal }) {
            dock.activate(ref)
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
        panes.values.compactMap { $0 as? EditorPane }.filter(\.isDirty).forEach { $0.save() }
    }

    func applyTheme() {
        dock.applyTheme()
        panes.values.forEach { $0.applyTheme() }
    }

    func settingsChanged() {
        panes.values.forEach { ($0 as? EditorPane)?.applySettings() }
        (panes[.tool(.explorer)] as? ExplorerPane)?.reloadTree()
    }

    /// The tab title or unsaved mark of a pane changed.
    func paneChanged(_ pane: Pane) {
        dock.refreshTabs()
        window?.workspaceUpdated(self)
    }

    // MARK: DockHost

    func paneView(for ref: PaneRef) -> NSView { pane(for: ref).view }

    func paneTitle(for ref: PaneRef) -> String { panes[ref]?.title ?? ref.defaultTitle }

    func paneIsDirty(_ ref: PaneRef) -> Bool { panes[ref]?.isDirty ?? false }

    func paneDidShow(_ ref: PaneRef) {
        pane(for: ref).didShow()
        if ref.kind == .editor, let g = dock.model.group(containing: ref) { lastEditorGroup = g.id }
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
            dock.remove(ref)
        }
        window?.workspaceUpdated(self)
    }

    func dockChanged() {
        window?.layoutChanged(in: self)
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
