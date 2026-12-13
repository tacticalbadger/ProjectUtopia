import AppKit

struct PaletteItem {
    var title: String
    var subtitle: String = ""
    var symbol: String?
    var hint: String = ""
    /// Runs as the row is highlighted, for live previews.
    var preview: (() -> Void)?
    var action: () -> Void
}

private final class PaletteBackdrop: FlippedView {
    var onClick: (() -> Void)?
    override func mouseDown(with event: NSEvent) { onClick?() }
}

/// The floating list behind Quick Open, the command palette, the workspace
/// switcher and the theme picker.
final class PaletteController: NSObject, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private var backdrop: PaletteBackdrop?
    private let box = FlippedView()
    private let field = NSTextField()
    private let table = KeyTableView()
    private let scroll: NSScrollView
    private let separator = FlippedView()
    private var items: [PaletteItem] = []
    private var provider: ((String) -> [PaletteItem])?
    private var search: ((String, @escaping ([PaletteItem]) -> Void) -> Void)?
    private var searchStamp = 0
    private var onCancel: (() -> Void)?
    private weak var previousResponder: NSResponder?
    private static let rowHeight: CGFloat = 30
    private static let maxRows = 12

    var isVisible: Bool { backdrop != nil }

    override init() {
        scroll = ListStyle.scroll(table)
        super.init()
        box.wantsLayer = true
        box.layer?.cornerRadius = 10
        box.layer?.borderWidth = 1
        box.shadow = {
            let s = NSShadow()
            s.shadowBlurRadius = 24
            s.shadowOffset = NSSize(width: 0, height: -8)
            s.shadowColor = NSColor.black.withAlphaComponent(0.45)
            return s
        }()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 15)
        field.delegate = self
        field.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        ListStyle.configure(table, rowHeight: PaletteController.rowHeight)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.refusesFirstResponder = true
        box.addSubview(field)
        box.addSubview(separator)
        box.addSubview(scroll)
    }

    func show(in host: NSView, placeholder: String, initial: String = "", onCancel: (() -> Void)? = nil,
              provider: @escaping (String) -> [PaletteItem]) {
        dismiss(cancelled: false)
        self.provider = provider
        self.onCancel = onCancel
        previousResponder = host.window?.firstResponder
        let back = PaletteBackdrop()
        back.frame = host.bounds
        back.autoresizingMask = [.width, .height]
        back.onClick = { [weak self] in self?.dismiss(cancelled: true) }
        host.addSubview(back)
        back.addSubview(box)
        backdrop = back
        let theme = T
        box.layer?.backgroundColor = theme[.sidebarBg].mixed(theme[.fg], 0.04).cgColor
        box.layer?.borderColor = theme[.border].cgColor
        separator.fill = theme[.border]
        field.textColor = theme[.fg]
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
            .foregroundColor: theme[.muted], .font: NSFont.systemFont(ofSize: 15),
        ])
        field.stringValue = initial
        refresh()
        host.window?.makeFirstResponder(field)
        field.currentEditor()?.selectedRange = NSRange(location: (initial as NSString).length, length: 0)
    }

    /// As `show`, for lists that take time to find: `search` is given what is
    /// typed and calls back with the items when it has them.
    func showAsync(in host: NSView, placeholder: String, search: @escaping (String, @escaping ([PaletteItem]) -> Void) -> Void) {
        show(in: host, placeholder: placeholder) { _ in [] }
        self.search = search
        refresh()
    }

    func dismiss(cancelled: Bool) {
        guard let back = backdrop else { return }
        let window = back.window
        backdrop = nil
        back.removeFromSuperview()
        provider = nil
        search = nil
        searchStamp += 1
        items = []
        let cancel = onCancel
        onCancel = nil
        if cancelled { cancel?() }
        if let previousResponder, let window, window.firstResponder === window || window.firstResponder is NSText {
            window.makeFirstResponder(previousResponder)
        }
    }

    /// Replaces what is typed in the field, as if the user had typed it.
    func setQuery(_ text: String) {
        guard isVisible else { return }
        field.stringValue = text
        refresh()
    }

    private func refresh() {
        if let search {
            searchStamp += 1
            let stamp = searchStamp
            search(field.stringValue) { [weak self] found in
                guard let self, self.searchStamp == stamp, self.isVisible else { return }
                self.items = found
                self.table.reloadData()
                if !found.isEmpty { self.table.selectRowIndexes([0], byExtendingSelection: false) }
                self.layout()
            }
            return
        }
        items = provider?(field.stringValue) ?? []
        table.reloadData()
        if !items.isEmpty {
            table.selectRowIndexes([0], byExtendingSelection: false)
            table.scrollRowToVisible(0)
        }
        layout()
    }

    private func layout() {
        guard let back = backdrop else { return }
        let width = min(640, max(280, back.bounds.width - 40))
        let rows = CGFloat(min(items.count, PaletteController.maxRows))
        let listHeight = rows * PaletteController.rowHeight
        let height = 44 + (rows > 0 ? listHeight + 7 : 0)
        box.frame = NSRect(x: ((back.bounds.width - width) / 2).rounded(), y: 64, width: width, height: height)
        field.frame = NSRect(x: 14, y: 11, width: width - 28, height: 22)
        separator.frame = NSRect(x: 0, y: 43, width: width, height: rows > 0 ? 1 : 0)
        scroll.frame = NSRect(x: 0, y: 47, width: width, height: listHeight)
    }

    private func move(_ delta: Int) {
        guard !items.isEmpty else { return }
        let next = min(max(table.selectedRow + delta, 0), items.count - 1)
        table.selectRowIndexes([next], byExtendingSelection: false)
        table.scrollRowToVisible(next)
        items[next].preview?()
    }

    private func run(_ row: Int) {
        guard items.indices.contains(row) else { return }
        let action = items[row].action
        dismiss(cancelled: false)
        action()
    }

    @objc private func clicked() {
        run(table.clickedRow)
    }

    // MARK: Field

    func controlTextDidChange(_ obj: Notification) {
        refresh()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.insertNewline(_:)): run(table.selectedRow)
        case #selector(NSResponder.cancelOperation(_:)): dismiss(cancelled: true)
        case #selector(NSResponder.moveToBeginningOfDocument(_:)), #selector(NSResponder.scrollPageUp(_:)): move(-PaletteController.maxRows)
        case #selector(NSResponder.moveToEndOfDocument(_:)), #selector(NSResponder.scrollPageDown(_:)): move(PaletteController.maxRows)
        default: return false
        }
        return true
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = ThemedRowView()
        view.isEmphasized = true
        return view
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = items[row]
        let cell = ListStyle.cell(in: tableView)
        cell.leftPadding = 14
        let text = NSMutableAttributedString(attributedString: ListStyle.text(item.title, color: T[.fg], size: 13))
        if !item.subtitle.isEmpty {
            text.append(ListStyle.text("   " + item.subtitle, color: T[.muted], size: 11.5))
        }
        let icon = item.symbol.flatMap { symbolImage($0, size: 12)?.tinted(T[.muted]) }
        let hint = item.hint.isEmpty ? nil : ListStyle.text(item.hint, color: T[.muted], size: 11.5)
        cell.set(icon: icon, text: text, trailing: hint)
        return cell
    }
}

/// True when the letters of `query` appear in `text` in order, ignoring case.
func fuzzyMatches(_ query: String, _ text: String) -> Bool {
    if query.isEmpty { return true }
    var remaining = Substring(text.lowercased())
    for ch in query.lowercased() where !ch.isWhitespace {
        guard let i = remaining.firstIndex(of: ch) else { return false }
        remaining = remaining[remaining.index(after: i)...]
    }
    return true
}

/// Orders matches so that names starting with the query come first.
func fuzzyRank(_ query: String, _ text: String) -> Int {
    let q = query.lowercased()
    let t = text.lowercased()
    if t == q { return 0 }
    if t.hasPrefix(q) { return 1 }
    if t.contains(q) { return 2 }
    return 3
}
