import AppKit
import CoreServices

// MARK: - Colours

extension NSColor {
    /// "#rgb", "#rrggbb" or "#rrggbbaa".
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        guard s.hasPrefix("#") else { return nil }
        s.removeFirst()
        if s.count == 3 || s.count == 4 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6 || s.count == 8, let value = UInt64(s, radix: 16) else { return nil }
        let r, g, b, a: CGFloat
        if s.count == 8 {
            r = CGFloat((value >> 24) & 0xff) / 255
            g = CGFloat((value >> 16) & 0xff) / 255
            b = CGFloat((value >> 8) & 0xff) / 255
            a = CGFloat(value & 0xff) / 255
        } else {
            r = CGFloat((value >> 16) & 0xff) / 255
            g = CGFloat((value >> 8) & 0xff) / 255
            b = CGFloat(value & 0xff) / 255
            a = 1
        }
        self.init(srgbRed: r, green: g, blue: b, alpha: a)
    }

    convenience init(rgb: UInt32) {
        self.init(srgbRed: CGFloat((rgb >> 16) & 0xff) / 255, green: CGFloat((rgb >> 8) & 0xff) / 255,
                  blue: CGFloat(rgb & 0xff) / 255, alpha: 1)
    }

    var hexString: String {
        let c = usingColorSpace(.sRGB) ?? self
        let part = { (v: CGFloat) in Int((max(0, min(1, v)) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", part(c.redComponent), part(c.greenComponent), part(c.blueComponent))
    }

    /// This colour moved `fraction` of the way towards `other`.
    func mixed(_ other: NSColor, _ fraction: CGFloat) -> NSColor {
        blended(withFraction: fraction, of: other) ?? self
    }

    var isDarkColor: Bool {
        let c = usingColorSpace(.sRGB) ?? self
        return 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent < 0.5
    }
}

// MARK: - Views

/// A plain view with a top-left origin and an optional fill colour.
class FlippedView: NSView {
    override var isFlipped: Bool { true }
    var fill: NSColor? { didSet { needsDisplay = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // Since macOS 14 views draw outside their bounds unless told not to.
        clipsToBounds = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        clipsToBounds = true
    }

    // The rectangle AppKit asks for can reach beyond this view, so only the
    // part inside its bounds is filled.
    override func draw(_ dirtyRect: NSRect) {
        guard let fill else { return }
        fill.setFill()
        bounds.intersection(dirtyRect).fill()
    }

    /// AppKit only runs `layout()` when asked, so a change of size asks for it.
    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { needsLayout = true }
    }
}

extension NSView {
    func removeAllSubviews() {
        subviews.forEach { $0.removeFromSuperview() }
    }

    /// Fills `parent` and follows its size.
    func pin(to parent: NSView) {
        frame = parent.bounds
        autoresizingMask = [.width, .height]
        parent.addSubview(self)
    }
}

func symbolImage(_ name: String, size: CGFloat = 13, weight: NSFont.Weight = .regular) -> NSImage? {
    let config = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
    return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
}

/// A borderless button showing an SF Symbol, which runs a closure.
final class IconButton: NSButton {
    var onClick: (() -> Void)?

    convenience init(symbol: String, size: CGFloat = 13, tooltip: String? = nil, onClick: (() -> Void)? = nil) {
        self.init(frame: NSRect(x: 0, y: 0, width: 24, height: 22))
        image = symbolImage(symbol, size: size)
        imagePosition = .imageOnly
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        toolTip = tooltip
        self.onClick = onClick
        target = self
        action = #selector(fire)
        refusesFirstResponder = true
    }

    @objc private func fire() { onClick?() }
}

/// A push button that runs a closure.
final class ActionButton: NSButton {
    var onClick: (() -> Void)?

    convenience init(title: String, onClick: (() -> Void)? = nil) {
        self.init(frame: .zero)
        self.title = title
        bezelStyle = .rounded
        controlSize = .small
        font = .systemFont(ofSize: 11.5)
        self.onClick = onClick
        target = self
        action = #selector(fire)
        sizeToFit()
    }

    @objc private func fire() { onClick?() }
}

func makeLabel(_ text: String = "", size: CGFloat = 12, weight: NSFont.Weight = .regular, color: NSColor? = nil) -> NSTextField {
    let label = NSTextField(labelWithString: text)
    label.font = .systemFont(ofSize: size, weight: weight)
    label.lineBreakMode = .byTruncatingTail
    if let color { label.textColor = color }
    return label
}

// MARK: - Menus

/// A menu item that runs a closure.
final class BlockMenuItem: NSMenuItem {
    private var block: (() -> Void)?

    convenience init(_ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = [.command],
                     symbol: String? = nil, _ block: @escaping () -> Void) {
        self.init(title: title, action: #selector(run), keyEquivalent: key)
        keyEquivalentModifierMask = modifiers
        target = self
        self.block = block
        if let symbol { image = symbolImage(symbol, size: 12) }
    }

    @objc private func run() { block?() }

    func perform() { block?() }

    /// The shortcut as it is shown in menus, for example "⇧⌘P".
    var shortcutText: String {
        guard !keyEquivalent.isEmpty else { return "" }
        var text = ""
        let m = keyEquivalentModifierMask
        if m.contains(.control) { text += "⌃" }
        if m.contains(.option) { text += "⌥" }
        if m.contains(.shift) || (keyEquivalent != keyEquivalent.lowercased()) { text += "⇧" }
        if m.contains(.command) { text += "⌘" }
        switch keyEquivalent {
        case "\r": text += "↩"
        case "\u{1b}": text += "⎋"
        case "\u{F702}": text += "←"
        case "\u{F703}": text += "→"
        case "{": text = text.replacingOccurrences(of: "⇧", with: "") ; text = "⇧" + text + "["
        case "}": text = text.replacingOccurrences(of: "⇧", with: "") ; text = "⇧" + text + "]"
        default: text += keyEquivalent.uppercased()
        }
        return text
    }
}

extension NSMenu {
    @discardableResult
    func add(_ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = [.command],
             symbol: String? = nil, _ block: @escaping () -> Void) -> NSMenuItem {
        let item = BlockMenuItem(title, key: key, modifiers: modifiers, symbol: symbol, block)
        addItem(item)
        return item
    }

    func addSeparator() { addItem(.separator()) }

    @discardableResult
    func addSubmenu(_ title: String, _ build: (NSMenu) -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu(title: title)
        build(sub)
        item.submenu = sub
        addItem(item)
        return item
    }

    func addHeader(_ title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        addItem(item)
    }
}

// MARK: - Dialogs

enum Dialog {
    static func error(_ title: String, _ detail: String, in window: NSWindow? = NSApp.mainWindow) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = String(detail.prefix(1500))
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    static func confirm(_ title: String, _ detail: String, button: String, destructive: Bool = false) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = destructive ? .critical : .informational
        alert.messageText = title
        alert.informativeText = detail
        let ok = alert.addButton(withTitle: button)
        ok.hasDestructiveAction = destructive
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Asks for one line of text. Returns nil when cancelled or left empty.
    static func prompt(_ title: String, detail: String = "", value: String = "", placeholder: String = "", button: String = "OK") -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = value
        field.placeholderString = placeholder
        alert.accessoryView = field
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    static func chooseFolder(title: String, button: String = "Choose") -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.message = title
        panel.prompt = button
        return panel.runModal() == .OK ? panel.url : nil
    }
}

// MARK: - Timing

/// Runs the latest of a burst of calls once things go quiet.
final class Debouncer {
    private var work: DispatchWorkItem?
    private let delay: TimeInterval

    init(_ delay: TimeInterval) { self.delay = delay }

    func call(_ block: @escaping () -> Void) {
        work?.cancel()
        let item = DispatchWorkItem(block: block)
        work = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    func cancel() { work?.cancel() }
}

// MARK: - File watching

/// Watches a folder tree and reports the paths that changed.
final class FileWatcher {
    private var stream: FSEventStreamRef?
    private let path: String
    private let onChange: ([String]) -> Void

    init(path: String, onChange: @escaping ([String]) -> Void) {
        self.path = path
        self.onChange = onChange
    }

    func start() {
        guard stream == nil else { return }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FileWatcher>.fromOpaque(info).takeUnretainedValue()
            let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            watcher.onChange(list)
        }
        let flags = UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        guard let s = FSEventStreamCreate(nil, callback, &context, [path] as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.35, flags) else { return }
        FSEventStreamSetDispatchQueue(s, DispatchQueue.main)
        FSEventStreamStart(s)
        stream = s
    }

    func stop() {
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
    }

    deinit { stop() }
}

// MARK: - Paths

extension String {
    var lastPathComponent: String { (self as NSString).lastPathComponent }
    var deletingLastPathComponent: String { (self as NSString).deletingLastPathComponent }
    var pathExtension: String { (self as NSString).pathExtension }
    var abbreviatingTilde: String { (self as NSString).abbreviatingWithTildeInPath }
    var expandingTilde: String { (self as NSString).expandingTildeInPath }

    func appendingPath(_ component: String) -> String { (self as NSString).appendingPathComponent(component) }

    /// This path relative to `root`, when it lies inside it.
    func relative(to root: String) -> String {
        if self == root { return "" }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return hasPrefix(prefix) ? String(dropFirst(prefix.count)) : self
    }
}

/// The path with every symbolic link resolved, in the form git itself
/// reports paths. (Foundation's own helpers shorten /private/tmp to /tmp,
/// which then no longer matches what git says.)
func canonicalPath(_ path: String) -> String {
    let expanded = path.expandingTilde
    guard let resolved = realpath(expanded, nil) else {
        return URL(fileURLWithPath: expanded).standardizedFileURL.path
    }
    defer { free(resolved) }
    return String(cString: resolved)
}

func isDirectory(_ path: String) -> Bool {
    var dir: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue
}

func relativeTime(_ seconds: Double) -> String {
    guard seconds > 0 else { return "" }
    let delta = Date().timeIntervalSince1970 - seconds
    switch delta {
    case ..<60: return "just now"
    case ..<3600: return "\(Int(delta / 60))m ago"
    case ..<86400: return "\(Int(delta / 3600))h ago"
    case ..<(86400 * 14): return "\(Int(delta / 86400))d ago"
    default:
        let f = DateFormatter()
        f.dateFormat = "d MMM yyyy"
        return f.string(from: Date(timeIntervalSince1970: seconds))
    }
}
