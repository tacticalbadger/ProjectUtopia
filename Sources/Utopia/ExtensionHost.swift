import AppKit

extension Notification.Name {
    /// The set of installed or enabled extensions changed.
    static let extensionsChanged = Notification.Name("utopia.extensionsChanged")
}

/// An extension installed in Utopia's own extensions folder.
struct InstalledCode: Identifiable {
    let id: String
    let name: String
    let version: String
    let path: String
    /// True when it has a program to run, not only themes or snippets.
    let runsCode: Bool
    let manifest: [String: Any]
    /// Where it lives: Utopia's own folder, or the VS Code installed on this Mac.
    var origin = Origin.utopia

    enum Origin {
        case utopia, vscode, vscodeBundled
    }

    var contributes: [String: Any] { manifest["contributes"] as? [String: Any] ?? [:] }
    /// Utopia's own extensions are on unless switched off; VS Code's are off unless switched on.
    var isEnabled: Bool {
        let settings = AppState.shared.settings
        return origin == .utopia ? !settings.disabledExtensions.contains(id) : settings.borrowedExtensions.contains(id)
    }
    /// What it adds, in a few words, for the list.
    var summary: String {
        var parts: [String] = []
        let count = { (key: String) in (contributes[key] as? [Any])?.count ?? 0 }
        if count("themes") > 0 { parts.append("\(count("themes")) theme\(count("themes") == 1 ? "" : "s")") }
        if count("languages") > 0 { parts.append("languages") }
        if count("commands") > 0 { parts.append("\(count("commands")) commands") }
        if count("debuggers") > 0 { parts.append("debugger") }
        if runsCode, parts.isEmpty { parts.append("runs code") }
        return parts.joined(separator: " · ")
    }
}

enum ExtensionCatalog {
    private static var cache: (stamp: Date?, list: [InstalledCode])?
    private static var borrowedCache: [InstalledCode]?

    /// VS Code's own language extensions, which are known to work in Utopia's host.
    private static let bundledWorthOffering: Set<String> = [
        "json-language-features", "css-language-features", "html-language-features", "typescript-language-features",
        "markdown-language-features", "emmet", "php-language-features",
    ]

    /// Extensions that run code in the VS Code installed on this Mac: the
    /// user's own, and VS Code's built-in language extensions. They are used
    /// in place, and only the ones the user switches on.
    static func borrowable() -> [InstalledCode] {
        if let borrowedCache { return borrowedCache }
        var byID: [String: InstalledCode] = [:]
        let mine = Set(scan(AppState.extensionsDir, origin: .utopia).map(\.id))
        for ext in scan(NSHomeDirectory().appendingPath(".vscode/extensions"), origin: .vscode) where ext.runsCode && !mine.contains(ext.id) {
            // Several versions may sit side by side; the folders sort oldest first.
            byID[ext.id] = ext
        }
        let bundled = "/Applications/Visual Studio Code.app/Contents/Resources/app/extensions"
        for ext in scan(bundled, origin: .vscodeBundled) where ext.runsCode && bundledWorthOffering.contains(ext.path.lastPathComponent) {
            byID[ext.id] = ext
        }
        let list = byID.values.sorted { $0.name.lowercased() < $1.name.lowercased() }
        borrowedCache = list
        return list
    }

    /// Every extension in Utopia's extensions folder.
    static func installed() -> [InstalledCode] {
        let dir = AppState.extensionsDir
        let stamp = (try? FileManager.default.attributesOfItem(atPath: dir))?[.modificationDate] as? Date
        if let cache, cache.stamp == stamp { return cache.list }
        let out = scan(dir, origin: .utopia)
        cache = (stamp, out)
        return out
    }

