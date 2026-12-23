import AppKit

/// The colours every part of the app draws with.
enum K: String {
    case bg, fg, sidebarBg, sidebarFg, tabBarBg, tabActiveBg, tabInactiveBg, tabActiveFg, tabInactiveFg, tabAccent
    case border, statusBg, statusFg, titleBg, titleFg, panelBg, selection, lineHighlight, cursor
    case lineNumber, lineNumberActive, accent, listActiveBg, listActiveFg, listHoverBg
    case inputBg, inputFg, inputBorder, buttonBg, buttonFg, muted
    case added, modified, deleted, untracked, conflict, error, warning, diffAddBg, diffDelBg, termBg, termFg
}

final class Theme {
    let id: String
    let name: String
    let isDark: Bool
    /// False when one text colour is used for everything, terminal style.
    let syntaxEnabled: Bool
    private let colors: [String: NSColor]

    init(id: String, name: String, isDark: Bool, syntaxEnabled: Bool, colors: [String: NSColor]) {
        self.id = id
        self.name = name
        self.isDark = isDark
        self.syntaxEnabled = syntaxEnabled
        self.colors = colors
    }

    subscript(_ key: K) -> NSColor { colors[key.rawValue] ?? .systemPink }

    var ansi: [NSColor] { (0..<16).map { colors["ansi\($0)"] ?? .gray } }

    /// The colours the commit graph cycles through for its lanes.
    static let lanes: [NSColor] = [
        "#3aa0ff", "#c678dd", "#43c59e", "#f2b134", "#ef6b73", "#2ac3de", "#f78c6c", "#9ece6a", "#bb9af7", "#e06c9f",
    ].compactMap { NSColor(hex: $0) }

    static func lane(_ index: Int) -> NSColor { lanes[((index % lanes.count) + lanes.count) % lanes.count] }
}

/// Shorthand for the theme in use.
var T: Theme { ThemeManager.shared.current }

final class ThemeManager {
    static let shared = ThemeManager()

    private(set) var catalog: [ThemeInfo] = []
    private(set) var current: Theme
    /// How many times the catalog has been read, so that a reading begun
    /// earlier cannot replace one made since.
    private var catalogReadings = 0

