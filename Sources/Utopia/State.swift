import AppKit
import UtopiaAlliance

/// Text colours chosen by hand, the way a terminal profile works. When
/// enabled they replace the theme's own text, background, cursor and selection.
struct ColorOverrides: Codable, Equatable {
    var enabled = false
    var foreground = "#33ff66"
    var background = "#050a05"
    var cursor = "#33ff66"
    var selection = "#0f4020"
    /// Keep the theme's syntax colours on top of the chosen text colour.
    var keepSyntaxColors = false
}

struct Settings: Codable {
    var themeID = "builtin:utopia-dark"
    var themeKind = "dark"
    /// Empty means the system's monospaced font.
    var fontName = ""
    var fontSize = 13.0
    var terminalFontSize = 12.5
    var overrides = ColorOverrides()
    /// Where the workspace switcher sits: top, left, right or hidden.
    var workspaceBar = "top"
    /// Folders whose subfolders are offered as workspaces.
    var projectRoots: [String] = []
    var showHiddenFiles = true
    var tabWidth = 4
    var insertSpaces = true
    var wordWrap = false
    var claudeCommand = "claude"
    /// Start Claude Code as soon as its pane shows, without waiting to be asked.
    var claudeAutoStart = false
    /// The user's own shortcuts: command id to "cmd+shift+p"; "" removes one.
    var keybindings: [String: String] = [:]
    /// Language servers the user has set up: language id to a command line.
    var languageServers: [String: String] = [:]
    /// Start language servers found on this Mac without being asked.
    var codeIntelligence = true
    /// Extensions that are installed but switched off, by id.
    var disabledExtensions: [String] = []
    /// Extensions from the VS Code installed on this Mac that the user has switched on, by id.
    var borrowedExtensions: [String] = []
    /// Where node is, for running extensions. Empty means look on the PATH.
    var nodePath = ""
    var formatOnSave = false
    /// Look for a new version once a day, download it and install it on quitting.
    var autoUpdate = true
}

/// A pane window that was pulled out of the main window.
struct FloatRecord: Codable {
    var frame: String
    var layout: DockNode
}

struct WorkspaceRecord: Codable {
    var id: String
    var path: String
    var name: String
    var isOpen: Bool
    var lastUsed: Double
    var layout: DockNode?
    var floats: [FloatRecord] = []
    /// Breakpoints, as file path to line numbers.
    var breakpoints: [String: [Int]] = [:]

    init(path: String) {
        id = UUID().uuidString
        self.path = path
        name = path.lastPathComponent
        isOpen = true
        lastUsed = Date().timeIntervalSince1970
        layout = nil
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        path = try c.decode(String.self, forKey: .path)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? path.lastPathComponent
        isOpen = try c.decodeIfPresent(Bool.self, forKey: .isOpen) ?? false
        lastUsed = try c.decodeIfPresent(Double.self, forKey: .lastUsed) ?? 0
        layout = try? c.decodeIfPresent(DockNode.self, forKey: .layout)
        floats = (try? c.decodeIfPresent([FloatRecord].self, forKey: .floats)) ?? []
        breakpoints = (try? c.decodeIfPresent([String: [Int]].self, forKey: .breakpoints)) ?? [:]
    }
}

struct StateFile: Codable {
    var settings = Settings()
    var workspaces: [WorkspaceRecord] = []
    var active: String?
    var defaultLayout: DockNode?
    var windowFrame: String?
    /// This copy's alliance: its role, who it is allied to, and its counterparts.
    var alliance = AllianceState()
}

extension Notification.Name {
    static let themeChanged = Notification.Name("utopia.themeChanged")
    /// The list of themes on offer changed; the theme in use did not.
    static let themeCatalogChanged = Notification.Name("utopia.themeCatalogChanged")
    static let settingsChanged = Notification.Name("utopia.settingsChanged")
    static let workspacesChanged = Notification.Name("utopia.workspacesChanged")
}

/// Everything the app remembers between runs, kept in one JSON file.
final class AppState {
    static let shared = AppState()

    static let supportDir: String = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.path
            ?? NSHomeDirectory().appendingPath("Library/Application Support")
        // UTOPIA_SUPPORT_DIR points a test run at its own settings.
        let dir = ProcessInfo.processInfo.environment["UTOPIA_SUPPORT_DIR"] ?? base.appendingPath("Utopia")
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }()

    static var extensionsDir: String { supportDir.appendingPath("extensions") }
    private static var fileURL: URL { URL(fileURLWithPath: supportDir.appendingPath("state.json")) }

    var file: StateFile
    private let saver = Debouncer(0.6)

    var settings: Settings {
        get { file.settings }
        set { file.settings = newValue }
    }

    private init() {
        file = AppState.load()
    }

    /// Settings saved by an older build lack the newer keys, so what is on
    /// disk is laid over the defaults before it is decoded.
    private static func load() -> StateFile {
        let defaults = StateFile()
        guard let data = try? Data(contentsOf: fileURL) else { return defaults }
        do {
            guard let saved = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let base = try JSONSerialization.jsonObject(with: JSONEncoder().encode(defaults)) as? [String: Any] else {
                return defaults
            }
            let merged = try JSONSerialization.data(withJSONObject: merge(base, saved))
            return try JSONDecoder().decode(StateFile.self, from: merged)
        } catch {
            // Keep the unreadable file so nothing is lost, and start afresh.
            let backup = fileURL.deletingLastPathComponent().appendingPathComponent("state.unreadable.json")
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.copyItem(at: fileURL, to: backup)
            return defaults
        }
    }

    private static func merge(_ base: [String: Any], _ over: [String: Any]) -> [String: Any] {
        var out = base
        for (key, value) in over {
            if let b = base[key] as? [String: Any], let o = value as? [String: Any] {
                out[key] = merge(b, o)
            } else {
                out[key] = value
            }
        }
        return out
    }

    func save() {
        saver.call { [weak self] in self?.saveNow() }
    }

    func saveNow() {
        saver.cancel()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(file) else { return }
        try? data.write(to: AppState.fileURL, options: .atomic)
    }

    /// Changes the settings, saves them and tells the rest of the app.
    func update(_ change: (inout Settings) -> Void) {
        change(&file.settings)
        save()
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
    }
}