    private static func scan(_ dir: String, origin: InstalledCode.Origin) -> [InstalledCode] {
        var out: [InstalledCode] = []
        for entry in ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted() {
            let path = dir.appendingPath(entry)
            guard let data = FileManager.default.contents(atPath: path.appendingPath("package.json")),
                  let manifest = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let publisher = manifest["publisher"] as? String, let name = manifest["name"] as? String else { continue }
            var display = manifest["displayName"] as? String ?? name
            if display.hasPrefix("%"), display.hasSuffix("%"),
               let nlsData = FileManager.default.contents(atPath: path.appendingPath("package.nls.json")),
               let nls = (try? JSONSerialization.jsonObject(with: nlsData)) as? [String: Any] {
                let key = String(display.dropFirst().dropLast())
                display = (nls[key] as? String) ?? ((nls[key] as? [String: Any])?["message"] as? String) ?? name
            }
            out.append(InstalledCode(id: "\(publisher).\(name)", name: display, version: manifest["version"] as? String ?? "",
                                     path: path, runsCode: manifest["main"] is String, manifest: manifest, origin: origin))
        }
        return out
    }

    static func invalidate() {
        cache = nil
        borrowedCache = nil
        registerLanguages()
        NotificationCenter.default.post(name: .extensionsChanged, object: nil)
    }

    /// The extensions the host should run: Utopia's own, and any borrowed from VS Code.
    static func runnable() -> [InstalledCode] {
        let borrowed = AppState.shared.settings.borrowedExtensions
        return installed().filter { $0.runsCode && $0.isEnabled } + (borrowed.isEmpty ? [] : borrowable().filter(\.isEnabled))
    }

    /// Everything that is switched on, for the languages and debuggers they declare.
    private static func active() -> [InstalledCode] {
        let borrowed = AppState.shared.settings.borrowedExtensions
        return installed().filter(\.isEnabled) + (borrowed.isEmpty ? [] : borrowable().filter(\.isEnabled))
    }

    static func setBorrowed(_ id: String, _ on: Bool) {
        AppState.shared.update { settings in
            settings.borrowedExtensions.removeAll { $0 == id }
            if on { settings.borrowedExtensions.append(id) }
        }
        invalidate()
    }

    /// Teaches the editor the languages extensions add (their ids and file names).
    static func registerLanguages() {
        var found: [(id: String, extensions: [String], names: [String])] = []
        for ext in active() {
            for language in ext.contributes["languages"] as? [[String: Any]] ?? [] {
                guard let id = language["id"] as? String else { continue }
                let extensions = (language["extensions"] as? [String] ?? []).map { $0.lowercased() }
                let names = language["filenames"] as? [String] ?? []
                if !extensions.isEmpty || !names.isEmpty { found.append((id, extensions, names)) }
            }
        }
        LanguageID.contributed = found
    }

    /// The debuggers extensions declare: the debug type and how its adapter is started.
    static func debuggers() -> [(type: String, label: String, ext: InstalledCode, info: [String: Any])] {
        var out: [(String, String, InstalledCode, [String: Any])] = []
        for ext in active() {
            for info in ext.contributes["debuggers"] as? [[String: Any]] ?? [] {
                if let type = info["type"] as? String { out.append((type, info["label"] as? String ?? type, ext, info)) }
            }
        }
        return out
    }

    static func setEnabled(_ id: String, _ enabled: Bool) {
        AppState.shared.update { settings in
            settings.disabledExtensions.removeAll { $0 == id }
            if !enabled { settings.disabledExtensions.append(id) }
        }
        invalidate()
    }

    static func uninstall(_ ext: InstalledCode) {
        try? FileManager.default.trashItem(at: URL(fileURLWithPath: ext.path), resultingItemURL: nil)
        ThemeManager.shared.reloadCatalog()
        invalidate()
    }

    /// Where node is: the user's choice, or the first on the PATH.
    static var node: String? {
        let chosen = AppState.shared.settings.nodePath.trimmingCharacters(in: .whitespaces)
        return chosen.isEmpty ? Shell.which("node") : Shell.which(chosen)
    }

    /// The extension host program, inside the app or beside the sources.
    static var hostScript: String? {
        var candidates: [String] = []
        if let override = ProcessInfo.processInfo.environment["UTOPIA_EXTHOST_DIR"] { candidates.append(override.appendingPath("host.js")) }
        if let resources = Bundle.main.resourcePath { candidates.append(resources.appendingPath("exthost/host.js")) }
        return candidates.first { FileManager.default.fileExists(atPath: $0) }
    }

