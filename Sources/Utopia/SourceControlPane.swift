import AppKit

/// Staging and committing: the working tree's changes, staged and unstaged.
final class SourceControlPane: Pane, NSTableViewDataSource, NSTableViewDelegate {
    private enum Row {
        case header(String, staged: Bool, count: Int)
        case file(GitFile, staged: Bool)
    }

    private let container = FlippedView()
    private let branchLabel = makeLabel("", size: 12, weight: .medium)
    private var syncButtons: [IconButton] = []
    private let messageScroll = PaneTextView.scrollableTextView()
    private var messageView: NSTextView { messageScroll.documentView as! NSTextView }
    private let commitButton = ActionButton(title: "Commit")
    private let hint = makeLabel("", size: 12)
    private let initButton = ActionButton(title: "Initialize Repository")
    private let table = KeyTableView()
    private let scroll: NSScrollView
    private var rows: [Row] = []

    override init(workspace: WorkspaceController, ref: PaneRef) {
        scroll = ListStyle.scroll(table)
        super.init(workspace: workspace, ref: ref)
        syncButtons = [
            IconButton(symbol: "arrow.triangle.2.circlepath", size: 12, tooltip: "Fetch") { [weak self] in self?.sync(["fetch", "--all", "--prune"], "Fetching…") },
            IconButton(symbol: "arrow.down", size: 12, tooltip: "Pull") { [weak self] in self?.sync(["pull"], "Pulling…") },
            IconButton(symbol: "arrow.up", size: 12, tooltip: "Push") { [weak self] in self?.push() },
        ]
        messageScroll.borderType = .noBorder
        messageScroll.hasVerticalScroller = true
        messageScroll.autohidesScrollers = true
        messageView.isRichText = false
        messageView.font = .systemFont(ofSize: 12.5)
        messageView.textContainerInset = NSSize(width: 4, height: 6)
        messageView.isAutomaticQuoteSubstitutionEnabled = false
        messageView.isAutomaticDashSubstitutionEnabled = false
        messageView.allowsUndo = true
        commitButton.onClick = { [weak self] in self?.commit() }
        commitButton.keyEquivalent = "\r"
        commitButton.keyEquivalentModifierMask = [.command]
        initButton.onClick = { [weak self] in self?.workspace.git(["init"], status: "Creating a repository…") }
        hint.alignment = .center
        hint.maximumNumberOfLines = 3
        hint.lineBreakMode = .byWordWrapping

        ListStyle.configure(table, rowHeight: 22)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.doubleAction = #selector(doubleClicked)
        table.menuProvider = { [weak self] row in self?.menu(forRow: row) }

        container.addSubview(branchLabel)
        syncButtons.forEach(container.addSubview)
        container.addSubview(messageScroll)
        container.addSubview(commitButton)
        container.addSubview(scroll)
        container.addSubview(hint)
        container.addSubview(initButton)
        container.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(layoutViews), name: NSView.frameDidChangeNotification, object: container)
        gitChanged()
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    override var view: NSView { container }
    override func focus() { view.window?.makeFirstResponder(messageView) }
    override func didShow() { layoutViews() }

    override var title: String {
        let n = workspace.git.changed.count
        return n > 0 ? "Changes (\(n))" : "Changes"
    }

    @objc private func layoutViews() {
        let b = container.bounds
        let repo = workspace.isRepo
        [branchLabel, messageScroll, commitButton, scroll].forEach { $0.isHidden = !repo }
        syncButtons.forEach { $0.isHidden = !repo }
        initButton.isHidden = repo
        hint.isHidden = repo && !rows.isEmpty
        if !repo {
            hint.frame = NSRect(x: 16, y: 40, width: max(0, b.width - 32), height: 50)
            initButton.sizeToFit()
            initButton.frame.origin = NSPoint(x: max(16, (b.width - initButton.frame.width) / 2), y: 96)
            return
        }
        var x = b.width - 8
        for button in syncButtons.reversed() {
            x -= 24
            button.frame = NSRect(x: x, y: 4, width: 24, height: 22)
        }
        branchLabel.frame = NSRect(x: 12, y: 7, width: max(0, x - 16), height: 16)
        messageScroll.frame = NSRect(x: 10, y: 32, width: max(0, b.width - 20), height: 64)
        commitButton.frame = NSRect(x: 10, y: 102, width: max(0, b.width - 20), height: 24)
        scroll.frame = NSRect(x: 0, y: 134, width: b.width, height: max(0, b.height - 134))
        hint.frame = NSRect(x: 16, y: 150, width: max(0, b.width - 32), height: 40)
    }

