import AppKit

/// A key with modifiers, such as ⇧⌘P. Written in settings as "cmd+shift+p".
struct Shortcut: Equatable {
    /// The unshifted key: a letter, digit or punctuation mark, or a name
    /// such as "escape", "left" or "f12".
    var key: String
    var modifiers: NSEvent.ModifierFlags

    private static let relevant: NSEvent.ModifierFlags = [.command, .shift, .option, .control]

    /// Named keys and the character AppKit uses for each in a menu.
    private static let named: [(String, String, String)] = [
        ("return", "\r", "↩"), ("tab", "\t", "⇥"), ("space", " ", "Space"), ("escape", "\u{1b}", "⎋"),
        ("delete", "\u{8}", "⌫"), ("forwarddelete", "\u{7f}", "⌦"),
        ("up", "\u{F700}", "↑"), ("down", "\u{F701}", "↓"), ("left", "\u{F702}", "←"), ("right", "\u{F703}", "→"),
        ("home", "\u{F729}", "↖"), ("end", "\u{F72B}", "↘"), ("pageup", "\u{F72C}", "⇞"), ("pagedown", "\u{F72D}", "⇟"),
        ("f1", "\u{F704}", "F1"), ("f2", "\u{F705}", "F2"), ("f3", "\u{F706}", "F3"), ("f4", "\u{F707}", "F4"),
        ("f5", "\u{F708}", "F5"), ("f6", "\u{F709}", "F6"), ("f7", "\u{F70A}", "F7"), ("f8", "\u{F70B}", "F8"),
        ("f9", "\u{F70C}", "F9"), ("f10", "\u{F70D}", "F10"), ("f11", "\u{F70E}", "F11"), ("f12", "\u{F70F}", "F12"),
    ]

    /// What Shift turns each key into on a US keyboard, which is the form a
    /// menu wants for punctuation: ⇧⌘[ is stored as "{" with Command.
    private static let shifted: [String: String] = [
        "`": "~", "1": "!", "2": "@", "3": "#", "4": "$", "5": "%", "6": "^", "7": "&", "8": "*", "9": "(", "0": ")",
        "-": "_", "=": "+", "[": "{", "]": "}", "\\": "|", ";": ":", "'": "\"", ",": "<", ".": ">", "/": "?",
    ]
    private static let unshifted: [String: String] = Dictionary(uniqueKeysWithValues: shifted.map { ($1, $0) })

    private static let keyCodes: [UInt16: String] = [
        36: "return", 76: "return", 48: "tab", 49: "space", 53: "escape", 51: "delete", 117: "forwarddelete",
        126: "up", 125: "down", 123: "left", 124: "right", 115: "home", 119: "end", 116: "pageup", 121: "pagedown",
        122: "f1", 120: "f2", 99: "f3", 118: "f4", 96: "f5", 97: "f6", 98: "f7", 100: "f8", 101: "f9", 109: "f10",
        103: "f11", 111: "f12",
    ]

    init(key: String, modifiers: NSEvent.ModifierFlags) {
        self.key = key
        self.modifiers = modifiers.intersection(Shortcut.relevant)
    }

    /// Reads "cmd+shift+p". Returns nil for an empty or unreadable string.
    init?(string: String) {
        var flags: NSEvent.ModifierFlags = []
        var key = ""
        var rest = string.trimmingCharacters(in: .whitespaces).lowercased()
        // "+" itself can be the key ("cmd++"), so take the modifiers off the front.
        while let plus = rest.firstIndex(of: "+"), plus != rest.startIndex {
            let word = String(rest[..<plus])
            let flag: NSEvent.ModifierFlags?
            switch word {
            case "cmd", "command", "meta": flag = .command
            case "shift": flag = .shift
            case "opt", "option", "alt": flag = .option
            case "ctrl", "control": flag = .control
            default: flag = nil
            }
            guard let flag else { break }
            flags.insert(flag)
            rest = String(rest[rest.index(after: plus)...])
        }
        key = rest
        guard !key.isEmpty else { return nil }
        self.init(key: key, modifiers: flags)
    }