    /// A stable, anonymous id for this installation, which extensions may ask for.
    static var machineID: String {
        let file = AppState.supportDir.appendingPath("machine-id")
        if let existing = try? String(contentsOfFile: file, encoding: .utf8), !existing.isEmpty { return existing }
        let fresh = UUID().uuidString.lowercased()
        try? fresh.write(toFile: file, atomically: true, encoding: .utf8)
        return fresh
    }
}

/// Runs the enabled extensions for one workspace, in a Node process, and
/// connects what they offer to the editor.
final class ExtensionHost: CodeProvider {
    struct StatusItem {
        let text: String
        let tooltip: String
        let command: [String: Any]?
        let priority: Int
    }

    unowned let workspace: WorkspaceController
    private var peer: RPCPeer?
    private(set) var isRunning = false
    /// True once the host has read its extensions and takes requests.
    private(set) var isReady = false
    /// Why the host is not running, when it cannot.
    private(set) var problem: String?
    /// What the extensions show, and the menu that opens it.
    private(set) lazy var views = ExtensionViews(workspace: workspace, host: self)
    private var features: [String: [(languages: Set<String>, triggers: Set<String>)]] = [:]
    private var open: [String: Int] = [:]
    private(set) var statusItems: [String: StatusItem] = [:]
    /// The commands that make sense now, for the command palette.
    var commands: [(id: String, title: String)] { views.menus.flatMap { $0.commands.map { ($0.id, $0.title) } } }
    private(set) var debugTypes = Set<String>()
    private var terminals: [Int: PaneRef] = [:]
    private var lastActive = ""
    private let activeDebounce = Debouncer(0.06)

    var name: String { "extensions" }
    private var intelligence: Intelligence { workspace.intelligence }

    init(workspace: WorkspaceController) {
        self.workspace = workspace
    }

    // MARK: Lifecycle

    /// Starts the host if there is anything for it to run. Says why not, otherwise.
    @discardableResult
    func start() -> String? {
        guard !isRunning else { return nil }
        problem = launch()
        // Panes that were waiting for a page say why it is not coming.
        if problem != nil { views.hostStopped() }
        return problem
    }

    private func launch() -> String? {
        let extensions = ExtensionCatalog.runnable()
        guard !extensions.isEmpty else { return "No extensions that run code are installed and enabled." }
        guard let node = ExtensionCatalog.node else {
            let message = "Extensions that run code need Node.js, which was not found. Install it (for example with “brew install node”), or set its path in Settings."
            intelligence.log("Extensions", message + "\n")
            return message
        }
        guard let script = ExtensionCatalog.hostScript else { return "The extension host is missing from this copy of Utopia." }
        // Versions up to 0.3.3 unpacked an extension's own programs so that they could not be run.
        for ext in extensions where ext.origin == .utopia { _ = try? Core.call(Int.self, "vsix.repair", ["path": ext.path]) }
        do {
            let transport = try Transport.start(command: node, args: [script], cwd: workspace.path)
            let peer = RPCPeer(transport: transport)
            self.peer = peer
            isRunning = true
            transport.onStderr = { [weak self] text in self?.intelligence.log("Extensions", text) }
            // After a restart the host before this one may still be finishing; only the latest is heard.
            let heeded = { [weak self, weak peer] in self?.isRunning == true && self?.peer === peer }
            transport.onExit = { [weak self] code in if heeded() { self?.exited(code) } }
            peer.onNotification = { [weak self] method, params in if heeded() { self?.notified(method, params as? [String: Any] ?? [:]) } }
            peer.onRequest = { [weak self] method, params, reply in
                if heeded() {
                    self?.requested(method, params as? [String: Any] ?? [:], reply)
                } else {
                    reply(.failure(RPCFailure(code: -1, message: "The extensions are stopping")))
                }
            }
            intelligence.log("Extensions", "Starting \(extensions.count) extension\(extensions.count == 1 ? "" : "s") with \(node)\n")
            let storage = AppState.supportDir.appendingPath("extension-storage")
            let params: [String: Any] = [
                "folders": [["path": workspace.path, "name": workspace.name]],
                "configuration": configuration(),
                "themeKind": themeKind,
                "webviews": views.waitingIDs,
                "tabs": views.openTabs,
                "extensions": extensions.map { ["path": $0.path] },
                "env": [
                    "globalStorage": storage.appendingPath("global"),
                    "workspaceStorage": storage.appendingPath("workspaces").appendingPath(workspace.id),
                    "logs": AppState.supportDir.appendingPath("extension-logs"),
                    "machineId": ExtensionCatalog.machineID,
                    "appRoot": Bundle.main.bundlePath,
                ],
            ]
            peer.request("initialize", params) { [weak self] result in
                guard let self else { return }
                if case .failure(let failure) = result {
                    self.problem = "The extension host did not start: \(failure.message)"
                    self.intelligence.log("Extensions", "The extension host did not start: \(failure.message)\n")
                    self.stop()
                    return
                }
                self.intelligence.extensions = self
                self.intelligence.resyncAll()
                self.isReady = true
                self.views.hostReady()
                if let editor = self.workspace.activeEditor { self.activeEditorChanged(editor) }
            }
            return nil
        } catch {
            intelligence.log("Extensions", "The extension host could not be started: \(error.localizedDescription)\n")
            return error.localizedDescription
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        isReady = false
        if intelligence.extensions === self { intelligence.extensions = nil }
        let transport = peer?.transport
        // The host ends by itself once its extensions have finished. It is not stopped
        // when this request fails, because cleaning up below fails every request.
        peer?.request("shutdown") { _ in }
        // Longer than host.js gives its extensions to finish.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { transport?.stop() }
        cleanUp()
    }

    func restart() {
        stop()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.start() }
    }

