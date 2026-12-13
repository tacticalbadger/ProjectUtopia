import AppKit

/// Views in the title bar strip that take clicks themselves. Anything else
/// there drags the window.
protocol TitlebarInteractive: NSView {}

extension IconButton: TitlebarInteractive {}

struct WorkspaceTabInfo {
    let id: String
    let name: String
    let path: String
    let branch: String
    let changes: Int
    let unsaved: Bool
    let active: Bool
    let index: Int
}

/// A stable number for a name, so a workspace keeps its colour between runs.
private func stableHash(_ text: String) -> Int {
    var h: UInt32 = 5381
    for byte in text.utf8 { h = (h &* 33) ^ UInt32(byte) }
    return Int(h & 0x7fff_ffff)
}

// MARK: - Workspace bar

/// The workspace switcher: one tab per open workspace. It lies along the top
/// of the window, or stands at the left or right edge.
final class WorkspaceBarView: FlippedView {
    weak var controller: MainWindowController?
    var vertical = false { didSet { needsLayout = true } }
    private var tabs: [WorkspaceTab] = []
    private lazy var addButton: IconButton = IconButton(symbol: "plus", size: 12, tooltip: "Open another folder or repository") { [weak self] in
        guard let self else { return }
        self.controller?.showAddMenu(from: self.addButton)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(addButton)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { !vertical }

    func reload(_ infos: [WorkspaceTabInfo]) {
        tabs.forEach { $0.removeFromSuperview() }
        tabs = infos.map { info in
            let tab = WorkspaceTab(info: info, bar: self)
            addSubview(tab)
            return tab
        }
        addButton.contentTintColor = T[.titleFg]
        needsLayout = true
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard vertical else { return }
        T[.sidebarBg].setFill()
        bounds.fill()
    }

    override func layout() {
        super.layout()
        if vertical {
            var y: CGFloat = 8
            for tab in tabs {
                tab.vertical = true
                tab.frame = NSRect(x: 6, y: y, width: max(0, bounds.width - 12), height: 42)
                y += 44
            }
            addButton.frame = NSRect(x: 10, y: y + 4, width: 26, height: 24)
        } else {
            let available = max(0, bounds.width - 32)
            let width = tabs.isEmpty ? 0 : min(220, max(64, (available / CGFloat(tabs.count)).rounded(.down)))
            var x: CGFloat = 0
            for tab in tabs {
                tab.vertical = false
                tab.frame = NSRect(x: x, y: 3, width: width - 4, height: max(0, bounds.height - 6))
                x += width
            }
            addButton.frame = NSRect(x: min(x + 2, max(0, bounds.width - 26)), y: (bounds.height - 22) / 2, width: 24, height: 22)
        }
    }
}

final class WorkspaceTab: NSView, TitlebarInteractive {
    let info: WorkspaceTabInfo
    private weak var bar: WorkspaceBarView?
    var vertical = false { didSet { needsDisplay = true } }
    private var hovering = false
    private var tracking: NSTrackingArea?