    /// Reads a key press. Plain typing (no Command, Control or Option, and
    /// not a function key) is not a shortcut.
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(Shortcut.relevant)
        let key: String
        if let name = Shortcut.keyCodes[event.keyCode] {
            key = name
        } else if let base = event.characters(byApplyingModifiers: []), !base.isEmpty {
            key = base.lowercased()
        } else {
            return nil
        }
        let isFunctionKey = key.count > 1 && key.hasPrefix("f") && Int(key.dropFirst()) != nil
        guard !flags.intersection([.command, .control, .option]).isEmpty || isFunctionKey else { return nil }
        self.init(key: key, modifiers: flags)
    }

    /// Reads a menu item's key equivalent.
    init?(menuKey: String, mask: NSEvent.ModifierFlags) {
        guard !menuKey.isEmpty else { return nil }
        var flags = mask.intersection(Shortcut.relevant)
        var key = menuKey
        if let name = Shortcut.named.first(where: { $0.1 == menuKey })?.0 {
            key = name
        } else if let base = Shortcut.unshifted[menuKey] {
            key = base
            flags.insert(.shift)
        } else if menuKey != menuKey.lowercased() {
            key = menuKey.lowercased()
            flags.insert(.shift)
        }
        self.init(key: key, modifiers: flags)
    }

    /// The form a menu item wants.
    var menuEquivalent: (key: String, mask: NSEvent.ModifierFlags) {
        if let character = Shortcut.named.first(where: { $0.0 == key })?.1 { return (character, modifiers) }
        // Shift is carried by the character itself, as the built-in menus do:
        // ⇧⌘P is "P" with Command, and ⇧⌘[ is "{" with Command.
        if modifiers.contains(.shift) {
            if let up = Shortcut.shifted[key] { return (up, modifiers.subtracting(.shift)) }
            if key.count == 1, key != key.uppercased() { return (key.uppercased(), modifiers.subtracting(.shift)) }
        }
        return (key, modifiers)
    }

    var string: String {
        var parts: [String] = []
        if modifiers.contains(.control) { parts.append("ctrl") }
        if modifiers.contains(.option) { parts.append("opt") }
        if modifiers.contains(.shift) { parts.append("shift") }
        if modifiers.contains(.command) { parts.append("cmd") }
        parts.append(key)
        return parts.joined(separator: "+")
    }

    /// As it is shown in menus: ⌃⌥⇧⌘ then the key.
    var display: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        return text + (Shortcut.named.first { $0.0 == key }?.2 ?? key.uppercased())
    }

    static func == (a: Shortcut, b: Shortcut) -> Bool {
        a.key == b.key && a.modifiers == b.modifiers
    }
}

extension Notification.Name {
    static let keymapChanged = Notification.Name("utopia.keymapChanged")
}

/// One command that can have a shortcut: a leaf of the menu bar.
final class KeyCommand {
    let id: String
    let title: String
    let path: String
    let defaultShortcut: Shortcut?
    fileprivate(set) var shortcut: Shortcut?
    fileprivate weak var item: NSMenuItem?

    init(id: String, title: String, path: String, item: NSMenuItem) {
        self.id = id
        self.title = title
        self.path = path
        self.item = item
        defaultShortcut = Shortcut(menuKey: item.keyEquivalent, mask: item.keyEquivalentModifierMask)
        shortcut = defaultShortcut
    }

    var isCustom: Bool { shortcut != defaultShortcut }

    /// Runs the command as choosing it from the menu would.
    func perform() {
        guard let item else { return }
        if let block = item as? BlockMenuItem {
            block.perform()
        } else if let action = item.action {
            NSApp.sendAction(action, to: item.target, from: item)
        }
    }
}

/// Every command's shortcut. The menu bar is the list of commands; what the
/// user changes is kept in the settings as command id → "cmd+shift+p", with
/// an empty string meaning "no shortcut".
final class Keymap {
    static let shared = Keymap()
    private(set) var commands: [KeyCommand] = []

    static func slug(_ text: String) -> String {
        var out = ""
        var dash = false
        for ch in text.lowercased() {
            if ch.isLetter || ch.isNumber {
                if dash, !out.isEmpty { out.append("-") }
                dash = false
                out.append(ch)
            } else {
                dash = true
            }
        }
        return out
    }