    private func exited(_ code: Int?) {
        intelligence.log("Extensions", "The extension host exited\(code.map { " with code \($0)" } ?? "").\n")
        isRunning = false
        isReady = false
        problem = "The extensions stopped unexpectedly. The Output pane may say why."
        if intelligence.extensions === self { intelligence.extensions = nil }
        cleanUp()
    }

    private func cleanUp() {
        peer?.failAll("The extension host stopped")
        features = [:]
        open = [:]
        statusItems = [:]
        views.hostStopped()
        debugTypes = []
        lastActive = ""
        for owner in intelligence.diagnosticOwners where owner.hasPrefix("ext:") { intelligence.clearDiagnostics(owner: owner) }
        workspace.window?.workspaceUpdated(workspace)
    }

    /// Everything extensions can read with `workspace.getConfiguration`.
    private func configuration() -> [String: Any] {
        let s = AppState.shared.settings
        let editor: [String: Any] = [
            "editor": ["tabSize": s.tabWidth, "insertSpaces": s.insertSpaces, "formatOnSave": s.formatOnSave, "detectIndentation": false,
                       "fontFamily": s.fontName.isEmpty ? "Menlo" : s.fontName, "fontSize": s.fontSize, "fontWeight": "normal"],
            "files": ["eol": "\n", "encoding": "utf8", "autoSave": "off"],
            "chat": ["fontSize": 13, "fontFamily": "default"],
        ]
        return ExtensionSettings.merge(editor, ExtensionSettings.shared.all(workspace: workspace.path))
    }

    func configurationChanged() {
        guard isRunning else { return }
        peer?.notify("configuration.change", ["configuration": configuration()])
    }

    func filesChanged(_ paths: [String]) {
        guard isRunning, !paths.isEmpty else { return }
        peer?.notify("fs.change", ["paths": Array(paths.prefix(500))])
    }

    /// Tells extensions which editor has the keyboard and where its selection is.
    func activeEditorChanged(_ editor: EditorPane?) {
        guard isRunning else { return }
        activeDebounce.call { [weak self, weak editor] in
            guard let self, self.isRunning else { return }
            var params: [String: Any] = [:]
            var signature = ""
            if let editor, editor.isTextDocument {
                let range = editor.textView.selectedRange()
                let anchor = editor.position(at: range.location)
                let active = editor.position(at: NSMaxRange(range))
                let s = AppState.shared.settings
                params = [
                    "uri": editor.uri,
                    "selections": [["anchor": LSP.position(anchor.line, anchor.character), "active": LSP.position(active.line, active.character)]],
                    "options": ["tabSize": s.tabWidth, "insertSpaces": s.insertSpaces],
                ]
                signature = "\(editor.uri)#\(range.location)-\(range.length)"
            }
            guard signature != self.lastActive else { return }
            self.lastActive = signature
            self.peer?.notify("editor.active", params)
        }
    }

