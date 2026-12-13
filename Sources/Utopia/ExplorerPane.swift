import AppKit

final class FileNode {
    let path: String
    let name: String
    let isDir: Bool
    var children: [FileNode]?

    init(path: String, name: String, isDir: Bool) {
        self.path = path
        self.name = name
        self.isDir = isDir
    }
}

/// The file tree of the workspace.
final class ExplorerPane: Pane, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private let root: FileNode
    private let outline = KeyOutlineView()
    private let scroll: NSScrollView
    private let container = FlippedView()
    private let header = FlippedView()
    private let titleLabel = makeLabel("", size: 11, weight: .semibold)
    private var buttons: [IconButton] = []
    private var status: [String: String] = [:]
    private var untrackedDirs: [String] = []
    private var changedDirs = Set<String>()

    override init(workspace: WorkspaceController, ref: PaneRef) {
        root = FileNode(path: workspace.path, name: workspace.name, isDir: true)
        scroll = ListStyle.scroll(outline)
        super.init(workspace: workspace, ref: ref)

        ListStyle.configure(outline, rowHeight: 22)
        outline.indentationPerLevel = 13
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(clicked)
        outline.onReturn = { [weak self] in self?.openSelection() }
        outline.onDelete = { [weak self] in self?.trashSelection() }
        outline.menuProvider = { [weak self] row in self?.menu(forRow: row) }

        titleLabel.stringValue = workspace.name.uppercased()
        header.addSubview(titleLabel)
        buttons = [
            IconButton(symbol: "doc.badge.plus", size: 12, tooltip: "New File") { [weak self] in self?.newItem(folder: false, near: nil) },
            IconButton(symbol: "folder.badge.plus", size: 12, tooltip: "New Folder") { [weak self] in self?.newItem(folder: true, near: nil) },
            IconButton(symbol: "arrow.clockwise", size: 12, tooltip: "Refresh") { [weak self] in self?.reloadTree() },
            IconButton(symbol: "arrow.down.right.and.arrow.up.left", size: 11, tooltip: "Collapse All") { [weak self] in self?.outline.collapseItem(nil, collapseChildren: true) },
        ]
        buttons.forEach(header.addSubview)
        container.addSubview(header)
        container.addSubview(scroll)
        container.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(layoutViews), name: NSView.frameDidChangeNotification, object: container)
        outline.reloadData()
        gitChanged()
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    override var view: NSView { container }
    override func focus() { view.window?.makeFirstResponder(outline) }
    override func didShow() { layoutViews() }

    @objc private func layoutViews() {
        let b = container.bounds
        header.frame = NSRect(x: 0, y: 0, width: b.width, height: 28)
        var x = b.width - 6
        for button in buttons.reversed() {
            x -= 24
            button.frame = NSRect(x: x, y: 3, width: 24, height: 22)
        }
        titleLabel.frame = NSRect(x: 12, y: 7, width: max(0, x - 16), height: 15)
        scroll.frame = NSRect(x: 0, y: 28, width: b.width, height: max(0, b.height - 28))
    }

    override func applyTheme() {
        container.fill = T[.sidebarBg]
        titleLabel.textColor = T[.muted]
        buttons.forEach { $0.contentTintColor = T[.muted] }
        scroll.scrollerKnobStyle = T.isDark ? .light : .dark
        outline.reloadData()
        restoreExpansion(expandedPaths)
    }

    // MARK: Tree

    private var expandedPaths = Set<String>()

    private func list(_ node: FileNode) -> [FileNode] {
        let hidden = AppState.shared.settings.showHiddenFiles
        let entries = (try? Core.call([DirEntry].self, "fs.list_dir", ["path": node.path, "show_hidden": hidden])) ?? []
        let old = Dictionary(uniqueKeysWithValues: (node.children ?? []).map { ($0.name, $0) })
        // Nodes that still exist are kept, so the outline keeps them expanded and selected.
        return entries.map { e in
            if let existing = old[e.name], existing.isDir == e.dir { return existing }
            return FileNode(path: e.path, name: e.name, isDir: e.dir)
        }
    }

    private func children(of node: FileNode) -> [FileNode] {
        if node.children == nil { node.children = list(node) }
        return node.children ?? []
    }

    private func noteExpanded() {
        var set = Set<String>()
        for row in 0..<outline.numberOfRows {
            if let node = outline.item(atRow: row) as? FileNode, outline.isItemExpanded(node) { set.insert(node.path) }
        }
        expandedPaths = set
    }

    private func restoreExpansion(_ paths: Set<String>) {
        func expand(_ nodes: [FileNode]) {
            for node in nodes where node.isDir && paths.contains(node.path) {
                outline.expandItem(node)
                expand(node.children ?? [])
            }
        }
        expand(root.children ?? [])
    }

    /// Reads every folder that is open in the tree again.
    private func refresh() {
        noteExpanded()
        let selected = (outline.item(atRow: outline.selectedRow) as? FileNode)?.path
        func reread(_ node: FileNode) {
            guard node.children != nil else { return }
            node.children = list(node)
            node.children?.filter(\.isDir).forEach(reread)
        }
        reread(root)
        outline.reloadData()
        restoreExpansion(expandedPaths)
        if let selected { select(path: selected, reveal: false) }
    }

    /// Forgets everything and reads the tree afresh.
    func reloadTree() {
        noteExpanded()
        root.children = nil
        outline.reloadData()
        func reopen(_ nodes: [FileNode]) {
            for node in nodes where node.isDir && expandedPaths.contains(node.path) {
                outline.expandItem(node)
                reopen(children(of: node))
            }
        }
        reopen(children(of: root))
    }

    override func filesChanged(_ paths: [String]) {
        refresh()
    }

    /// Selects a file in the tree, opening the folders that lead to it.
    func select(path: String, reveal: Bool = true) {
        guard path.hasPrefix(root.path + "/") else { return }
        var node = root
        for part in path.relative(to: root.path).split(separator: "/") {
            guard let next = children(of: node).first(where: { $0.name == part }) else { return }
            if reveal, node !== root { outline.expandItem(node) }
            node = next
        }
        if reveal {
            var parent = path.deletingLastPathComponent
            var chain: [String] = []
            while parent.count > root.path.count {
                chain.append(parent)
                parent = parent.deletingLastPathComponent
            }
            restoreExpansion(expandedPaths.union(chain))
        }
        let row = outline.row(forItem: node)
        if row >= 0 {
            outline.selectRowIndexes([row], byExtendingSelection: false)
            if reveal { outline.scrollRowToVisible(row) }
        }
    }

    // MARK: Git marks

    override func gitChanged() {
        var map: [String: String] = [:]
        var dirs: [String] = []
        var parents = Set<String>()
        let base = workspace.gitRoot
        for file in workspace.git.changed {
            var full = base.appendingPath(file.path)
            let letter = file.conflict ? "!" : file.isUntracked ? "U" : (file.y != "." ? file.y : file.x)
            if file.path.hasSuffix("/") {
                full = base.appendingPath(String(file.path.dropLast()))
                dirs.append(full)
            }
            map[full] = letter
            var parent = full.deletingLastPathComponent
            while parent.count >= root.path.count, parent != "/" {
                if !parents.insert(parent).inserted { break }
                parent = parent.deletingLastPathComponent
            }
        }
        guard map != status else { return }
        status = map
        untrackedDirs = dirs
        changedDirs = parents
        if outline.numberOfRows > 0 {
            outline.reloadData(forRowIndexes: IndexSet(integersIn: 0..<outline.numberOfRows), columnIndexes: [0])
        }
    }

    private func mark(for node: FileNode) -> String? {
        if let s = status[node.path] { return s }
        if untrackedDirs.contains(where: { node.path.hasPrefix($0 + "/") }) { return "U" }
        return nil
    }

    private func color(for mark: String?) -> NSColor? {
        switch mark {
        case "M", "R", "T": return T[.modified]
        case "A": return T[.added]
        case "D": return T[.deleted]
        case "U": return T[.untracked]
        case "!": return T[.conflict]
        default: return nil
        }
    }

    // MARK: Outline

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        children(of: (item as? FileNode) ?? root).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        children(of: (item as? FileNode) ?? root)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? FileNode)?.isDir ?? false
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        ThemedRowView()
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? FileNode else { return nil }
        let cell = ListStyle.cell(in: outlineView)
        let mark = mark(for: node)
        let tint = color(for: mark)
        let dirChanged = node.isDir && changedDirs.contains(node.path)
        let textColor = tint ?? (dirChanged ? T[.modified].mixed(T[.sidebarFg], 0.35) : T[.sidebarFg])
        let iconColor = node.isDir ? T[.accent].mixed(T[.sidebarFg], 0.35) : T[.muted]
        let icon = symbolImage(FileIcon.symbol(for: node.name, isDir: node.isDir), size: 12)?.tinted(iconColor)
        let trailing = (mark != nil && !node.isDir) ? ListStyle.text(mark ?? "", color: textColor, size: 11, weight: .semibold) : nil
        cell.set(icon: icon, text: ListStyle.text(node.name, color: textColor), trailing: trailing)
        return cell
    }

    @objc private func clicked() {
        guard outline.clickedRow >= 0, let node = outline.item(atRow: outline.clickedRow) as? FileNode else { return }
        if node.isDir {
            if outline.isItemExpanded(node) { outline.collapseItem(node) } else { outline.expandItem(node) }
        } else {
            workspace.openFile(node.path)
        }
    }

    private func openSelection() {
        guard let node = outline.item(atRow: outline.selectedRow) as? FileNode else { return }
        if node.isDir {
            if outline.isItemExpanded(node) { outline.collapseItem(node) } else { outline.expandItem(node) }
        } else {
            workspace.openFile(node.path)
        }
    }

    // MARK: File actions

    private func menu(forRow row: Int) -> NSMenu? {
        let node = row >= 0 ? outline.item(atRow: row) as? FileNode : nil
        let menu = NSMenu()
        menu.add("New File…") { [weak self] in self?.newItem(folder: false, near: node) }
        menu.add("New Folder…") { [weak self] in self?.newItem(folder: true, near: node) }
        guard let node else { return menu }
        menu.addSeparator()
        if !node.isDir {
            menu.add("Open") { [weak self] in self?.workspace.openFile(node.path) }
        }
        menu.add("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: node.path)]) }
        menu.add("Open in Terminal") { [weak self] in
            self?.workspace.newTerminal(directory: node.isDir ? node.path : node.path.deletingLastPathComponent)
        }
        menu.add("Mention in Claude") { [weak self] in
            guard let self else { return }
            self.workspace.sendToClaude("@\(node.path.relative(to: self.workspace.path))\(node.isDir ? "/" : "") ")
        }
        menu.addSeparator()
        menu.add("Copy Path") { ExplorerPane.copy(node.path) }
        menu.add("Copy Relative Path") { [weak self] in
            ExplorerPane.copy(node.path.relative(to: self?.workspace.path ?? ""))
        }
        menu.addSeparator()
        menu.add("Rename…") { [weak self] in self?.rename(node) }
        menu.add("Move to Trash") { [weak self] in self?.trash(node) }
        return menu
    }

    private static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func newItem(folder: Bool, near node: FileNode?) {
        let anchor = node ?? (outline.item(atRow: outline.selectedRow) as? FileNode)
        let directory = anchor.map { $0.isDir ? $0.path : $0.path.deletingLastPathComponent } ?? root.path
        let shown = directory == root.path ? workspace.name : directory.relative(to: root.path)
        guard let name = Dialog.prompt(folder ? "New Folder" : "New File", detail: "In \(shown)", placeholder: "Name", button: "Create") else { return }
        let target = directory.appendingPath(name)
        guard !FileManager.default.fileExists(atPath: target) else {
            Dialog.error("\(name) already exists", "Choose another name.", in: view.window)
            return
        }
        do {
            if folder {
                try FileManager.default.createDirectory(atPath: target, withIntermediateDirectories: true)
            } else {
                try FileManager.default.createDirectory(atPath: target.deletingLastPathComponent, withIntermediateDirectories: true)
                guard FileManager.default.createFile(atPath: target, contents: Data()) else {
                    throw Core.Failure(message: "The file could not be created.")
                }
            }
        } catch {
            Dialog.error("\(name) could not be created", error.localizedDescription, in: view.window)
            return
        }
        refresh()
        select(path: target)
        if !folder { workspace.openFile(target) }
    }

    private func rename(_ node: FileNode) {
        guard let name = Dialog.prompt("Rename \(node.name)", value: node.name, button: "Rename"), name != node.name else { return }
        let target = node.path.deletingLastPathComponent.appendingPath(name)
        do {
            try FileManager.default.moveItem(atPath: node.path, toPath: target)
            refresh()
            select(path: target)
        } catch {
            Dialog.error("\(node.name) could not be renamed", error.localizedDescription, in: view.window)
        }
    }

    private func trashSelection() {
        if let node = outline.item(atRow: outline.selectedRow) as? FileNode { trash(node) }
    }

    private func trash(_ node: FileNode) {
        guard Dialog.confirm("Move “\(node.name)” to the Trash?", "You can put it back from the Trash.", button: "Move to Trash") else { return }
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: node.path), resultingItemURL: nil)
            refresh()
        } catch {
            Dialog.error("\(node.name) could not be moved to the Trash", error.localizedDescription, in: view.window)
        }
    }
}