    init(info: WorkspaceTabInfo, bar: WorkspaceBarView) {
        self.info = info
        self.bar = bar
        super.init(frame: .zero)
        let number = info.index < 9 ? "  (⌘\(info.index + 1))" : ""
        toolTip = info.path.abbreviatingTilde + number
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    private var closeRect: NSRect {
        NSRect(x: bounds.width - 21, y: vertical ? 6 : (bounds.height - 16) / 2, width: 16, height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = T
        let base = vertical ? theme[.sidebarBg] : theme[.titleBg]
        let ink = vertical ? theme[.sidebarFg] : theme[.titleFg]
        let shape = NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6)
        if info.active {
            theme[.bg].mixed(theme[.fg], theme.isDark ? 0.06 : 0.0).setFill()
            shape.fill()
            theme[.border].setStroke()
            shape.lineWidth = 1
            shape.stroke()
        } else if hovering {
            base.mixed(theme[.fg], 0.08).setFill()
            shape.fill()
        }

        let chip: CGFloat = vertical ? 24 : 18
        let chipRect = NSRect(x: 7, y: (bounds.height - chip) / 2, width: chip, height: chip)
        let color = Theme.lane(stableHash(info.name))
        color.withAlphaComponent(info.active ? 1 : 0.75).setFill()
        NSBezierPath(roundedRect: chipRect, xRadius: chip * 0.28, yRadius: chip * 0.28).fill()
        let initial = String(info.name.prefix(1)).uppercased() as NSString
        let chipFont = NSFont.systemFont(ofSize: vertical ? 12.5 : 10.5, weight: .bold)
        let chipAttributes: [NSAttributedString.Key: Any] = [.font: chipFont, .foregroundColor: color.isDarkColor ? NSColor.white : NSColor.black]
        let letter = initial.size(withAttributes: chipAttributes)
        initial.draw(at: NSPoint(x: chipRect.midX - letter.width / 2, y: chipRect.midY - letter.height / 2), withAttributes: chipAttributes)

        let textX = chipRect.maxX + 7
        let textWidth = max(0, bounds.width - textX - 24)
        let nameColor = info.active ? theme[.fg] : ink.mixed(base, 0.2)
        let name = NSMutableAttributedString(attributedString: ListStyle.text(info.name, color: nameColor, size: 12, weight: info.active ? .semibold : .regular))
        var detail = info.branch
        if info.changes > 0 { detail += detail.isEmpty ? "\(info.changes) changed" : "  •\(info.changes)" }
        if vertical {
            name.draw(with: NSRect(x: textX, y: 5, width: textWidth, height: 16), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            ListStyle.text(detail.isEmpty ? info.path.abbreviatingTilde : detail, color: theme[.muted], size: 10.5)
                .draw(with: NSRect(x: textX, y: 22, width: textWidth, height: 14), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        } else {
            if !detail.isEmpty, bounds.width > 150 {
                name.append(ListStyle.text("  " + detail, color: theme[.muted], size: 10.5))
            }
            let height = name.size().height
            name.draw(with: NSRect(x: textX, y: (bounds.height - height) / 2, width: textWidth, height: height + 2),
                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }

        let r = closeRect
        if hovering {
            if let x = symbolImage("xmark", size: 8, weight: .semibold)?.tinted(ink) {
                x.drawUpright(in: NSRect(x: r.midX - x.size.width / 2, y: r.midY - x.size.height / 2, width: x.size.width, height: x.size.height))
            }
        } else if info.unsaved {
            ink.setFill()
            NSBezierPath(ovalIn: NSRect(x: r.midX - 3, y: r.midY - 3, width: 6, height: 6)).fill()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let start = convert(event.locationInWindow, from: nil)
        let closing = closeRect.contains(start)
        while let e = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            guard e.type == .leftMouseUp else { continue }
            let end = convert(e.locationInWindow, from: nil)
            guard bounds.contains(end) else { break }
            if closing && closeRect.contains(end) {
                bar?.controller?.closeWorkspace(info.id)
            } else if !closing {
                bar?.controller?.switchTo(info.id)
            }
            break
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let controller = bar?.controller else { return }
        let menu = NSMenu()
        let info = self.info
        menu.add("Close Workspace") { controller.closeWorkspace(info.id) }
        menu.add("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: info.path)]) }
        menu.add("Copy Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(info.path, forType: .string)
        }
        menu.addSeparator()
        menu.add("Remove from Utopia") { controller.forgetWorkspace(info.id) }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
}

// MARK: - Top bar

/// The strip across the top of the window, beside the traffic lights.
final class TopBarView: FlippedView {
    let workspaceBar = WorkspaceBarView()
    private let titleLabel = makeLabel("", size: 12.5, weight: .semibold)
    private var buttons: [IconButton] = []
    weak var controller: MainWindowController?
    var showsWorkspaces = true { didSet { needsLayout = true } }
    var leadingInset: CGFloat = 82 { didSet { needsLayout = true } }
    var title = "" { didSet { titleLabel.stringValue = title } }

    init(controller: MainWindowController) {
        self.controller = controller
        super.init(frame: .zero)
        workspaceBar.controller = controller
        titleLabel.alignment = .center
        addSubview(titleLabel)
        addSubview(workspaceBar)
        buttons = [
            IconButton(symbol: "rectangle.stack", size: 13, tooltip: "Switch workspace (⌃R)") { [weak controller] in controller?.showWorkspaceSwitcher() },
            IconButton(symbol: "magnifyingglass", size: 13, tooltip: "Open a file by name (⌘P)") { [weak controller] in controller?.showQuickOpen() },
            IconButton(symbol: "command", size: 13, tooltip: "Command palette (⇧⌘P)") { [weak controller] in controller?.showCommandPalette() },
            IconButton(symbol: "gearshape", size: 13, tooltip: "Settings (⌘,)") { [weak controller] in controller?.showPane(.settings) },
        ]
        buttons.forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        T[.titleBg].setFill()
        bounds.fill()
        T[.border].setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }

    func applyTheme() {
        titleLabel.textColor = T[.titleFg]
        buttons.forEach { $0.contentTintColor = T[.titleFg].mixed(T[.titleBg], 0.25) }
        needsDisplay = true
        workspaceBar.needsDisplay = true
    }

    override func layout() {
        super.layout()
        var x = bounds.width - 8
        for button in buttons.reversed() {
            x -= 28
            button.frame = NSRect(x: x, y: (bounds.height - 24) / 2, width: 28, height: 24)
        }
        let area = NSRect(x: leadingInset, y: 0, width: max(0, x - leadingInset - 8), height: bounds.height - 1)
        workspaceBar.isHidden = !showsWorkspaces
        titleLabel.isHidden = showsWorkspaces
        workspaceBar.frame = area
        titleLabel.frame = NSRect(x: area.minX, y: (bounds.height - 17) / 2, width: area.width, height: 17)
    }

    override func mouseUp(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil) }
    }
}

// MARK: - Status bar

final class StatusBarView: FlippedView {
    struct Segment {
        var text: String
        var symbol: String?
        var action: (() -> Void)?
    }

    var left: [Segment] = [] { didSet { needsDisplay = true } }
    var right: [Segment] = [] { didSet { needsDisplay = true } }
    private var hits: [(NSRect, () -> Void)] = []

    override func draw(_ dirtyRect: NSRect) {
        let theme = T
        theme[.statusBg].setFill()
        bounds.fill()
        theme[.border].setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
        hits = []
        let font = NSFont.systemFont(ofSize: 11.5)
        let color = theme[.statusFg]

        func width(of s: Segment) -> CGFloat {
            ceil((s.text as NSString).size(withAttributes: [.font: font]).width) + (s.symbol == nil ? 0 : 17)
        }
        func paint(_ s: Segment, at x: CGFloat) {
            var tx = x
            if let symbol = s.symbol, let image = symbolImage(symbol, size: 11)?.tinted(color) {
                image.drawUpright(in: NSRect(x: tx, y: (bounds.height - image.size.height) / 2 + 0.5, width: image.size.width, height: image.size.height))
                tx += 17
            }
            let size = (s.text as NSString).size(withAttributes: [.font: font])
            (s.text as NSString).draw(at: NSPoint(x: tx, y: (bounds.height - size.height) / 2 + 0.5), withAttributes: [.font: font, .foregroundColor: color])
            if let action = s.action {
                hits.append((NSRect(x: x - 6, y: 0, width: width(of: s) + 12, height: bounds.height), action))
            }
        }

        var x: CGFloat = 12
        for s in left where !s.text.isEmpty || s.symbol != nil {
            paint(s, at: x)
            x += width(of: s) + 18
        }
        var rx = bounds.width - 12
        for s in right.reversed() where !s.text.isEmpty {
            let w = width(of: s)
            rx -= w
            if rx < x { break }
            paint(s, at: rx)
            rx -= 18
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        hits.first { $0.0.contains(p) }?.1()
    }
}

// MARK: - Welcome

/// Shown when no workspace is open.
final class WelcomeView: FlippedView {
    weak var controller: MainWindowController?
    private let title = makeLabel("Utopia", size: 34, weight: .bold)
    private let tagline = makeLabel("Open a folder or a repository. Every one you open stays a click away — no new windows.", size: 13)
    private var buttons: [ActionButton] = []
    private var recentHeader = makeLabel("RECENT AND NEARBY", size: 10.5, weight: .semibold)
    private var recentButtons: [NSButton] = []
    private var recents: [(name: String, path: String)] = []

    init(controller: MainWindowController) {
        self.controller = controller
        super.init(frame: .zero)
        tagline.maximumNumberOfLines = 2
        tagline.lineBreakMode = .byWordWrapping
        buttons = [
            ActionButton(title: "Open Folder…") { [weak controller] in controller?.addFolder() },
            ActionButton(title: "Clone Repository…") { [weak controller] in controller?.cloneRepository() },
            ActionButton(title: "Add Projects Folder…") { [weak controller] in controller?.addProjectsRoot() },
        ]
        buttons.forEach {
            $0.controlSize = .large
            $0.font = .systemFont(ofSize: 13)
            $0.sizeToFit()
        }
        ([title, tagline, recentHeader] + buttons).forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError() }

    func reload(_ items: [(name: String, path: String)]) {
        recents = Array(items.prefix(10))
        recentButtons.forEach { $0.removeFromSuperview() }
        recentButtons = recents.enumerated().map { index, item in
            let b = NSButton(title: "", target: self, action: #selector(openRecent(_:)))
            b.tag = index
            b.isBordered = false
            b.alignment = .left
            let text = NSMutableAttributedString(attributedString: ListStyle.text(item.name, color: T[.accent], size: 13, weight: .medium))
            text.append(ListStyle.text("   " + item.path.deletingLastPathComponent.abbreviatingTilde, color: T[.muted], size: 11.5))
            b.attributedTitle = text
            addSubview(b)
            return b
        }
        recentHeader.isHidden = recents.isEmpty
        applyTheme()
        needsLayout = true
    }

    @objc private func openRecent(_ sender: NSButton) {
        guard recents.indices.contains(sender.tag) else { return }
        controller?.openWorkspace(path: recents[sender.tag].path)
    }

    func applyTheme() {
        fill = T[.bg]
        title.textColor = T[.fg]
        tagline.textColor = T[.muted]
        recentHeader.textColor = T[.muted]
    }

    override func layout() {
        super.layout()
        let width = min(560, max(200, bounds.width - 80))
        let x = ((bounds.width - width) / 2).rounded()
        var y = max(40, bounds.height * 0.16)
        title.frame = NSRect(x: x, y: y, width: width, height: 42)
        y += 50
        tagline.frame = NSRect(x: x, y: y, width: width, height: 36)
        y += 52
        var bx = x
        for b in buttons {
            b.frame.origin = NSPoint(x: bx, y: y)
            bx += b.frame.width + 10
        }
        y += 58
        recentHeader.frame = NSRect(x: x, y: y, width: width, height: 14)
        y += 22
        for b in recentButtons {
            b.frame = NSRect(x: x, y: y, width: width, height: 22)
            y += 25
        }
    }
}