    /// Word to the host from the panes its extensions fill.
    func notifyHost(_ method: String, _ params: [String: Any]) {
        guard isRunning else { return }
        peer?.notify(method, params)
    }

    func ask(_ method: String, _ params: [String: Any], completion: @escaping (Result<Any?, RPCFailure>) -> Void) {
        guard isRunning, let peer else {
            completion(.failure(RPCFailure(code: -1, message: "The extensions are not running")))
            return
        }
        peer.request(method, params, completion: completion)
    }

    /// The number VS Code gives a kind of theme: 1 is light and 2 is dark.
    private var themeKind: Int { T.isDark ? 2 : 1 }

    func themeChanged() { notifyHost("theme.changed", ["kind": themeKind]) }

    /// Runs an extension's command. One chosen from an editor's menu is given the document on show.
    func run(command id: String, arguments: [Any] = [], fromMenu: Bool = false) {
        peer?.request("command.execute", ["command": id, "arguments": arguments, "fromMenu": fromMenu]) { [weak self] result in
            if case .failure(let failure) = result { self?.intelligence.note("\(id) failed: \(failure.message)") }
        }
    }

    // MARK: Debugging

    /// Lets extensions complete or veto a launch configuration. Nil means "do not launch".
    func resolveDebug(type: String, configuration: [String: Any], completion: @escaping ([String: Any]?) -> Void) {
        guard isRunning, let peer else {
            completion(configuration)
            return
        }
        peer.request("debug.resolve", ["type": type, "configuration": configuration]) { result in
            switch result {
            case .success(let value): completion(value as? [String: Any])
            case .failure: completion(configuration)
            }
        }
    }

    /// Asks the extension for a debug type how its adapter is started.
    func debugAdapter(session: [String: Any], executable: [String: Any]?, completion: @escaping (Result<[String: Any]?, RPCFailure>) -> Void) {
        guard isRunning, let peer else {
            completion(.success(nil))
            return
        }
        var params: [String: Any] = ["session": session]
        if let executable { params["executable"] = executable }
        peer.request("debug.adapter", params) { result in
            completion(result.map { $0 as? [String: Any] })
        }
    }

    func debugEvent(_ event: String, session: [String: Any], body: [String: Any]? = nil) {
        guard isRunning else { return }
        var params: [String: Any] = ["event": event, "session": session]
        if let body { params["body"] = body }
        peer?.notify("debug.event", params)
    }

    // MARK: From the host