    /// Reads the commands from a freshly built menu bar and applies the
    /// user's own shortcuts to it.
    func register(menu: NSMenu) {
        var found: [KeyCommand] = []
        var seen = Set<String>()
        func walk(_ menu: NSMenu, _ path: [String]) {
            for item in menu.items where !item.isSeparatorItem {
                if let sub = item.submenu {
                    walk(sub, path + [item.title])
                } else if item.action != nil, !path.isEmpty {
                    var id = (path + [item.title]).map(Keymap.slug).joined(separator: ".")
                    while seen.contains(id) { id += "-2" }
                    seen.insert(id)
                    found.append(KeyCommand(id: id, title: item.title, path: path.joined(separator: " › "), item: item))
                }
            }
        }
        walk(menu, [])
        commands = found
        apply()
    }

    func command(_ id: String) -> KeyCommand? { commands.first { $0.id == id } }

    /// The other command already using a shortcut, if any.
    func holder(of shortcut: Shortcut, except id: String) -> KeyCommand? {
        commands.first { $0.id != id && $0.shortcut == shortcut }
    }

    /// Lays the user's choices over the defaults and updates the menu bar.
    func apply() {
        let overrides = AppState.shared.settings.keybindings
        for command in commands {
            if let text = overrides[command.id] {
                command.shortcut = text.isEmpty ? nil : (Shortcut(string: text) ?? command.defaultShortcut)
            } else {
                command.shortcut = command.defaultShortcut
            }
            let (key, mask) = command.shortcut?.menuEquivalent ?? ("", [])
            command.item?.keyEquivalent = key
            command.item?.keyEquivalentModifierMask = mask
        }
        NotificationCenter.default.post(name: .keymapChanged, object: nil)
    }

    /// Gives a command a shortcut, or none.
    func set(_ shortcut: Shortcut?, for id: String) {
        guard let command = command(id) else { return }
        AppState.shared.update { settings in
            if shortcut == command.defaultShortcut {
                settings.keybindings[id] = nil
            } else {
                settings.keybindings[id] = shortcut?.string ?? ""
            }
        }
        apply()
    }

    func reset(_ id: String) {
        AppState.shared.update { $0.keybindings[id] = nil }
        apply()
    }

    func resetAll() {
        AppState.shared.update { $0.keybindings = [:] }
        apply()
    }
}