    private init() {
        current = Theme(id: "builtin:utopia-dark", name: "Utopia Dark", isDark: true, syntaxEnabled: true, colors: [:])
        // The built-in themes are known at once. The ones extensions bring are
        // read in the background: finding them means opening the manifest of
        // every extension on this Mac, VS Code's among them, and a first read
        // of those files can be held up for a minute in all (by software that
        // checks files as they are opened, for one). Nothing at launch needs
        // them, so the first window does not wait for them.
        catalog = (try? Core.call([ThemeInfo].self, "theme.catalog")) ?? []
        readCatalogInBackground()
        apply()
        // Any change to the settings may change the colours or the fonts.
        NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.apply()
        }
    }

    /// Folders that hold VS Code extensions, with the name shown for each.
    private var extensionDirs: [[String: String]] {
        let home = NSHomeDirectory()
        let candidates = [
            (AppState.extensionsDir, "Installed"),
            (home.appendingPath(".vscode/extensions"), "VS Code"),
            (home.appendingPath(".vscode-insiders/extensions"), "VS Code Insiders"),
            (home.appendingPath(".cursor/extensions"), "Cursor"),
            (home.appendingPath(".vscode-oss/extensions"), "VSCodium"),
            ("/Applications/Visual Studio Code.app/Contents/Resources/app/extensions", "VS Code (bundled)"),
        ]
        return candidates.filter { isDirectory($0.0) }.map { ["path": $0.0, "source": $0.1] }
    }

    func reloadCatalog() {
        catalogReadings += 1
        catalog = (try? Core.call([ThemeInfo].self, "theme.catalog", ["dirs": extensionDirs])) ?? []
    }

    /// As `reloadCatalog`, without making the main thread wait for the files.
    /// `.themeCatalogChanged` says when the themes are there.
    private func readCatalogInBackground() {
        catalogReadings += 1
        let reading = catalogReadings
        Core.async([ThemeInfo].self, "theme.catalog", ["dirs": extensionDirs]) { [weak self] result in
            // A reading made since this one began has the newer list.
            guard let self, reading == self.catalogReadings, let themes = try? result.get() else { return }
            self.catalog = themes
            NotificationCenter.default.post(name: .themeCatalogChanged, object: nil)
        }
    }

    var editorFont: NSFont {
        let s = AppState.shared.settings
        return font(named: s.fontName, size: s.fontSize)
    }

    var terminalFont: NSFont {
        let s = AppState.shared.settings
        return font(named: s.fontName, size: s.terminalFontSize)
    }

    private func font(named name: String, size: Double) -> NSFont {
        if !name.isEmpty, let f = NSFont(name: name, size: size) { return f }
        return .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    /// Picks a theme and remembers the choice.
    func select(_ info: ThemeInfo) {
        AppState.shared.update {
            $0.themeID = info.id
            $0.themeKind = info.kind
        }
    }

    /// Shows a theme without remembering it; `apply()` goes back to the saved one.
    func preview(_ info: ThemeInfo) {
        load(id: info.id, kind: info.kind)
    }

    /// Loads the saved theme and lays the hand-picked colours over it.
    func apply() {
        let s = AppState.shared.settings
        load(id: s.themeID, kind: s.themeKind)
    }

    private func load(id: String, kind: String) {
        var reply = try? Core.call(ThemeReply.self, "theme.load", ["id": id, "kind": kind])
        var usedID = id
        if reply == nil {
            usedID = "builtin:utopia-dark"
            reply = try? Core.call(ThemeReply.self, "theme.load", ["id": usedID])
        }
        guard let reply else { return }
        var colors: [String: NSColor] = [:]
        var dark = true
        for (key, value) in reply.colors {
            switch value {
            case .text(let hex): colors[key] = NSColor(hex: hex)
            case .flag(let flag): if key == "dark" { dark = flag }
            }
        }
        var syntax = true
        let o = AppState.shared.settings.overrides
        if o.enabled, let bg = NSColor(hex: o.background), let fg = NSColor(hex: o.foreground) {
            dark = bg.isDarkColor
            syntax = o.keepSyntaxColors
            let side = bg.mixed(dark ? .black : .white, dark ? 0.22 : 0.0).mixed(fg, dark ? 0.0 : 0.04)
            let border = bg.mixed(fg, 0.18)
            let set: [K: NSColor] = [
                .bg: bg, .fg: fg, .termBg: bg, .termFg: fg, .panelBg: bg,
                .cursor: NSColor(hex: o.cursor) ?? fg,
                .selection: NSColor(hex: o.selection) ?? bg.mixed(fg, 0.3),
                .lineHighlight: bg.mixed(fg, 0.06), .lineNumber: fg.mixed(bg, 0.55), .lineNumberActive: fg,
                .sidebarBg: side, .sidebarFg: fg.mixed(bg, 0.1),
                .tabBarBg: side, .tabActiveBg: bg, .tabInactiveBg: side, .tabActiveFg: fg,
                .tabInactiveFg: fg.mixed(bg, 0.45), .tabAccent: fg,
                .statusBg: side, .statusFg: fg.mixed(bg, 0.1), .titleBg: side, .titleFg: fg.mixed(bg, 0.1),
                .border: border, .accent: fg, .muted: fg.mixed(bg, 0.45),
                .listActiveBg: side.mixed(fg, 0.22), .listActiveFg: fg, .listHoverBg: side.mixed(fg, 0.08),
                .inputBg: bg.mixed(fg, 0.08), .inputFg: fg, .inputBorder: border,
                .buttonBg: fg.mixed(bg, 0.25), .buttonFg: bg,
            ]
            for (key, color) in set { colors[key.rawValue] = color }
        }
        current = Theme(id: usedID, name: reply.name, isDark: dark, syntaxEnabled: syntax, colors: colors)
        NSApp?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        NotificationCenter.default.post(name: .themeChanged, object: nil)
    }
}

/// Ready-made text colour sets, in the spirit of terminal profiles.
struct ColorPreset: Identifiable {
    let name: String
    let foreground: String
    let background: String
    let cursor: String
    let selection: String
    var id: String { name }

    static let all: [ColorPreset] = [
        ColorPreset(name: "Green phosphor", foreground: "#33ff66", background: "#050a05", cursor: "#33ff66", selection: "#0f4020"),
        ColorPreset(name: "Amber", foreground: "#ffb000", background: "#120c00", cursor: "#ffb000", selection: "#4d3500"),
        ColorPreset(name: "White on black", foreground: "#f2f2f2", background: "#000000", cursor: "#f2f2f2", selection: "#3a3a3a"),
        ColorPreset(name: "Ice", foreground: "#a8d8ff", background: "#07121f", cursor: "#a8d8ff", selection: "#17385c"),
        ColorPreset(name: "Paper", foreground: "#1f1f1f", background: "#f6f1e7", cursor: "#1f1f1f", selection: "#d9ceb5"),
        ColorPreset(name: "Red alert", foreground: "#ff5f56", background: "#140404", cursor: "#ff5f56", selection: "#4a1210"),
    ]
}