    private func notified(_ method: String, _ p: [String: Any]) {
        if views.notified(method, p) { return }
        switch method {
        case "providers.changed":
            var next: [String: [(Set<String>, Set<String>)]] = [:]
            for (feature, entries) in p["features"] as? [String: [[String: Any]]] ?? [:] {
                next[feature] = entries.map { (Set($0["languages"] as? [String] ?? []), Set($0["triggers"] as? [String] ?? [])) }
            }
            features = next.mapValues { $0.map { (languages: $0.0, triggers: $0.1) } }
            workspace.window?.workspaceUpdated(workspace)
        case "diagnostics.set":
            if let uri = p["uri"] as? String {
                intelligence.setDiagnostics(owner: "ext:\(p["owner"] as? String ?? "extension")", uri: uri,
                                            items: p["diagnostics"] as? [[String: Any]] ?? [])
            }
        case "output.append":
            intelligence.log(p["channel"] as? String ?? "Extensions", p["text"] as? String ?? "")
        case "output.clear":
            intelligence.output.clear(p["channel"] as? String ?? "")
        case "output.show":
            workspace.showTool(.output, focus: false)
            (workspace.pane(for: .tool(.output)) as? OutputPane)?.select(p["channel"] as? String ?? "")
        case "statusBar.update":
            guard let id = p["id"] as? String else { return }
            if p["visible"] as? Bool ?? false {
                statusItems[id] = StatusItem(text: ExtensionHost.plain(p["text"] as? String ?? ""), tooltip: p["tooltip"] as? String ?? "",
                                             command: p["command"] as? [String: Any], priority: p["priority"] as? Int ?? 0)
            } else {
                statusItems[id] = nil
            }
            workspace.window?.workspaceUpdated(workspace)
        case "window.note":
            if let message = p["message"] as? String { intelligence.note(ExtensionHost.plain(message)) }
        case "progress":
            let id = "ext:\(p["id"] as? String ?? "")"
            if p["done"] as? Bool ?? false {
                intelligence.setProgress(id, nil)
            } else {
                intelligence.setProgress(id, [p["title"] as? String, p["message"] as? String].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ": "))
            }
        case "extension.failed":
            intelligence.note("\(p["id"] as? String ?? "An extension") could not start: \(p["message"] as? String ?? "")")
        case "editor.reveal":
            if let uri = p["uri"] as? String, let path = LSP.path(uri) { intelligence.reveal(path: path, range: p["range"] as? [String: Any]) }
        case "debug.types":
            debugTypes = Set(p["types"] as? [String] ?? [])
        case "terminal.create":
            guard let id = p["id"] as? Int, !(p["hidden"] as? Bool ?? false) else { return }
            terminals[id] = workspace.newExtensionTerminal(name: p["name"] as? String ?? "Terminal", directory: p["cwd"] as? String,
                                                           shell: p["shellPath"] as? String, arguments: p["shellArgs"] as? [String] ?? [],
                                                           environment: p["env"] as? [String: String] ?? [:])
        case "terminal.sendText":
            if let id = p["id"] as? Int, let ref = terminals[id], let pane = workspace.pane(for: ref) as? TerminalPane {
                pane.typeWhenReady((p["text"] as? String ?? "") + ((p["newline"] as? Bool ?? true) ? "\n" : ""))
            }
        case "terminal.show":
            if let id = p["id"] as? Int, let ref = terminals[id] { workspace.show(ref, focus: false) }
        case "terminal.dispose":
            if let id = p["id"] as? Int, let ref = terminals.removeValue(forKey: id) { workspace.requestClose([ref]) }
        default:
            break
        }
    }

    /// Status text without VS Code's "$(icon)" marks, which have no glyphs here.
    private static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: #"\$\([a-z0-9~\-]+\)\s?"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    private func requested(_ method: String, _ p: [String: Any], _ reply: @escaping (Result<Any?, RPCFailure>) -> Void) {
        if views.requested(method, p, reply) { return }
        let window = workspace.dock.window
        switch method {
        case "window.message":
            let alert = NSAlert()
            let severity = p["severity"] as? String ?? "info"
            alert.alertStyle = severity == "error" ? .critical : (severity == "warning" ? .warning : .informational)
            alert.messageText = ExtensionHost.plain(p["message"] as? String ?? "")
            alert.informativeText = p["detail"] as? String ?? ""
            let items = p["items"] as? [String] ?? []
            items.forEach { alert.addButton(withTitle: $0) }
            alert.addButton(withTitle: "Dismiss")
            let finish: (NSApplication.ModalResponse) -> Void = { response in
                let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
                reply(.success(items.indices.contains(index) ? index : nil))
            }
            if let window { alert.beginSheetModal(for: window, completionHandler: finish) } else { finish(alert.runModal()) }
        case "window.quickPick":
            let entries = p["items"] as? [[String: Any]] ?? []
            var answered = false
            let items = entries.enumerated().map { index, entry in
                PaletteItem(title: ExtensionHost.plain(entry["label"] as? String ?? ""),
                            subtitle: [entry["description"] as? String, entry["detail"] as? String].compactMap { $0 }.joined(separator: " — ")) {
                    answered = true
                    reply(.success(index))
                }
            }
            guard let controller = workspace.window else {
                reply(.success(nil))
                return
            }
            controller.pick(placeholder: p["placeholder"] as? String ?? "Choose", items: items) {
                if !answered { reply(.success(nil)) }
            }
        case "window.inputBox":
            reply(.success(Dialog.prompt(p["prompt"] as? String ?? "Enter a value", value: p["value"] as? String ?? "",
                                         placeholder: p["placeholder"] as? String ?? "")))
        case "window.openDialog":
            let panel = NSOpenPanel()
            panel.canChooseDirectories = p["folders"] as? Bool ?? false
            panel.canChooseFiles = p["files"] as? Bool ?? true
            panel.allowsMultipleSelection = p["many"] as? Bool ?? false
            panel.message = p["title"] as? String ?? ""
            if let start = p["start"] as? String { panel.directoryURL = URL(fileURLWithPath: start) }
            reply(.success(panel.runModal() == .OK ? panel.urls.map(\.path) : nil))
        case "window.saveDialog":
            let panel = NSSavePanel()
            panel.message = p["title"] as? String ?? ""
            if let start = p["start"] as? String {
                panel.directoryURL = URL(fileURLWithPath: start.deletingLastPathComponent)
                panel.nameFieldStringValue = start.lastPathComponent
            }
            reply(.success(panel.runModal() == .OK ? panel.url?.path : nil))
        case "window.showDocument":
            guard let uri = p["uri"] as? String, let path = LSP.path(uri), FileManager.default.fileExists(atPath: path) else {
                reply(.success(false))
                return
            }
            let range = LSP.range(p["selection"])
            workspace.openFile(path, line: range.map { $0.start.line + 1 }, column: range?.start.character, focus: !(p["preserveFocus"] as? Bool ?? false))
            reply(.success(true))
        case "workspace.openDocument":
            guard let uri = p["uri"] as? String, let path = LSP.path(uri) else {
                reply(.success(nil))
                return
            }
            if let editor = workspace.existingPane(.editor(path)) as? EditorPane, editor.isTextDocument {
                reply(.success(["text": editor.text, "languageId": editor.languageID, "version": editor.documentVersion]))
            } else if let data = FileManager.default.contents(atPath: path), let text = String(data: data, encoding: .utf8) {
                reply(.success(["text": text, "languageId": LanguageID.forPath(path), "version": 1]))
            } else {
                reply(.success(nil))
            }
        case "workspace.applyEdit":
            reply(.success((p["edit"] as? [String: Any]).map { intelligence.apply(edit: $0) } ?? false))
        case "workspace.files":
            let root = workspace.path
            Core.async([FileHit].self, "files.query", ["root": root, "query": "", "limit": 200_000]) { result in
                reply(.success(((try? result.get()) ?? []).map(\.path)))
            }
        case "workspace.save":
            if let path = (p["uri"] as? String).flatMap(LSP.path), let editor = workspace.existingPane(.editor(path)) as? EditorPane {
                editor.save()
                reply(.success(!editor.isDirty))
            } else {
                reply(.success(false))
            }
        case "workspace.saveAll":
            workspace.saveAll()
            reply(.success(true))
        case "env.openExternal":
            if let url = (p["uri"] as? String).flatMap(URL.init(string:)) { reply(.success(NSWorkspace.shared.open(url))) } else { reply(.success(false)) }
        case "clipboard.read":
            reply(.success(NSPasteboard.general.string(forType: .string) ?? ""))
        case "clipboard.write":
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(p["text"] as? String ?? "", forType: .string)
            reply(.success(true))
        case "configuration.update":
            if let key = p["key"] as? String {
                ExtensionSettings.shared.set(key, to: p["value"] ?? NSNull())
                configurationChanged()
            }
            reply(.success(true))
        case "command.builtin":
            reply(.success(runBuiltin(p["id"] as? String ?? "", p["args"] as? [Any] ?? [])))
        case "debug.start":
            workspace.debugger.start(named: p["name"] as? String, configuration: p["configuration"] as? [String: Any]) { started in
                reply(.success(started))
            }
        case "debug.stop":
            workspace.debugger.stop()
            reply(.success(true))
        case "debug.customRequest":
            workspace.debugger.customRequest(p["command"] as? String ?? "", p["arguments"]) { reply(.success($0)) }
        default:
            reply(.failure(RPCFailure(code: -32601, message: "\(method) is not supported")))
        }
    }

    /// The handful of VS Code's own commands that extensions commonly run.
    private func runBuiltin(_ id: String, _ args: [Any]) -> Any? {
        let editor = workspace.activeEditor
        switch id {
        case "workbench.action.files.save": editor?.save()
        case "workbench.action.files.saveAll": workspace.saveAll()
        case "editor.action.formatDocument": editor?.assist.format()
        case "editor.action.triggerSuggest": editor?.assist.requestCompletion(trigger: nil)
        case "editor.action.rename": editor?.assist.rename()
        case "editor.action.quickFix", "editor.action.codeAction": editor?.assist.showCodeActions()
        case "editor.action.showReferences", "editor.action.goToReferences": editor?.assist.findReferences()
        case "workbench.action.reloadWindow", "workbench.action.restartExtensionHost": restart()
        case "workbench.action.openSettings", "workbench.action.openSettingsJson": workspace.window?.showPane(.settings)
        case "workbench.action.terminal.new", "workbench.action.terminal.focus": workspace.showTerminal()
        case "workbench.actions.view.problems", "workbench.panel.markers.view.focus": workspace.showTool(.problems)
        case "workbench.action.output.toggleOutput": workspace.showTool(.output)
        case "workbench.view.debug", "workbench.debug.action.focusRepl": workspace.showTool(.debug)
        case "workbench.view.extensions": workspace.showTool(.extensions)
        case "workbench.action.moveEditorToNewWindow":
            if let ref = workspace.activeDock.activePane { workspace.moveToNewWindow(ref) }
        case "workbench.action.closeActiveEditor":
            if let ref = workspace.activeDock.activePane { workspace.requestClose([ref]) }
        default:
            intelligence.log("Extensions", "An extension ran the VS Code command “\(id)”, which Utopia does not have.\n")
            return nil
        }
        return true
    }

    // MARK: CodeProvider

    func offers(_ feature: Feature, for languageID: String) -> Bool {
        guard isRunning else { return false }
        if feature == .workspaceSymbol { return !(features[feature.rawValue] ?? []).isEmpty }
        return (features[feature.rawValue] ?? []).contains { $0.languages.contains("*") || $0.languages.contains(languageID) }
    }

    private func triggers(_ feature: Feature, _ languageID: String) -> Set<String> {
        (features[feature.rawValue] ?? []).filter { $0.languages.contains("*") || $0.languages.contains(languageID) }
            .reduce(into: Set<String>()) { $0.formUnion($1.triggers) }
    }

    func completionTriggers(for languageID: String) -> Set<String> { triggers(.completion, languageID) }
    func signatureTriggers(for languageID: String) -> Set<String> { triggers(.signatureHelp, languageID) }

    func sync(uri: String, languageID: String, version: Int, text: String) {
        guard isRunning else { return }
        if let known = open[uri] {
            guard known != version else { return }
            open[uri] = version
            peer?.notify("document.change", ["uri": uri, "version": version, "text": text])
        } else {
            open[uri] = version
            peer?.notify("document.open", ["uri": uri, "languageId": languageID, "version": version, "text": text])
        }
    }

    func saved(uri: String, text: String) {
        guard isRunning, open[uri] != nil else { return }
        peer?.notify("document.save", ["uri": uri])
    }

    func close(uri: String) {
        guard isRunning, open.removeValue(forKey: uri) != nil else { return }
        peer?.notify("document.close", ["uri": uri])
    }

    func ask(_ feature: Feature, _ params: [String: Any], completion: @escaping (Any?) -> Void) {
        guard isRunning, let peer else {
            completion(nil)
            return
        }
        peer.request("provide", ["feature": feature.rawValue, "params": params]) { result in
            completion(try? result.get())
        }
    }

    func resolveCompletion(_ item: [String: Any], completion: @escaping ([String: Any]) -> Void) {
        guard isRunning, let peer else {
            completion(item)
            return
        }
        peer.request("resolveCompletion", ["item": item]) { result in
            completion(((try? result.get()) as? [String: Any]) ?? item)
        }
    }

    func resolveCodeAction(_ action: [String: Any], completion: @escaping ([String: Any]) -> Void) {
        guard isRunning, let peer else {
            completion(action)
            return
        }
        peer.request("resolveCodeAction", ["action": action]) { result in
            completion(((try? result.get()) as? [String: Any]) ?? action)
        }
    }

    func execute(command: [String: Any]) {
        guard isRunning else { return }
        peer?.request("command.execute", command) { [weak self] result in
            if case .failure(let failure) = result { self?.intelligence.note("The command failed: \(failure.message)") }
        }
    }
}