    override func applyTheme() {
        container.fill = T[.sidebarBg]
        branchLabel.textColor = T[.sidebarFg]
        hint.textColor = T[.muted]
        syncButtons.forEach { $0.contentTintColor = T[.muted] }
        messageView.backgroundColor = T[.inputBg]
        messageScroll.backgroundColor = T[.inputBg]
        messageView.textColor = T[.inputFg]
        messageView.insertionPointColor = T[.cursor]
        messageScroll.wantsLayer = true
        messageScroll.layer?.cornerRadius = 5
        messageScroll.layer?.borderWidth = 1
        messageScroll.layer?.borderColor = T[.inputBorder].cgColor
        scroll.scrollerKnobStyle = T.isDark ? .light : .dark
        table.reloadData()
    }

    // MARK: State

    override func gitChanged() {
        let status = workspace.git
        var label = status.branchLabel
        if let ahead = status.ahead, ahead > 0 { label += "  ↑\(ahead)" }
        if let behind = status.behind, behind > 0 { label += "  ↓\(behind)" }
        if status.repo, status.upstream == nil { label += "  (not published)" }
        branchLabel.stringValue = label
        let staged = status.changed.filter(\.hasStaged)
        let unstaged = status.changed.filter(\.hasUnstaged)
        var next: [Row] = []
        if !staged.isEmpty {
            next.append(.header("Staged", staged: true, count: staged.count))
            next += staged.map { .file($0, staged: true) }
        }
        if !unstaged.isEmpty {
            next.append(.header("Changes", staged: false, count: unstaged.count))
            next += unstaged.map { .file($0, staged: false) }
        }
        rows = next
        hint.stringValue = status.repo ? "No changes. The working tree is clean." : "This folder is not a git repository yet."
        table.reloadData()
        layoutViews()
        workspace.docks.forEach { $0.refreshTabs() }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { ThemedRowView() }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .file = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = ListStyle.cell(in: tableView)
        cell.accessory = nil
        switch rows[row] {
        case .header(let title, let staged, let count):
            cell.leftPadding = 10
            cell.set(icon: nil, text: ListStyle.text("\(title.uppercased())  \(count)", color: T[.muted], size: 11, weight: .semibold))
            let button = IconButton(symbol: staged ? "minus" : "plus", size: 11, tooltip: staged ? "Unstage All" : "Stage All") { [weak self] in
                self?.workspace.git(staged ? ["reset", "-q"] : ["add", "-A"])
            }
            button.contentTintColor = T[.muted]
            cell.accessory = button
        case .file(let file, let staged):
            cell.leftPadding = 10
            let letter = file.conflict ? "!" : file.isUntracked ? "U" : (staged ? file.x : file.y)
            let color = SourceControlPane.color(for: letter)
            let text = NSMutableAttributedString(attributedString: ListStyle.text(file.path.lastPathComponent, color: T[.sidebarFg]))
            let folder = file.path.hasSuffix("/") ? "" : file.path.deletingLastPathComponent
            if !folder.isEmpty { text.append(ListStyle.text("  " + folder, color: T[.muted], size: 11.5)) }
            let icon = symbolImage(FileIcon.symbol(for: file.path, isDir: file.path.hasSuffix("/")), size: 11)?.tinted(T[.muted])
            cell.set(icon: icon, text: text, trailing: ListStyle.text(letter, color: color, size: 11, weight: .bold))
            let button = IconButton(symbol: staged ? "minus" : "plus", size: 11, tooltip: staged ? "Unstage" : "Stage") { [weak self] in
                self?.toggleStage(file, staged: staged)
            }
            button.contentTintColor = T[.muted]
            cell.accessory = button
        }
        return cell
    }

