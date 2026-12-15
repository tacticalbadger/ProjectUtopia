import AppKit

/// A table row that draws its selection in the theme's colours.
final class ThemedRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let color = T[.listActiveBg]
        (isEmphasized ? color : color.withAlphaComponent(0.55)).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 0.5), xRadius: 4, yRadius: 4).fill()
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override func drawBackground(in dirtyRect: NSRect) {}
}

/// A list row drawn by hand: an icon, a line of text and a short note at the right.
final class RowCell: NSView {
    var icon: NSImage?
    var text = NSAttributedString()
    var trailing: NSAttributedString?
    var leftPadding: CGFloat = 4
    /// An optional control at the right edge, such as a stage button.
    var accessory: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let accessory { addSubview(accessory) }
            needsLayout = true
        }
    }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        accessory?.frame = NSRect(x: bounds.width - 28, y: (bounds.height - 20) / 2, width: 22, height: 20)
    }

    func set(icon: NSImage?, text: NSAttributedString, trailing: NSAttributedString? = nil) {
        self.icon = icon
        self.text = text
        self.trailing = trailing
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        var x = leftPadding
        if let icon {
            let size = icon.size
            icon.drawUpright(in: NSRect(x: x + (16 - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height))
            x += 21
        }
        var right = bounds.width - (accessory == nil ? 8 : 32)
        if let trailing {
            let size = trailing.size()
            trailing.draw(at: NSPoint(x: right - size.width, y: (bounds.height - size.height) / 2))
            right -= size.width + 8
        }
        let height = text.size().height
        text.draw(with: NSRect(x: x, y: (bounds.height - height) / 2, width: max(0, right - x), height: height + 2),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

enum ListStyle {
    static let truncating: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return style
    }()

    static func text(_ string: String, color: NSColor, size: CGFloat = 12.5, weight: NSFont.Weight = .regular) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color,
            .paragraphStyle: truncating,
        ])
    }

    /// Sets a table up as a plain, single-column, headerless list.
    static func configure(_ table: NSTableView, rowHeight: CGFloat = 22) {
        table.headerView = nil
        table.rowHeight = rowHeight
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.style = .plain
        table.allowsEmptySelection = true
        table.focusRingType = .none
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        if table.tableColumns.isEmpty {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
            column.resizingMask = .autoresizingMask
            column.minWidth = 40
            table.addTableColumn(column)
            if let outline = table as? NSOutlineView { outline.outlineTableColumn = column }
        }
    }

    static func scroll(_ table: NSTableView) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        return scroll
    }

    static func cell(in table: NSTableView) -> RowCell {
        let id = NSUserInterfaceItemIdentifier("row")
        if let reused = table.makeView(withIdentifier: id, owner: nil) as? RowCell { return reused }
        let cell = RowCell()
        cell.identifier = id
        return cell
    }
}

extension NSTableView {
    /// Keeps a single-column list exactly as wide as the space it is shown in.
    func fitSingleColumn() {
        guard tableColumns.count == 1, let column = tableColumns.first, let clip = enclosingScrollView?.contentView else { return }
        let width = clip.bounds.width
        if width > 0, abs(column.width - width) > 0.5 { column.width = width }
    }
}

/// An outline view that reports Return and Delete, and asks for a menu per row.
final class KeyOutlineView: NSOutlineView {
    var onReturn: (() -> Void)?
    var onDelete: (() -> Void)?
    var menuProvider: ((Int) -> NSMenu?)?

    override func viewWillDraw() {
        fitSingleColumn()
        super.viewWillDraw()
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: onReturn?()
        case 51 where event.modifierFlags.contains(.command): onDelete?()
        default: super.keyDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if row >= 0, !selectedRowIndexes.contains(row) {
            selectRowIndexes([row], byExtendingSelection: false)
        }
        return paneMenu(adding: menuProvider?(row))
    }
}

/// A table view with the same extras.
final class KeyTableView: NSTableView {
    var onReturn: (() -> Void)?
    var menuProvider: ((Int) -> NSMenu?)?

    override func viewWillDraw() {
        fitSingleColumn()
        super.viewWillDraw()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 { onReturn?() } else { super.keyDown(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if row >= 0, !selectedRowIndexes.contains(row) {
            selectRowIndexes([row], byExtendingSelection: false)
        }
        return paneMenu(adding: menuProvider?(row))
    }
}

enum FileIcon {
    /// An SF Symbol standing for a kind of file.
    static func symbol(for name: String, isDir: Bool) -> String {
        if isDir { return "folder.fill" }
        switch name.pathExtension.lowercased() {
        case "swift": return "swift"
        case "md", "markdown", "txt", "rst": return "doc.plaintext"
        case "json", "yaml", "yml", "toml", "plist", "xml", "ini", "conf", "lock": return "doc.badge.gearshape"
        case "png", "jpg", "jpeg", "gif", "svg", "icns", "webp", "heic", "ico": return "photo"
        case "sh", "zsh", "bash", "fish", "command": return "terminal"
        case "zip", "gz", "tar", "dmg", "vsix": return "doc.zipper"
        case "html", "htm", "css", "scss": return "globe"
        case "pdf": return "doc.richtext"
        case "": return "doc"
        default: return "chevron.left.forwardslash.chevron.right"
        }
    }
}