/// The Keyboard Shortcuts pane: every command, with the shortcut it has now.
final class KeysPane: Pane, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private let container = FlippedView()
    private let field = NSSearchField()
    private let hint = makeLabel("", size: 11.5)
    private let resetButton = ActionButton(title: "Reset All")
    private let table = KeyTableView()
    private let scroll: NSScrollView
    private var rows: [KeyCommand] = []
    private var recording: KeyCommand?
    private var monitor: Any?

    override init(workspace: WorkspaceController, ref: PaneRef) {
        scroll = ListStyle.scroll(table)
        super.init(workspace: workspace, ref: ref)
        field.placeholderString = "Filter commands or shortcuts"
        field.delegate = self
        field.target = self
        field.action = #selector(filterChanged)
        resetButton.onClick = { [weak self] in self?.resetAll() }
        ListStyle.configure(table, rowHeight: 26)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(beginFromClick)
        table.onReturn = { [weak self] in self?.beginFromSelection() }
        table.menuProvider = { [weak self] row in self?.menu(forRow: row) }
        [field, hint, resetButton, scroll].forEach(container.addSubview)
        container.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(layoutViews), name: NSView.frameDidChangeNotification, object: container)
        // The pane can be restored at launch before the menu bar exists.
        NotificationCenter.default.addObserver(self, selector: #selector(filterChanged), name: .keymapChanged, object: nil)
        reload()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        stopRecording()
    }

    override var view: NSView { container }
    override func focus() { view.window?.makeFirstResponder(field) }
    override func didShow() { layoutViews(); reload() }
    override func dispose() { stopRecording() }

    @objc private func layoutViews() {
        let b = container.bounds
        resetButton.sizeToFit()
        let buttonWidth = resetButton.frame.width
        field.frame = NSRect(x: 12, y: 12, width: max(120, min(360, b.width - buttonWidth - 36)), height: 24)
        resetButton.frame.origin = NSPoint(x: b.width - buttonWidth - 12, y: 12)
        hint.frame = NSRect(x: 14, y: 44, width: max(0, b.width - 28), height: 16)
        scroll.frame = NSRect(x: 0, y: 68, width: b.width, height: max(0, b.height - 68))
    }

    override func applyTheme() {
        container.fill = T[.bg]
        showHint()
        scroll.scrollerKnobStyle = T.isDark ? .light : .dark
        table.reloadData()
    }

    private func showHint() {
        if let recording {
            hint.textColor = T[.accent]
            hint.stringValue = "Press the new shortcut for “\(recording.title)”.  Esc cancels · ⌫ removes the shortcut"
        } else {
            hint.textColor = T[.muted]
            hint.stringValue = "Double-click a command, or press Return, to change its shortcut. Right-click for more."
        }
    }

    @objc private func filterChanged() { reload() }

    func controlTextDidChange(_ obj: Notification) { reload() }

    private func reload() {
        let query = field.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        rows = Keymap.shared.commands.filter { command in
            query.isEmpty || command.title.lowercased().contains(query) || command.path.lowercased().contains(query)
                || (command.shortcut?.display.lowercased().contains(query) ?? false)
                || (command.shortcut?.string.contains(query) ?? false)
        }
        table.reloadData()
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { ThemedRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let command = rows[row]
        let cell = ListStyle.cell(in: tableView)
        cell.leftPadding = 14
        let text = NSMutableAttributedString(attributedString: ListStyle.text(command.title, color: T[.fg], size: 13))
        text.append(ListStyle.text("   " + command.path, color: T[.muted], size: 11.5))
        let shown: String
        let color: NSColor
        if recording === command {
            shown = "press keys…"
            color = T[.accent]
        } else if let shortcut = command.shortcut {
            shown = shortcut.display
            color = command.isCustom ? T[.accent] : T[.fg]
        } else {
            shown = command.isCustom ? "removed" : "—"
            color = T[.muted]
        }
        let trailing = NSAttributedString(string: shown, attributes: [
            .font: NSFont.systemFont(ofSize: 12.5, weight: command.isCustom ? .semibold : .regular), .foregroundColor: color,
        ])
        cell.set(icon: nil, text: text, trailing: trailing)
        return cell
    }

    private func menu(forRow row: Int) -> NSMenu? {
        guard rows.indices.contains(row) else { return nil }
        let command = rows[row]
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.add("Change Shortcut…") { [weak self] in self?.startRecording(command) }
        menu.add("Remove Shortcut") { [weak self] in
            Keymap.shared.set(nil, for: command.id)
            self?.reload()
        }.isEnabled = command.shortcut != nil
        menu.add("Reset to Default") { [weak self] in
            Keymap.shared.reset(command.id)
            self?.reload()
        }.isEnabled = command.isCustom
        return menu
    }

    // MARK: Recording

    @objc private func beginFromClick() {
        if rows.indices.contains(table.clickedRow) { startRecording(rows[table.clickedRow]) }
    }

    private func beginFromSelection() {
        if rows.indices.contains(table.selectedRow) { startRecording(rows[table.selectedRow]) }
    }

    func startRecording(_ command: KeyCommand) {
        stopRecording()
        recording = command
        showHint()
        table.reloadData()
        // Seen before the menu bar gets the key, so the old shortcut does not fire.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.recording != nil else { return event }
            self.recorded(event)
            return nil
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
    }

    private func recorded(_ event: NSEvent) {
        guard let command = recording else { return }
        let plain = event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
        if plain, event.keyCode == 53 {
            finish()
            return
        }
        if plain, event.keyCode == 51 {
            Keymap.shared.set(nil, for: command.id)
            finish()
            return
        }
        guard let shortcut = Shortcut(event: event) else {
            NSSound.beep()
            return
        }
        assign(shortcut, to: command)
    }

    /// Gives a command a shortcut, asking first if another command has it.
    func assign(_ shortcut: Shortcut, to command: KeyCommand, askAboutConflicts: Bool = true) {
        if let other = Keymap.shared.holder(of: shortcut, except: command.id) {
            if askAboutConflicts {
                stopRecording()
                guard Dialog.confirm("\(shortcut.display) is already used by “\(other.title)”",
                                     "Give it to “\(command.title)” instead? “\(other.title)” will have no shortcut.",
                                     button: "Reassign") else {
                    finish()
                    return
                }
            }
            Keymap.shared.set(nil, for: other.id)
        }
        Keymap.shared.set(shortcut, for: command.id)
        finish()
    }

    private func finish() {
        stopRecording()
        showHint()
        reload()
    }

    private func resetAll() {
        guard Dialog.confirm("Reset every shortcut to its default?", "Your own shortcuts will be forgotten.", button: "Reset All") else { return }
        Keymap.shared.resetAll()
        reload()
    }
}
