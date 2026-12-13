import AppKit

// MARK: - Graph drawing

/// Draws one row of the commit graph: the lanes crossing it and the commit's dot.
private final class GraphCell: NSView {
    static let laneWidth: CGFloat = 14
    static let inset: CGFloat = 12
    var row: GraphRow?
    var isHead = false

    override var isFlipped: Bool { true }

    private func x(_ column: Int) -> CGFloat { GraphCell.inset + CGFloat(column) * GraphCell.laneWidth }

    override func draw(_ dirtyRect: NSRect) {
        guard let row else { return }
        let h = bounds.height
        let y = { (v: Int) -> CGFloat in v == 0 ? 0 : (v == 1 ? h / 2 : h) }
        for line in row.lines where line.count == 5 {
            let from = NSPoint(x: x(line[0]), y: y(line[1]))
            let to = NSPoint(x: x(line[2]), y: y(line[3]))
            let path = NSBezierPath()
            path.lineWidth = 2
            path.move(to: from)
            if line[0] == line[2] {
                path.line(to: to)
            } else {
                // Bend at the corner between the lane's end and the dot's height.
                let corner = line[1] == 1 ? NSPoint(x: to.x, y: from.y) : NSPoint(x: from.x, y: to.y)
                path.curve(to: to, controlPoint1: corner, controlPoint2: corner)
            }
            Theme.lane(line[4]).setStroke()
            path.stroke()
        }
        let center = NSPoint(x: x(row.col), y: h / 2)
        let color = Theme.lane(row.color)
        let radius: CGFloat = isHead ? 5.5 : 4.5
        let dot = NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        T[.bg].setFill()
        dot.fill()
        if row.isWIP {
            color.setStroke()
            dot.lineWidth = 1.5
            dot.setLineDash([2.5, 2], count: 2, phase: 0)
            dot.stroke()
        } else if row.parents.count > 1 {
            color.setStroke()
            dot.lineWidth = 2
            dot.stroke()
        } else {
            color.setFill()
            dot.fill()
            if isHead {
                T[.bg].setFill()
                NSBezierPath(ovalIn: NSRect(x: center.x - 2, y: center.y - 2, width: 4, height: 4)).fill()
            }
        }
    }
}