    static func color(for letter: String) -> NSColor {
        switch letter {
        case "A": return T[.added]
        case "D": return T[.deleted]
        case "U", "?": return T[.untracked]
        case "!": return T[.conflict]
        default: return T[.modified]
        }
    }

    private func file(at row: Int) -> (GitFile, Bool)? {
        guard rows.indices.contains(row), case .file(let f, let staged) = rows[row] else { return nil }
        return (f, staged)
    }

    @objc private func clicked() {
        guard let (file, staged) = file(at: table.clickedRow), !file.path.hasSuffix("/") else { return }
        let mode = staged ? "staged" : (file.isUntracked ? "untracked" : "work")
        workspace.openDiff(.diff(mode: mode, path: file.path))
    }

    @objc private func doubleClicked() {
        guard let (file, _) = file(at: table.clickedRow) else { return }
        workspace.openFile(workspace.gitRoot.appendingPath(file.path))
    }

    private func menu(forRow row: Int) -> NSMenu? {
        guard let (file, staged) = file(at: row) else { return nil }
        let menu = NSMenu()
        menu.add(staged ? "Unstage" : "Stage") { [weak self] in self?.toggleStage(file, staged: staged) }
        menu.add("Open File") { [weak self] in
            guard let self else { return }
            self.workspace.openFile(self.workspace.gitRoot.appendingPath(file.path))
        }
        if !staged {
            menu.addSeparator()
            menu.add(file.isUntracked ? "Move to Trash…" : "Discard Changes…") { [weak self] in self?.discard(file) }
        }
        return menu
    }

    // MARK: Actions

    private func toggleStage(_ file: GitFile, staged: Bool) {
        workspace.git(staged ? ["reset", "-q", "--", file.path] : ["add", "--", file.path])
    }

    private func discard(_ file: GitFile) {
        let name = file.path.lastPathComponent
        if file.isUntracked {
            guard Dialog.confirm("Move “\(name)” to the Trash?", "It is not tracked by git, so the Trash is the only copy.", button: "Move to Trash") else { return }
            let target = workspace.gitRoot.appendingPath(file.path.hasSuffix("/") ? String(file.path.dropLast()) : file.path)
            do {
                try FileManager.default.trashItem(at: URL(fileURLWithPath: target), resultingItemURL: nil)
            } catch {
                Dialog.error("\(name) could not be moved to the Trash", error.localizedDescription, in: view.window)
            }
            workspace.refreshGit()
        } else {
            guard Dialog.confirm("Discard the changes to “\(name)”?", "This cannot be undone: the file goes back to its last staged or committed state.",
                                 button: "Discard Changes", destructive: true) else { return }
            workspace.git(["checkout", "--", file.path])
        }
    }

    private func commit() {
        let message = messageView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else {
            NSSound.beep()
            focus()
            return
        }
        let changed = workspace.git.changed
        guard !changed.isEmpty else { return }
        if changed.contains(where: \.hasStaged) {
            runCommit(message)
        } else {
            guard Dialog.confirm("Nothing is staged", "Stage every change and commit them all?", button: "Stage All and Commit") else { return }
            workspace.git(["add", "-A"]) { [weak self] result in
                if result.ok { self?.runCommit(message) }
            }
        }
    }

    private func runCommit(_ message: String) {
        workspace.git(["commit", "-m", message], status: "Committing…") { [weak self] result in
            if result.ok { self?.messageView.string = "" }
        }
    }

    private func sync(_ args: [String], _ message: String) {
        workspace.git(args, status: message)
    }

    private func push() {
        let status = workspace.git
        if status.upstream == nil, let branch = status.branch, branch != "(detached)" {
            workspace.git(["push", "-u", "origin", branch], status: "Publishing \(branch)…")
        } else {
            workspace.git(["push"], status: "Pushing…")
        }
    }
}
