import AppKit

private final class SearchFileItem {
    let file: SearchFile
    let matches: [SearchMatchItem]

    init(_ file: SearchFile) {
        self.file = file
        matches = file.matches.map { SearchMatchItem(path: file.path, match: $0) }
    }
}

private final class SearchMatchItem {
    let path: String
    let match: SearchMatch

    init(path: String, match: SearchMatch) {
        self.path = path
        self.match = match
    }
}

/// Find in Files.
final class SearchPane: Pane, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private let container = FlippedView()
    private let field = NSSearchField()
    private let caseButton = SearchPane.toggle("Aa", "Match case")
    private let wordButton = SearchPane.toggle("W", "Whole word")
    private let regexButton = SearchPane.toggle(".*", "Regular expression")
    private let status = makeLabel("", size: 11)
    private let outline = KeyOutlineView()
    private let scroll: NSScrollView
    private var items: [SearchFileItem] = []
    private var generation = 0

    private static func toggle(_ title: String, _ tip: String) -> NSButton {
        let b = NSButton(title: title, target: nil, action: nil)
        b.setButtonType(.pushOnPushOff)
        b.bezelStyle = .recessed
        b.controlSize = .small
        b.font = .monospacedSystemFont(ofSize: 10.5, weight: .medium)
        b.toolTip = tip
        return b
    }

    override init(workspace: WorkspaceController, ref: PaneRef) {
        scroll = ListStyle.scroll(outline)
        super.init(workspace: workspace, ref: ref)
        field.placeholderString = "Search in \(workspace.name)"
        field.sendsWholeSearchString = true
        field.target = self
        field.action = #selector(run)
        field.controlSize = .regular
        for b in [caseButton, wordButton, regexButton] {
            b.target = self
            b.action = #selector(run)
            container.addSubview(b)
        }
        ListStyle.configure(outline, rowHeight: 21)
        outline.indentationPerLevel = 10
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(clicked)
        outline.onReturn = { [weak self] in self?.openSelection() }
        container.addSubview(field)
        container.addSubview(status)
        container.addSubview(scroll)
        container.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(layoutViews), name: NSView.frameDidChangeNotification, object: container)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    override var view: NSView { container }
    override func focus() { view.window?.makeFirstResponder(field) }
    override func didShow() { layoutViews() }

    var resultCount: Int { items.reduce(0) { $0 + $1.matches.count } }

    /// Puts text in the field (for example the editor's selection) and searches.
    func search(for text: String) {
        field.stringValue = text
        run()
    }

    @objc private func layoutViews() {
        let b = container.bounds
        field.frame = NSRect(x: 10, y: 10, width: max(0, b.width - 20), height: 24)
        var x: CGFloat = 10
        for button in [caseButton, wordButton, regexButton] {
            button.sizeToFit()
            button.frame = NSRect(x: x, y: 40, width: max(30, button.frame.width), height: 20)
            x += button.frame.width + 4
        }
        status.frame = NSRect(x: x + 6, y: 43, width: max(0, b.width - x - 16), height: 15)
        scroll.frame = NSRect(x: 0, y: 68, width: b.width, height: max(0, b.height - 68))
    }

    override func applyTheme() {
        container.fill = T[.sidebarBg]
        status.textColor = T[.muted]
        scroll.scrollerKnobStyle = T.isDark ? .light : .dark
        outline.reloadData()
        outline.expandItem(nil, expandChildren: true)
    }

    @objc private func run() {
        let query = field.stringValue
        generation += 1
        let stamp = generation
        guard !query.isEmpty else {
            items = []
            status.stringValue = ""
            outline.reloadData()
            return
        }
        status.stringValue = "Searching…"
        let args: [String: Any] = [
            "root": workspace.path, "query": query,
            "case": caseButton.state == .on, "word": wordButton.state == .on, "regex": regexButton.state == .on,
        ]
        Core.async(SearchReply.self, "search.text", args) { [weak self] result in
            guard let self, self.generation == stamp else { return }
            switch result {
            case .success(let reply):
                self.items = reply.files.map(SearchFileItem.init)
                let files = reply.files.count
                self.status.stringValue = reply.matches == 0
                    ? "No results"
                    : "\(reply.matches)\(reply.truncated ? "+" : "") result\(reply.matches == 1 ? "" : "s") in \(files) file\(files == 1 ? "" : "s")"
            case .failure(let error):
                self.items = []
                self.status.stringValue = error.localizedDescription
            }
            self.outline.reloadData()
            // Opening thousands of rows at once is slow, so large result sets start closed.
            if self.items.count <= 200 { self.outline.expandItem(nil, expandChildren: true) }
        }
    }

    // MARK: Outline

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if item == nil { return items.count }
        return (item as? SearchFileItem)?.matches.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let file = item as? SearchFileItem { return file.matches[index] }
        return items[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        item is SearchFileItem
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        ThemedRowView()
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        let cell = ListStyle.cell(in: outlineView)
        if let file = item as? SearchFileItem {
            let name = NSMutableAttributedString(attributedString: ListStyle.text(file.file.rel.lastPathComponent, color: T[.sidebarFg], weight: .medium))
            let folder = file.file.rel.deletingLastPathComponent
            if !folder.isEmpty {
                name.append(ListStyle.text("  " + folder, color: T[.muted], size: 11.5))
            }
            let icon = symbolImage(FileIcon.symbol(for: file.file.rel, isDir: false), size: 11)?.tinted(T[.muted])
            cell.set(icon: icon, text: name, trailing: ListStyle.text("\(file.matches.count)", color: T[.muted], size: 11))
        } else if let match = item as? SearchMatchItem {
            let m = match.match
            let font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
            let line = NSMutableAttributedString(string: m.text, attributes: [
                .font: font, .foregroundColor: T[.sidebarFg].mixed(T[.sidebarBg], 0.15), .paragraphStyle: ListStyle.truncating,
            ])
            let range = NSRange(location: m.pre, length: m.mlen)
            if NSMaxRange(range) <= line.length {
                line.addAttributes([.backgroundColor: T[.accent].withAlphaComponent(0.35), .foregroundColor: T[.fg]], range: range)
            }
            cell.set(icon: nil, text: line, trailing: ListStyle.text("\(m.line)", color: T[.muted], size: 10.5))
        }
        return cell
    }

    @objc private func clicked() {
        open(row: outline.clickedRow)
    }

    private func openSelection() {
        open(row: outline.selectedRow)
    }

    private func open(row: Int) {
        guard row >= 0 else { return }
        let item = outline.item(atRow: row)
        if let match = item as? SearchMatchItem {
            workspace.openFile(match.path, line: match.match.line, column: match.match.col, select: match.match.len)
        } else if let file = item as? SearchFileItem {
            if outline.isItemExpanded(file) { outline.collapseItem(file) } else { outline.expandItem(file) }
        }
    }
}
