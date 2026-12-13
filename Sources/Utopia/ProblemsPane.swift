import AppKit

private final class ProblemFile {
    let uri: String
    let path: String
    let items: [ProblemItem]

    init(uri: String, diagnostics: [Diagnostic]) {
        self.uri = uri
        path = LSP.path(uri) ?? uri
        items = diagnostics.map { ProblemItem(uri: uri, diagnostic: $0) }
    }
}

private final class ProblemItem {
    let uri: String
    let diagnostic: Diagnostic

    init(uri: String, diagnostic: Diagnostic) {
        self.uri = uri
        self.diagnostic = diagnostic
    }
}

/// Every problem the language servers and extensions have reported, by file.
final class ProblemsPane: Pane, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private let container = FlippedView()
    private let summary = makeLabel("", size: 11.5)
    private let outline = KeyOutlineView()
    private let scroll: NSScrollView
    private var files: [ProblemFile] = []
    private let reloadDebounce = Debouncer(0.15)

    override init(workspace: WorkspaceController, ref: PaneRef) {
        scroll = ListStyle.scroll(outline)
        super.init(workspace: workspace, ref: ref)
        ListStyle.configure(outline, rowHeight: 22)
        outline.indentationPerLevel = 10
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(clicked)
        outline.onReturn = { [weak self] in self?.open(row: self?.outline.selectedRow ?? -1) }
        container.addSubview(summary)
        container.addSubview(scroll)
        container.postsFrameChangedNotifications = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(layoutViews), name: NSView.frameDidChangeNotification, object: container)
        center.addObserver(self, selector: #selector(changed(_:)), name: .diagnosticsChanged, object: nil)
        reload()
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    override var view: NSView { container }
    override func focus() { view.window?.makeFirstResponder(outline) }
    override func didShow() { layoutViews() }

    override var title: String {
        let c = workspace.intelligence.counts
        let n = c.errors + c.warnings
        return n > 0 ? "Problems (\(n))" : "Problems"
    }

    @objc private func layoutViews() {
        let b = container.bounds
        summary.frame = NSRect(x: 12, y: 7, width: max(0, b.width - 24), height: 16)
        scroll.frame = NSRect(x: 0, y: 28, width: b.width, height: max(0, b.height - 28))
    }

    override func applyTheme() {
        container.fill = T[.panelBg]
        summary.textColor = T[.muted]
        scroll.scrollerKnobStyle = T.isDark ? .light : .dark
        outline.reloadData()
        outline.expandItem(nil, expandChildren: true)
    }

    @objc private func changed(_ note: Notification) {
        guard let source = note.object as? WorkspaceController, source === workspace else { return }
        reloadDebounce.call { [weak self] in self?.reload() }
    }

    private func reload() {
        let intelligence = workspace.intelligence
        files = intelligence.allDiagnostics.map { ProblemFile(uri: $0.uri, diagnostics: $0.items) }
        let c = intelligence.counts
        let servers = intelligence.running
        if files.isEmpty {
            summary.stringValue = servers.isEmpty
                ? "No problems. No language server is running for the files that are open."
                : "No problems reported by \(servers.joined(separator: ", "))."
        } else {
            summary.stringValue = "\(c.errors) error\(c.errors == 1 ? "" : "s"), \(c.warnings) warning\(c.warnings == 1 ? "" : "s") in \(files.count) file\(files.count == 1 ? "" : "s")"
        }
        outline.reloadData()
        outline.expandItem(nil, expandChildren: true)
        workspace.paneChanged(self)
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if item == nil { return files.count }
        return (item as? ProblemFile)?.items.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let file = item as? ProblemFile { return file.items[index] }
        return files[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { item is ProblemFile }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { ThemedRowView() }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        let cell = ListStyle.cell(in: outlineView)
        cell.accessory = nil
        if let file = item as? ProblemFile {
            let relative = file.path.relative(to: workspace.path)
            let text = NSMutableAttributedString(attributedString: ListStyle.text(relative.lastPathComponent, color: T[.fg], weight: .medium))
            let folder = relative.deletingLastPathComponent
            if !folder.isEmpty { text.append(ListStyle.text("  " + folder, color: T[.muted], size: 11.5)) }
            let icon = symbolImage(FileIcon.symbol(for: file.path, isDir: false), size: 11)?.tinted(T[.muted])
            cell.set(icon: icon, text: text, trailing: ListStyle.text("\(file.items.count)", color: T[.muted], size: 11))
        } else if let problem = item as? ProblemItem {
            let d = problem.diagnostic
            let text = NSMutableAttributedString(attributedString: ListStyle.text(d.message.replacingOccurrences(of: "\n", with: " "), color: T[.fg], size: 12))
            let tail = [d.source, d.code].filter { !$0.isEmpty }.joined(separator: " ")
            if !tail.isEmpty { text.append(ListStyle.text("  " + tail, color: T[.muted], size: 11)) }
            cell.set(icon: symbolImage(d.symbol, size: 11)?.tinted(d.color), text: text,
                     trailing: ListStyle.text("\(d.line + 1):\(d.character + 1)", color: T[.muted], size: 11))
        }
        return cell
    }

    @objc private func clicked() {
        open(row: outline.clickedRow)
    }

    private func open(row: Int) {
        guard row >= 0 else { return }
        let item = outline.item(atRow: row)
        if let problem = item as? ProblemItem {
            let d = problem.diagnostic
            workspace.intelligence.open(uri: problem.uri, range: [
                "start": LSP.position(d.line, d.character), "end": LSP.position(d.endLine, d.endCharacter),
            ])
        } else if let file = item as? ProblemFile {
            if outline.isItemExpanded(file) { outline.collapseItem(file) } else { outline.expandItem(file) }
        }
    }
}

/// What language servers, extensions and debugged programs print.
final class OutputPane: Pane {
    private let container = FlippedView()
    private let picker = NSPopUpButton(frame: .zero, pullsDown: false)
    private let clearButton = ActionButton(title: "Clear")
    private let scroll: NSScrollView
    private let text: NSTextView
    private var channel = ""
    private var shownLength = 0

    override init(workspace: WorkspaceController, ref: PaneRef) {
        (scroll, text) = DiffRenderer.makeView()
        super.init(workspace: workspace, ref: ref)
        picker.controlSize = .small
        picker.font = .systemFont(ofSize: 11.5)
        picker.target = self
        picker.action = #selector(picked)
        clearButton.onClick = { [weak self] in
            guard let self else { return }
            self.workspace.intelligence.output.clear(self.channel)
        }
        [picker, clearButton, scroll].forEach(container.addSubview)
        container.postsFrameChangedNotifications = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(layoutViews), name: NSView.frameDidChangeNotification, object: container)
        center.addObserver(self, selector: #selector(changed(_:)), name: .outputChanged, object: workspace.intelligence.output)
        reloadChannels()
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    override var view: NSView { container }
    override func focus() { view.window?.makeFirstResponder(text) }
    override func didShow() { layoutViews(); reloadChannels() }

    @objc private func layoutViews() {
        let b = container.bounds
        clearButton.sizeToFit()
        picker.frame = NSRect(x: 10, y: 5, width: min(260, max(100, b.width - clearButton.frame.width - 40)), height: 22)
        clearButton.frame.origin = NSPoint(x: b.width - clearButton.frame.width - 10, y: 4)
        scroll.frame = NSRect(x: 0, y: 32, width: b.width, height: max(0, b.height - 32))
    }

    override func applyTheme() {
        container.fill = T[.panelBg]
        DiffRenderer.style(scroll, text)
        text.backgroundColor = T[.panelBg]
        scroll.backgroundColor = T[.panelBg]
        show(full: true)
    }

    /// Shows a channel, for "Show Output" commands.
    func select(_ name: String) {
        channel = name
        reloadChannels()
    }

    private func reloadChannels() {
        let names = workspace.intelligence.output.order
        picker.removeAllItems()
        picker.addItems(withTitles: names.isEmpty ? ["Nothing has been printed yet"] : names)
        if !names.contains(channel) { channel = names.last ?? "" }
        if !channel.isEmpty { picker.selectItem(withTitle: channel) }
        show(full: true)
    }

    @objc private func picked() {
        channel = picker.titleOfSelectedItem ?? ""
        show(full: true)
    }

    @objc private func changed(_ note: Notification) {
        let name = note.userInfo?["channel"] as? String ?? ""
        if !workspace.intelligence.output.order.contains(channel) || picker.itemTitles != workspace.intelligence.output.order {
            reloadChannels()
        } else if name == channel {
            show(full: false)
        }
    }

    private func show(full: Bool) {
        let contents = workspace.intelligence.output.contents(channel)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular), .foregroundColor: T[.fg],
        ]
        guard let storage = text.textStorage else { return }
        let atEnd = scroll.contentView.bounds.maxY >= (scroll.documentView?.frame.height ?? 0) - 30
        let length = (contents as NSString).length
        if !full, length >= shownLength, storage.length == shownLength {
            // Only what is new is added, so long logs stay quick.
            storage.append(NSAttributedString(string: (contents as NSString).substring(from: shownLength), attributes: attributes))
        } else {
            storage.setAttributedString(NSAttributedString(string: contents, attributes: attributes))
        }
        shownLength = length
        if atEnd || full { text.scrollToEndOfDocument(nil) }
    }
}