/// Draws a commit's branch and tag labels, then its subject line.
private final class CommitCell: NSView {
    var row: GraphRow?

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let row else { return }
        let theme = T
        var x: CGFloat = 4
        let lane = Theme.lane(row.color)
        for ref in row.refs {
            let head = ref.kind == "head"
            let font = NSFont.systemFont(ofSize: 10.5, weight: head ? .bold : .medium)
            let prefix = ref.kind == "tag" ? "◆ " : (ref.kind == "remote" ? "☁ " : (head ? "✓ " : ""))
            let label = (prefix + ref.name) as NSString
            let background: NSColor
            let foreground: NSColor
            switch ref.kind {
            case "head":
                background = lane
                foreground = lane.isDarkColor ? .white : .black
            case "local":
                background = lane.withAlphaComponent(0.3)
                foreground = theme[.fg]
            case "tag":
                background = theme[.muted].withAlphaComponent(0.25)
                foreground = theme[.fg]
            default:
                background = theme[.bg]
                foreground = lane.mixed(theme[.fg], 0.25)
            }
            let size = label.size(withAttributes: [.font: font])
            let pill = NSRect(x: x, y: (bounds.height - 16) / 2, width: ceil(size.width) + 10, height: 16)
            if pill.maxX > bounds.width - 30 { break }
            let path = NSBezierPath(roundedRect: pill, xRadius: 4, yRadius: 4)
            background.setFill()
            path.fill()
            if ref.kind == "remote" || ref.kind == "detached" {
                lane.withAlphaComponent(0.7).setStroke()
                path.lineWidth = 1
                path.stroke()
            }
            label.draw(at: NSPoint(x: pill.minX + 5, y: pill.minY + (16 - size.height) / 2), withAttributes: [.font: font, .foregroundColor: foreground])
            x = pill.maxX + 5
        }
        let subjectFont: NSFont = row.isWIP
            ? NSFontManager.shared.convert(.systemFont(ofSize: 12.5), toHaveTrait: .italicFontMask)
            : .systemFont(ofSize: 12.5)
        let color = row.isWIP ? theme[.modified] : (row.parents.count > 1 ? theme[.muted] : theme[.fg])
        let text = NSAttributedString(string: row.subject, attributes: [.font: subjectFont, .foregroundColor: color, .paragraphStyle: ListStyle.truncating])
        let height = text.size().height
        text.draw(with: NSRect(x: x + 2, y: (bounds.height - height) / 2, width: max(0, bounds.width - x - 8), height: height + 2),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

// MARK: - Branch list

private final class RefGroup {
    let title: String
    var items: [RefItem]
    init(_ title: String, _ items: [RefItem]) {
        self.title = title
        self.items = items
    }
}

private final class RefItem {
    enum Kind { case local, remote, tag, stash }
    let kind: Kind
    let name: String
    let oid: String
    let current: Bool
    let track: String
    init(kind: Kind, name: String, oid: String, current: Bool = false, track: String = "") {
        self.kind = kind
        self.name = name
        self.oid = oid
        self.current = current
        self.track = track
    }
}

// MARK: - Pane

/// The commit graph: every branch drawn as a lane, with the branch list at
/// the side and the selected commit's files and diff below.
final class GitGraphPane: Pane, NSTableViewDataSource, NSTableViewDelegate, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private let container = FlippedView()
    private let toolbar = FlippedView()
    private var toolButtons: [NSButton] = []
    private let countLabel = makeLabel("", size: 11)
    private let moreButton = ActionButton(title: "Show More")

    private let graph = KeyTableView()
    private let graphScroll: NSScrollView
    private let refsOutline = KeyOutlineView()
    private let refsScroll: NSScrollView
    private let refsHolder = FlippedView()

    private let detail = FlippedView()
    private let detailHeader = NSTextField(wrappingLabelWithString: "")
    private let filesTable = KeyTableView()
    private let filesScroll: NSScrollView
    private let diffScroll: NSScrollView
    private let diffText: NSTextView
    private let detailLeft = FlippedView()
    private var split: SplitView?

    private var log = GraphLog(rows: [], maxCols: 1, head: nil)
    private var groups: [RefGroup] = []
    private var files: [CommitFile] = []
    private var wipFiles: [(GitFile, Bool)] = []
    private var selectedID: String?
    private var limit = 1500
    private var loading = false
    private var stale = false
    private let reloadDebounce = Debouncer(0.25)
    private var loadedOnce = false

    override init(workspace: WorkspaceController, ref: PaneRef) {
        graphScroll = ListStyle.scroll(graph)
        refsScroll = ListStyle.scroll(refsOutline)
        filesScroll = ListStyle.scroll(filesTable)
        (diffScroll, diffText) = DiffRenderer.makeView()
        super.init(workspace: workspace, ref: ref)
        buildToolbar()
        buildGraph()
        buildRefs()
        buildDetail()

        let right = SplitView(vertical: true, views: [graphScroll, detail], fractions: [0.6, 0.4])
        let whole = SplitView(vertical: false, views: [refsHolder, right], fractions: [0.2, 0.8])
        split = whole
        container.addSubview(toolbar)
        container.addSubview(whole)
        container.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(layoutViews), name: NSView.frameDidChangeNotification, object: container)
        detail.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(layoutDetail), name: NSView.frameDidChangeNotification, object: detail)
        refsHolder.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(layoutViews), name: NSView.frameDidChangeNotification, object: refsHolder)
        graphScroll.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(graphResized), name: NSView.frameDidChangeNotification, object: graphScroll)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    override var view: NSView { container }
    override func focus() { view.window?.makeFirstResponder(graph) }

    override func didShow() {
        layoutViews()
        if !loadedOnce { reload() }
    }

    override func gitChanged() {
        reloadDebounce.call { [weak self] in self?.reload() }
    }

    // MARK: Building

    private func toolButton(_ title: String, _ symbol: String, _ tip: String, _ action: @escaping () -> Void) -> NSButton {
        let b = ActionButton(title: title, onClick: action)
        b.image = symbolImage(symbol, size: 11)
        b.imagePosition = .imageLeading
        b.bezelStyle = .recessed
        b.toolTip = tip
        b.sizeToFit()
        return b
    }

    private func buildToolbar() {
        toolButtons = [
            toolButton("Fetch", "arrow.triangle.2.circlepath", "Fetch from every remote") { [weak self] in
                self?.workspace.git(["fetch", "--all", "--prune"], status: "Fetching…")
            },
            toolButton("Pull", "arrow.down", "Pull the current branch") { [weak self] in
                self?.workspace.git(["pull"], status: "Pulling…")
            },
            toolButton("Push", "arrow.up", "Push the current branch") { [weak self] in self?.push() },
            toolButton("Branch", "arrow.triangle.branch", "Create a branch at HEAD") { [weak self] in self?.createBranch(at: "HEAD") },
            toolButton("Stash", "tray.and.arrow.down", "Stash the uncommitted changes") { [weak self] in
                self?.workspace.git(["stash", "push", "--include-untracked"], status: "Stashing…")
            },
            toolButton("Pop", "tray.and.arrow.up", "Apply the latest stash and drop it") { [weak self] in
                self?.workspace.git(["stash", "pop"], status: "Applying the stash…")
            },
        ]
        toolButtons.forEach(toolbar.addSubview)
        toolbar.addSubview(countLabel)
        moreButton.onClick = { [weak self] in
            guard let self else { return }
            self.limit += 3000
            self.reload()
        }
        moreButton.isHidden = true
        toolbar.addSubview(moreButton)
    }

    private func column(_ id: String, width: CGFloat, flexible: Bool = false) -> NSTableColumn {
        let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
        c.width = width
        c.minWidth = flexible ? 120 : width
        c.resizingMask = flexible ? .autoresizingMask : []
        return c
    }

    private func buildGraph() {
        graph.addTableColumn(column("graph", width: 60))
        graph.addTableColumn(column("commit", width: 400, flexible: true))
        graph.addTableColumn(column("author", width: 120))
        graph.addTableColumn(column("date", width: 78))
        graph.addTableColumn(column("sha", width: 66))
        ListStyle.configure(graph, rowHeight: 24)
        graph.columnAutoresizingStyle = .noColumnAutoresizing
        graph.dataSource = self
        graph.delegate = self
        graph.menuProvider = { [weak self] row in self?.commitMenu(row) }
    }

    private func buildRefs() {
        ListStyle.configure(refsOutline, rowHeight: 21)
        refsOutline.indentationPerLevel = 8
        refsOutline.dataSource = self
        refsOutline.delegate = self
        refsOutline.target = self
        refsOutline.action = #selector(refClicked)
        refsOutline.doubleAction = #selector(refDoubleClicked)
        refsOutline.menuProvider = { [weak self] row in self?.refMenu(row) }
        refsScroll.pin(to: refsHolder)
    }

    private func buildDetail() {
        detailHeader.isSelectable = true
        detailHeader.font = .systemFont(ofSize: 12)
        detailHeader.maximumNumberOfLines = 0
        ListStyle.configure(filesTable, rowHeight: 21)
        filesTable.dataSource = self
        filesTable.delegate = self
        filesTable.target = self
        filesTable.doubleAction = #selector(fileDoubleClicked)
        detailLeft.addSubview(detailHeader)
        detailLeft.addSubview(filesScroll)
        detailLeft.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(layoutDetail), name: NSView.frameDidChangeNotification, object: detailLeft)
        let inner = SplitView(vertical: false, views: [detailLeft, diffScroll], fractions: [0.36, 0.64])
        inner.pin(to: detail)
    }

    @objc private func layoutViews() {
        let b = container.bounds
        toolbar.frame = NSRect(x: 0, y: 0, width: b.width, height: 34)
        var x: CGFloat = 8
        for button in toolButtons {
            button.frame = NSRect(x: x, y: 6, width: button.frame.width, height: 22)
            x += button.frame.width + 4
        }
        moreButton.sizeToFit()
        moreButton.frame.origin = NSPoint(x: b.width - moreButton.frame.width - 8, y: 5)
        let right = moreButton.isHidden ? b.width - 10 : moreButton.frame.minX - 8
        countLabel.frame = NSRect(x: x + 8, y: 10, width: max(0, right - x - 8), height: 14)
        countLabel.alignment = .right
        split?.frame = NSRect(x: 0, y: 34, width: b.width, height: max(0, b.height - 34))
        sizeGraphColumns()
        layoutDetail()
    }

    @objc private func graphResized() { sizeGraphColumns() }

    private func sizeGraphColumns() {
        let lanes = CGFloat(min(max(log.maxCols, 1), 14))
        let graphWidth = GraphCell.inset * 2 + (lanes - 1) * GraphCell.laneWidth + 4
        // The scroll view's own content size lags a resize, so work from its frame.
        let total = graphScroll.frame.width - (graphScroll.scrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0)
        let columns = graph.tableColumns
        guard columns.count == 5 else { return }
        columns[0].width = graphWidth
        let narrow = total < 560
        columns[2].isHidden = narrow
        columns[4].isHidden = total < 420
        let fixed = graphWidth + (columns[2].isHidden ? 0 : columns[2].width) + columns[3].width + (columns[4].isHidden ? 0 : columns[4].width)
        columns[1].width = max(120, total - fixed)
    }

    @objc private func layoutDetail() {
        let b = detailLeft.bounds
        let width = max(0, b.width - 20)
        detailHeader.preferredMaxLayoutWidth = width
        let height = min(max(34, detailHeader.sizeThatFits(NSSize(width: width, height: 1000)).height), max(34, b.height * 0.5))
        detailHeader.frame = NSRect(x: 10, y: 8, width: width, height: height)
        filesScroll.frame = NSRect(x: 0, y: height + 14, width: b.width, height: max(0, b.height - height - 14))
    }

    override func applyTheme() {
        let theme = T
        container.fill = theme[.bg]
        toolbar.fill = theme[.tabBarBg]
        refsHolder.fill = theme[.sidebarBg]
        detail.fill = theme[.bg]
        detailLeft.fill = theme[.sidebarBg]
        countLabel.textColor = theme[.muted]
        toolButtons.forEach { $0.contentTintColor = theme[.tabInactiveFg] }
        DiffRenderer.style(diffScroll, diffText)
        for s in [graphScroll, refsScroll, filesScroll] { s.scrollerKnobStyle = theme.isDark ? .light : .dark }
        graph.reloadData()
        refsOutline.reloadData()
        refsOutline.expandItem(nil, expandChildren: true)
        filesTable.reloadData()
        showHeader()
    }

    // MARK: Loading

    func reload() {
        guard workspace.isRepo || !loadedOnce else {
            log = GraphLog(rows: [], maxCols: 1, head: nil)
            graph.reloadData()
            countLabel.stringValue = "Not a git repository"
            return
        }
        if loading {
            stale = true
            return
        }
        loading = true
        loadedOnce = true
        let root = workspace.gitRoot
        let wip = !workspace.git.changed.isEmpty
        Core.async(GraphLog.self, "git.log", ["root": root, "limit": limit, "wip": wip]) { [weak self] result in
            guard let self else { return }
            self.loading = false
            if case .success(let log) = result {
                self.log = log
                let commits = log.rows.filter { !$0.isWIP }.count
                self.countLabel.stringValue = commits == 0 ? "No commits yet" : "\(commits) commit\(commits == 1 ? "" : "s")"
                self.moreButton.isHidden = commits < self.limit
                self.graph.reloadData()
                self.layoutViews()
                if let id = self.selectedID, let row = log.rows.firstIndex(where: { $0.id == id }) {
                    self.graph.selectRowIndexes([row], byExtendingSelection: false)
                    if id == "WIP" { self.loadDetail() }
                } else if self.selectedID != nil {
                    self.selectedID = nil
                    self.loadDetail()
                }
            }
            if self.stale {
                self.stale = false
                self.reload()
            }
        }
        Core.async(GitRefs.self, "git.refs", ["root": root]) { [weak self] result in
            guard let self, case .success(let refs) = result else { return }
            self.groups = [
                RefGroup("LOCAL", refs.local.map { RefItem(kind: .local, name: $0.name, oid: $0.oid, current: $0.current, track: $0.track) }),
                RefGroup("REMOTE", refs.remote.map { RefItem(kind: .remote, name: $0.name, oid: $0.oid) }),
                RefGroup("TAGS", refs.tags.sorted { $0.time > $1.time }.map { RefItem(kind: .tag, name: $0.name, oid: $0.oid) }),
                RefGroup("STASHES", refs.stashes.map { RefItem(kind: .stash, name: $0.name, oid: $0.oid, track: $0.subject) }),
            ].filter { !$0.items.isEmpty }
            self.refsOutline.reloadData()
            self.refsOutline.expandItem(nil, expandChildren: true)
        }
    }

    /// Selects a commit by its position in the list.
    func select(row: Int) {
        guard log.rows.indices.contains(row) else { return }
        graph.selectRowIndexes([row], byExtendingSelection: false)
        graph.scrollRowToVisible(row)
    }

    private var selectedRow: GraphRow? {
        guard let id = selectedID else { return nil }
        return log.rows.first { $0.id == id }
    }

    private func showHeader() {
        let theme = T
        let out = NSMutableAttributedString()
        if let row = selectedRow {
            out.append(NSAttributedString(string: row.subject + "\n", attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: theme[.fg]]))
            let meta: String
            if row.isWIP {
                meta = "Changes not yet committed"
            } else {
                let date = DateFormatter.localizedString(from: Date(timeIntervalSince1970: row.time), dateStyle: .medium, timeStyle: .short)
                meta = "\(row.author) · \(date)\n\(row.id.prefix(10))" + (row.parents.count > 1 ? " · merge of \(row.parents.count) parents" : "")
            }
            out.append(NSAttributedString(string: meta, attributes: [.font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: theme[.muted]]))
        } else {
            out.append(NSAttributedString(string: "Select a commit to see what it changed.", attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: theme[.muted]]))
        }
        detailHeader.attributedStringValue = out
        layoutDetail()
    }

    private func loadDetail() {
        showHeader()
        files = []
        wipFiles = []
        setDiff("")
        guard let row = selectedRow else {
            filesTable.reloadData()
            return
        }
        if row.isWIP {
            for f in workspace.git.changed {
                if f.hasStaged { wipFiles.append((f, true)) }
                if f.hasUnstaged { wipFiles.append((f, false)) }
            }
            filesTable.reloadData()
            return
        }
        let id = row.id
        Core.async([CommitFile].self, "git.commit_files", ["root": workspace.gitRoot, "commit": id]) { [weak self] result in
            guard let self, self.selectedID == id else { return }
            self.files = (try? result.get()) ?? []
            self.filesTable.reloadData()
            if !self.files.isEmpty {
                self.filesTable.selectRowIndexes([0], byExtendingSelection: false)
            }
        }
    }

    private func setDiff(_ text: String) {
        diffText.textStorage?.setAttributedString(DiffRenderer.render(text, font: ThemeManager.shared.editorFont))
        diffText.scroll(.zero)
    }

    private func loadFileDiff() {
        let row = filesTable.selectedRow
        guard let commit = selectedRow, row >= 0 else {
            setDiff("")
            return
        }
        let args: [String]
        if commit.isWIP {
            guard wipFiles.indices.contains(row) else { return }
            let (file, staged) = wipFiles[row]
            args = staged ? ["diff", "--cached", "--", file.path]
                : (file.isUntracked ? ["diff", "--no-index", "--", "/dev/null", file.path] : ["diff", "--", file.path])
        } else {
            guard files.indices.contains(row) else { return }
            args = ["show", "--format=", "--diff-merges=first-parent", commit.id, "--", files[row].path]
        }
        let id = commit.id
        Git.run(workspace.gitRoot, args) { [weak self] result in
            guard let self, self.selectedID == id, self.filesTable.selectedRow == row else { return }
            self.setDiff(result.out)
        }
    }

    // MARK: Tables

    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === graph { return log.rows.count }
        return selectedRow?.isWIP == true ? wipFiles.count : files.count
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { ThemedRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === filesTable { return fileCell(row) }
        guard log.rows.indices.contains(row), let id = tableColumn?.identifier.rawValue else { return nil }
        let commit = log.rows[row]
        switch id {
        case "graph":
            let cellID = NSUserInterfaceItemIdentifier("graph")
            let cell = (tableView.makeView(withIdentifier: cellID, owner: nil) as? GraphCell) ?? GraphCell()
            cell.identifier = cellID
            cell.row = commit
            cell.isHead = commit.id == log.head
            cell.needsDisplay = true
            return cell
        case "commit":
            let cellID = NSUserInterfaceItemIdentifier("commit")
            let cell = (tableView.makeView(withIdentifier: cellID, owner: nil) as? CommitCell) ?? CommitCell()
            cell.identifier = cellID
            cell.row = commit
            cell.needsDisplay = true
            return cell
        default:
            let cell = ListStyle.cell(in: tableView)
            cell.accessory = nil
            let text: String
            var mono = false
            switch id {
            case "author": text = commit.author
            case "date": text = relativeTime(commit.time)
            default:
                text = commit.isWIP ? "" : String(commit.id.prefix(7))
                mono = true
            }
            let attributed = mono
                ? NSAttributedString(string: text, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular), .foregroundColor: T[.muted]])
                : ListStyle.text(text, color: T[.muted], size: 11.5)
            cell.set(icon: nil, text: attributed)
            return cell
        }
    }

    private func fileCell(_ row: Int) -> NSView? {
        let cell = ListStyle.cell(in: filesTable)
        cell.accessory = nil
        cell.leftPadding = 10
        let path: String
        let letter: String
        if selectedRow?.isWIP == true {
            guard wipFiles.indices.contains(row) else { return nil }
            let (file, staged) = wipFiles[row]
            path = file.path
            letter = file.conflict ? "!" : file.isUntracked ? "U" : (staged ? file.x : file.y)
        } else {
            guard files.indices.contains(row) else { return nil }
            path = files[row].path
            letter = files[row].status
        }
        let text = NSMutableAttributedString(attributedString: ListStyle.text(path.lastPathComponent, color: T[.sidebarFg]))
        let folder = path.deletingLastPathComponent
        if !folder.isEmpty { text.append(ListStyle.text("  " + folder, color: T[.muted], size: 11.5)) }
        cell.set(icon: nil, text: text, trailing: ListStyle.text(letter, color: SourceControlPane.color(for: letter), size: 11, weight: .bold))
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let table = notification.object as? NSTableView else { return }
        if table === graph {
            let row = graph.selectedRow
            let id = log.rows.indices.contains(row) ? log.rows[row].id : nil
            guard id != selectedID else { return }
            selectedID = id
            loadDetail()
        } else {
            loadFileDiff()
        }
    }

    @objc private func fileDoubleClicked() {
        let row = filesTable.clickedRow
        guard row >= 0, let commit = selectedRow else { return }
        if commit.isWIP, wipFiles.indices.contains(row) {
            workspace.openFile(workspace.gitRoot.appendingPath(wipFiles[row].0.path))
        } else if files.indices.contains(row) {
            workspace.openDiff(.diff(mode: "commit", commit: commit.id, path: files[row].path))
        }
    }

    // MARK: Branch list

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if item == nil { return groups.count }
        return (item as? RefGroup)?.items.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let group = item as? RefGroup { return group.items[index] }
        return groups[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { item is RefGroup }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { ThemedRowView() }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { item is RefItem }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        let cell = ListStyle.cell(in: outlineView)
        cell.accessory = nil
        if let group = item as? RefGroup {
            cell.set(icon: nil, text: ListStyle.text("\(group.title)  \(group.items.count)", color: T[.muted], size: 10.5, weight: .semibold))
        } else if let ref = item as? RefItem {
            let symbol: String
            switch ref.kind {
            case .local: symbol = ref.current ? "checkmark.circle.fill" : "arrow.triangle.branch"
            case .remote: symbol = "cloud"
            case .tag: symbol = "tag"
            case .stash: symbol = "tray"
            }
            let color = ref.current ? T[.accent] : T[.muted]
            var trailing: NSAttributedString?
            if ref.kind == .local, !ref.track.isEmpty {
                let short = ref.track
                    .replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]", with: "")
                    .replacingOccurrences(of: "ahead ", with: "↑").replacingOccurrences(of: "behind ", with: "↓")
                    .replacingOccurrences(of: ",", with: "")
                trailing = ListStyle.text(short, color: T[.muted], size: 10.5)
            }
            let label = ref.kind == .stash ? ref.track : ref.name
            cell.set(icon: symbolImage(symbol, size: 11)?.tinted(color),
                     text: ListStyle.text(label, color: T[.sidebarFg], size: 12, weight: ref.current ? .semibold : .regular),
                     trailing: trailing)
        }
        return cell
    }

    private func refItem(at row: Int) -> RefItem? {
        row >= 0 ? refsOutline.item(atRow: row) as? RefItem : nil
    }

    @objc private func refClicked() {
        let row = refsOutline.clickedRow
        if let group = refsOutline.item(atRow: row) as? RefGroup {
            if refsOutline.isItemExpanded(group) { refsOutline.collapseItem(group) } else { refsOutline.expandItem(group) }
            return
        }
        guard let ref = refItem(at: row), let index = log.rows.firstIndex(where: { $0.id == ref.oid }) else { return }
        graph.selectRowIndexes([index], byExtendingSelection: false)
        graph.scrollRowToVisible(index)
    }

    @objc private func refDoubleClicked() {
        guard let ref = refItem(at: refsOutline.clickedRow) else { return }
        checkout(ref)
    }

    private func checkout(_ ref: RefItem) {
        switch ref.kind {
        case .local, .tag:
            workspace.git(["checkout", ref.name], status: "Checking out \(ref.name)…")
        case .remote:
            // origin/feature → a local "feature" that tracks it.
            let local = ref.name.split(separator: "/").dropFirst().joined(separator: "/")
            let exists = groups.first { $0.title == "LOCAL" }?.items.contains { $0.name == local } ?? false
            workspace.git(exists ? ["checkout", local] : ["checkout", "--track", ref.name], status: "Checking out \(local)…")
        case .stash:
            workspace.git(["stash", "apply", ref.name], status: "Applying \(ref.name)…")
        }
    }

    private func refMenu(_ row: Int) -> NSMenu? {
        guard let ref = refItem(at: row) else { return nil }
        let menu = NSMenu()
        let ws = workspace
        switch ref.kind {
        case .stash:
            menu.add("Apply") { ws.git(["stash", "apply", ref.name], status: "Applying the stash…") }
            menu.add("Pop") { ws.git(["stash", "pop", ref.name], status: "Applying the stash…") }
            menu.addSeparator()
            menu.add("Drop…") {
                if Dialog.confirm("Drop \(ref.name)?", "The stashed changes will be deleted.", button: "Drop", destructive: true) {
                    ws.git(["stash", "drop", ref.name])
                }
            }
        case .tag:
            menu.add("Checkout \(ref.name)") { [weak self] in self?.checkout(ref) }
            menu.add("Copy Name") { GitGraphPane.copy(ref.name) }
            menu.addSeparator()
            menu.add("Delete Tag…") {
                if Dialog.confirm("Delete the tag \(ref.name)?", "Only the local tag is deleted.", button: "Delete", destructive: true) {
                    ws.git(["tag", "-d", ref.name])
                }
            }
        case .local, .remote:
            menu.add("Checkout \(ref.name)") { [weak self] in self?.checkout(ref) }
            if !ref.current {
                menu.add("Merge into Current Branch") { ws.git(["merge", ref.name], status: "Merging \(ref.name)…") }
                menu.add("Rebase Current Branch onto This") { ws.git(["rebase", ref.name], status: "Rebasing…") }
            }
            menu.add("Copy Name") { GitGraphPane.copy(ref.name) }
            if ref.kind == .local {
                menu.addSeparator()
                menu.add("Rename…") {
                    if let name = Dialog.prompt("Rename \(ref.name)", value: ref.name, button: "Rename"), name != ref.name {
                        ws.git(["branch", "-m", ref.name, name])
                    }
                }
                if !ref.current {
                    menu.add("Delete…") {
                        if Dialog.confirm("Delete the branch \(ref.name)?", "Git refuses if it holds commits that are not merged anywhere else.", button: "Delete", destructive: true) {
                            ws.git(["branch", "-d", ref.name])
                        }
                    }
                }
            }
        }
        return menu
    }

    // MARK: Commit actions

    private static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func push() {
        let status = workspace.git
        if status.upstream == nil, let branch = status.branch, branch != "(detached)" {
            workspace.git(["push", "-u", "origin", branch], status: "Publishing \(branch)…")
        } else {
            workspace.git(["push"], status: "Pushing…")
        }
    }

    private func createBranch(at commit: String) {
        guard let name = Dialog.prompt("New Branch", detail: "It starts at \(commit.prefix(10)) and is checked out.", placeholder: "Branch name", button: "Create") else { return }
        workspace.git(["checkout", "-b", name, commit], status: "Creating \(name)…")
    }

    private func commitMenu(_ row: Int) -> NSMenu? {
        guard log.rows.indices.contains(row) else { return nil }
        let commit = log.rows[row]
        let menu = NSMenu()
        let ws = workspace
        if commit.isWIP {
            menu.add("Stash Changes") { ws.git(["stash", "push", "--include-untracked"], status: "Stashing…") }
            menu.add("Show Changes Pane") { ws.showTool(.sourceControl) }
            return menu
        }
        let short = String(commit.id.prefix(7))
        for ref in commit.refs where ref.kind == "local" {
            menu.add("Checkout \(ref.name)") { ws.git(["checkout", ref.name], status: "Checking out \(ref.name)…") }
        }
        menu.add("Checkout This Commit") { ws.git(["checkout", commit.id], status: "Checking out \(short)…") }
        menu.add("Create Branch Here…") { [weak self] in self?.createBranch(at: commit.id) }
        menu.add("Create Tag Here…") {
            if let name = Dialog.prompt("New Tag", detail: "On commit \(short)", placeholder: "Tag name", button: "Create") {
                ws.git(["tag", name, commit.id])
            }
        }
        menu.addSeparator()
        menu.add("Cherry-pick") { ws.git(["cherry-pick", commit.id], status: "Cherry-picking \(short)…") }
        menu.add("Revert") { ws.git(["revert", "--no-edit", commit.id], status: "Reverting \(short)…") }
        let branch = workspace.git.branchLabel
        menu.addSubmenu("Reset \(branch) to Here") { sub in
            sub.add("Soft — keep the changes staged") { ws.git(["reset", "--soft", commit.id]) }
            sub.add("Mixed — keep the changes unstaged") { ws.git(["reset", "--mixed", commit.id]) }
            sub.add("Hard — discard the changes…") {
                if Dialog.confirm("Reset \(branch) to \(short) and discard all changes?",
                                  "Uncommitted changes to tracked files will be lost. This cannot be undone.",
                                  button: "Reset and Discard", destructive: true) {
                    ws.git(["reset", "--hard", commit.id])
                }
            }
        }
        menu.addSeparator()
        menu.add("Copy Commit ID") { GitGraphPane.copy(commit.id) }
        menu.add("Copy Message") { GitGraphPane.copy(commit.subject) }
        return menu
    }
}
