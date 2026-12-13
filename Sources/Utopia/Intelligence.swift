import AppKit

extension Notification.Name {
    /// Posted with the workspace as object and the document's "uri" in userInfo.
    static let diagnosticsChanged = Notification.Name("utopia.diagnosticsChanged")
    /// Posted with the output store as object and the "channel" in userInfo.
    static let outputChanged = Notification.Name("utopia.outputChanged")
}

/// One problem a language server or an extension reported in a document.
struct Diagnostic {
    let line: Int
    let character: Int
    let endLine: Int
    let endCharacter: Int
    /// 1 error, 2 warning, 3 information, 4 hint.
    let severity: Int
    let message: String
    let source: String
    let code: String
    /// As it arrived, to hand back when asking for fixes.
    let raw: [String: Any]

    init?(_ d: [String: Any], owner: String) {
        guard let range = LSP.range(d["range"]) else { return nil }
        line = range.start.line
        character = range.start.character
        endLine = range.end.line
        endCharacter = range.end.character
        severity = d["severity"] as? Int ?? 1
        message = d["message"] as? String ?? ""
        source = d["source"] as? String ?? owner
        if let c = d["code"] as? String { code = c } else if let c = d["code"] as? Int { code = String(c) } else { code = "" }
        raw = d
    }

    var color: NSColor {
        switch severity {
        case 1: return T[.error]
        case 2: return T[.warning]
        case 3: return T[.accent]
        default: return T[.muted]
        }
    }

    var symbol: String {
        switch severity {
        case 1: return "xmark.circle.fill"
        case 2: return "exclamationmark.triangle.fill"
        default: return "info.circle.fill"
        }
    }
}

/// The text that servers, extensions and debuggers print, by channel.
final class OutputStore {
    private(set) var order: [String] = []
    private var text: [String: String] = [:]
    private static let limit = 400_000

    func append(_ channel: String, _ addition: String) {
        guard !addition.isEmpty else { return }
        if text[channel] == nil { order.append(channel) }
        var current = (text[channel] ?? "") + addition
        if current.count > OutputStore.limit { current = String(current.suffix(OutputStore.limit * 3 / 4)) }
        text[channel] = current
        NotificationCenter.default.post(name: .outputChanged, object: self, userInfo: ["channel": channel])
    }

    func clear(_ channel: String) {
        text[channel] = ""
        NotificationCenter.default.post(name: .outputChanged, object: self, userInfo: ["channel": channel])
    }

    func contents(_ channel: String) -> String { text[channel] ?? "" }
}

/// A place in a file, for going back to.
struct CodeLocation: Equatable {
    let path: String
    let line: Int
    let column: Int
}

/// Code intelligence for one workspace: it starts language servers as files
/// need them, keeps them (and the extension host) up to date with what is
/// being typed, gathers their answers, and holds the problems they report.
final class Intelligence {
    unowned let workspace: WorkspaceController
    let output = OutputStore()
    /// The extension host, when it is running.
    var extensions: CodeProvider?

    private var servers: [String: LanguageServer] = [:]
    private var attempts: [String: Int] = [:]
    private var notFound = Set<String>()
    private var tracked: [String: WeakEditor] = [:]
    private var dirty = Set<String>()
    private let flushDebounce = Debouncer(0.25)
    private var store: [String: [String: [Diagnostic]]] = [:]
    private var progress: [String: String] = [:]
    private var history: [CodeLocation] = []
    private var future: [CodeLocation] = []

    private struct WeakEditor {
        weak var pane: EditorPane?
    }

    init(workspace: WorkspaceController) {
        self.workspace = workspace
        workspace.onShutdown { [weak self] in self?.stopAll() }
        workspace.onDiskChange { [weak self] paths in
            self?.servers.values.forEach { $0.filesChanged(paths) }
        }
    }

    // MARK: Servers

    private func server(for languageID: String) -> LanguageServer? {
        guard AppState.shared.settings.codeIntelligence, let spec = ServerSpec.forLanguage(languageID) else { return nil }
        if let running = servers[spec.id], running.state != .stopped { return running }
        guard attempts[spec.id, default: 0] < 3 else { return nil }
        guard spec.resolved != nil else {
            if notFound.insert(spec.id).inserted, !spec.commands.isEmpty {
                let tried = spec.commands.compactMap(\.first).joined(separator: ", ")
                log("Utopia", "No language server for \(languageID) was found on this Mac (looked for: \(tried)).\n")
            }
            return nil
        }
        attempts[spec.id, default: 0] += 1
        guard let started = LanguageServer(spec: spec, root: workspace.path, intelligence: self) else { return nil }
        servers[spec.id] = started
        workspace.window?.workspaceUpdated(workspace)
        return started
    }

    func serverBecameReady(_ server: LanguageServer) {
        workspace.window?.workspaceUpdated(workspace)
    }

    func serverStopped(_ server: LanguageServer, unexpected: Bool) {
        if servers[server.spec.id] === server { servers[server.spec.id] = nil }
        clearDiagnostics(owner: server.spec.id)
        progress[server.spec.id] = nil
        workspace.window?.workspaceUpdated(workspace)
        guard unexpected else { return }
        // Start it again for the files it was serving, a limited number of times.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            for editor in self.tracked.values.compactMap(\.pane) where server.spec.languages.contains(editor.languageID) {
                self.sync(editor)
            }
        }
    }

    func stopAll() {
        servers.values.forEach { $0.stop() }
        servers = [:]
    }

    /// Stops every server and starts afresh for the files that are open.
    func restart() {
        stopAll()
        attempts = [:]
        notFound = []
        store = store.mapValues { $0.filter { $0.key.hasPrefix("ext:") } }
        tracked.values.compactMap(\.pane).forEach(sync)
        NotificationCenter.default.post(name: .diagnosticsChanged, object: workspace, userInfo: [:])
    }

    /// The names of the servers that are running, for the status bar.
    var running: [String] { servers.values.filter { $0.state != .stopped }.map(\.spec.id).sorted() }

    var statusText: String? { progress.values.sorted().first }

    private func providers(for languageID: String) -> [CodeProvider] {
        var list: [CodeProvider] = []
        if let extensions { list.append(extensions) }
        if let server = server(for: languageID) { list.append(server) }
        return list
    }

    // MARK: Documents

    func opened(_ editor: EditorPane) {
        tracked[editor.uri] = WeakEditor(pane: editor)
        Shell.whenReady { [weak self, weak editor] in
            guard let self, let editor else { return }
            self.sync(editor)
        }
    }

    /// The text changed: providers are told shortly, or at once when asked a question.
    func changed(_ editor: EditorPane) {
        dirty.insert(editor.uri)
        flushDebounce.call { [weak self] in self?.flush() }
    }

    private func flush() {
        let uris = dirty
        dirty = []
        for uri in uris {
            if let editor = tracked[uri]?.pane { sync(editor) }
        }
    }

    private func sync(_ editor: EditorPane) {
        guard editor.isTextDocument else { return }
        dirty.remove(editor.uri)
        for provider in providers(for: editor.languageID) {
            provider.sync(uri: editor.uri, languageID: editor.languageID, version: editor.documentVersion, text: editor.text)
        }
    }

    func saved(_ editor: EditorPane) {
        sync(editor)
        for provider in providers(for: editor.languageID) {
            provider.saved(uri: editor.uri, text: editor.text)
        }
    }

    func closed(_ editor: EditorPane) {
        tracked[editor.uri] = nil
        dirty.remove(editor.uri)
        extensions?.close(uri: editor.uri)
        servers.values.forEach { $0.close(uri: editor.uri) }
    }

    /// Every open document, for a provider that starts late.
    var openEditors: [EditorPane] { tracked.values.compactMap(\.pane) }

    /// Gives every provider the current text of every open document.
    func resyncAll() {
        openEditors.forEach(sync)
    }

    /// Who has reported problems: server ids, and "ext:" names for extensions.
    var diagnosticOwners: Set<String> {
        Set(store.values.flatMap(\.keys))
    }

    func hasProvider(_ feature: Feature, for editor: EditorPane) -> Bool {
        providers(for: editor.languageID).contains { $0.offers(feature, for: editor.languageID) }
    }

    func completionTriggers(for editor: EditorPane) -> Set<String> {
        providers(for: editor.languageID).reduce(into: Set<String>()) { $0.formUnion($1.completionTriggers(for: editor.languageID)) }
    }

    func signatureTriggers(for editor: EditorPane) -> Set<String> {
        providers(for: editor.languageID).reduce(into: Set<String>()) { $0.formUnion($1.signatureTriggers(for: editor.languageID)) }
    }

    // MARK: Asking

    /// Asks every provider that offers a feature for this document, and gives
    /// back each one's answer. Providers that take too long are left out.
    func ask(_ feature: Feature, in editor: EditorPane, at offset: Int? = nil, extra: [String: Any] = [:],
             timeout: TimeInterval = 4, completion: @escaping ([(provider: CodeProvider, answer: Any)]) -> Void) {
        sync(editor)
        let list = providers(for: editor.languageID).filter { $0.offers(feature, for: editor.languageID) }
        guard !list.isEmpty else {
            completion([])
            return
        }
        var params: [String: Any] = ["textDocument": ["uri": editor.uri]]
        if let offset {
            let p = editor.position(at: offset)
            params["position"] = LSP.position(p.line, p.character)
        }
        for (key, value) in extra { params[key] = value }

        var answers: [(Int, CodeProvider, Any)] = []
        var remaining = list.count
        var finished = false
        let finish = {
            guard !finished else { return }
            finished = true
            completion(answers.sorted { $0.0 < $1.0 }.map { ($0.1, $0.2) })
        }
        for (index, provider) in list.enumerated() {
            provider.ask(feature, params) { answer in
                guard !finished else { return }
                if let answer, !(answer is NSNull) { answers.append((index, provider, answer)) }
                remaining -= 1
                if remaining == 0 { finish() }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { finish() }
    }

    /// Asks about the whole workspace rather than one document.
    func askWorkspace(_ feature: Feature, _ params: [String: Any], completion: @escaping ([Any]) -> Void) {
        var list: [CodeProvider] = servers.values.filter { $0.state != .stopped }
        if let extensions { list.append(extensions) }
        guard !list.isEmpty else {
            completion([])
            return
        }
        var answers: [Any] = []
        var remaining = list.count
        var finished = false
        let finish = {
            guard !finished else { return }
            finished = true
            completion(answers)
        }
        for provider in list {
            provider.ask(feature, params) { answer in
                if let answer, !(answer is NSNull) { answers.append(answer) }
                remaining -= 1
                if remaining == 0 { finish() }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { finish() }
    }

    // MARK: Problems

    func setDiagnostics(owner: String, uri given: String, items: [[String: Any]]) {
        // Providers spell the same file's address in different ways; use one.
        let uri = LSP.path(given).map(LSP.uri) ?? given
        let list = items.compactMap { Diagnostic($0, owner: owner) }
        if list.isEmpty {
            store[uri]?[owner] = nil
            if store[uri]?.isEmpty ?? false { store[uri] = nil }
        } else {
            store[uri, default: [:]][owner] = list
        }
        NotificationCenter.default.post(name: .diagnosticsChanged, object: workspace, userInfo: ["uri": uri])
        workspace.window?.workspaceUpdated(workspace)
    }

    func clearDiagnostics(owner: String) {
        for uri in Array(store.keys) {
            store[uri]?[owner] = nil
            if store[uri]?.isEmpty ?? false { store[uri] = nil }
        }
        NotificationCenter.default.post(name: .diagnosticsChanged, object: workspace, userInfo: [:])
    }

    func diagnostics(for uri: String) -> [Diagnostic] {
        (store[uri]?.values.flatMap { $0 } ?? []).sorted { ($0.line, $0.character) < ($1.line, $1.character) }
    }

    /// Every document with problems, worst first within each.
    var allDiagnostics: [(uri: String, items: [Diagnostic])] {
        store.keys.sorted().map { ($0, diagnostics(for: $0)) }.filter { !$0.1.isEmpty }
    }

    var counts: (errors: Int, warnings: Int) {
        var errors = 0
        var warnings = 0
        for owners in store.values {
            for item in owners.values.flatMap({ $0 }) {
                if item.severity == 1 { errors += 1 } else if item.severity == 2 { warnings += 1 }
            }
        }
        return (errors, warnings)
    }

    // MARK: Called by providers

    func log(_ channel: String, _ text: String) {
        output.append(channel, text)
    }

    /// A message worth a moment in the status bar.
    func note(_ message: String) {
        log("Utopia", message + "\n")
        let line = message.split(separator: "\n").first.map(String.init) ?? message
        workspace.window?.setStatus(String(line.prefix(140)))
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            guard let self else { return }
            self.workspace.window?.clearStatus(ifShowing: String(line.prefix(140)))
        }
    }

    func setProgress(_ owner: String, _ text: String?) {
        progress[owner] = text.map { String($0.prefix(90)) }
        workspace.window?.workspaceUpdated(workspace)
    }

    /// Settings a server asks for, by section, from the extension settings.
    func configuration(section: String?) -> Any {
        ExtensionSettings.shared.value(section: section, workspace: workspace.path) ?? NSNull()
    }

    func reveal(path: String, range: [String: Any]?) {
        let r = LSP.range(range)
        workspace.openFile(path, line: r.map { $0.start.line + 1 }, column: r?.start.character)
    }

    // MARK: Going places

    /// Remembers where the user is, before jumping somewhere else.
    func pushLocation() {
        guard let editor = workspace.activeEditor else { return }
        let p = editor.cursorPosition
        let here = CodeLocation(path: editor.path, line: p.line, column: p.column - 1)
        if history.last != here { history.append(here) }
        if history.count > 100 { history.removeFirst() }
        future = []
    }

    func goBack() {
        guard let target = history.popLast() else {
            NSSound.beep()
            return
        }
        if let editor = workspace.activeEditor {
            let p = editor.cursorPosition
            future.append(CodeLocation(path: editor.path, line: p.line, column: p.column - 1))
        }
        workspace.openFile(target.path, line: target.line, column: target.column)
    }

    func goForward() {
        guard let target = future.popLast() else {
            NSSound.beep()
            return
        }
        if let editor = workspace.activeEditor {
            let p = editor.cursorPosition
            history.append(CodeLocation(path: editor.path, line: p.line, column: p.column - 1))
        }
        workspace.openFile(target.path, line: target.line, column: target.column)
    }

    /// Opens a location a provider gave, selecting what it points at.
    func open(uri: String, range: [String: Any]) {
        guard let path = LSP.path(uri), let r = LSP.range(range) else { return }
        pushLocation()
        let length = r.start.line == r.end.line ? max(0, r.end.character - r.start.character) : 0
        workspace.openFile(path, line: r.start.line + 1, column: r.start.character, select: length)
    }

    // MARK: Edits across files

    /// Applies a workspace edit: text changes to any number of files, and
    /// files created, renamed or deleted. Open files change in their editors
    /// (and can be undone there); others are rewritten on disk.
    @discardableResult
    func apply(edit: [String: Any]) -> Bool {
        var ok = true
        if let changes = edit["documentChanges"] as? [[String: Any]] {
            for change in changes {
                switch change["kind"] as? String {
                case "create":
                    if let path = (change["uri"] as? String).flatMap(LSP.path), !FileManager.default.fileExists(atPath: path) {
                        try? FileManager.default.createDirectory(atPath: path.deletingLastPathComponent, withIntermediateDirectories: true)
                        ok = FileManager.default.createFile(atPath: path, contents: Data()) && ok
                    }
                case "rename":
                    if let from = (change["oldUri"] as? String).flatMap(LSP.path), let to = (change["newUri"] as? String).flatMap(LSP.path) {
                        do { try FileManager.default.moveItem(atPath: from, toPath: to) } catch { ok = false }
                    }
                case "delete":
                    if let path = (change["uri"] as? String).flatMap(LSP.path) {
                        do { try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil) } catch { ok = false }
                    }
                default:
                    if let uri = (change["textDocument"] as? [String: Any])?["uri"] as? String, let edits = change["edits"] as? [[String: Any]] {
                        ok = apply(textEdits: edits, to: uri) && ok
                    }
                }
            }
        } else if let changes = edit["changes"] as? [String: Any] {
            for (uri, edits) in changes {
                ok = apply(textEdits: edits as? [[String: Any]] ?? [], to: uri) && ok
            }
        }
        return ok
    }

    func apply(textEdits edits: [[String: Any]], to uri: String) -> Bool {
        guard !edits.isEmpty else { return true }
        guard let path = LSP.path(uri) else { return false }
        if let editor = workspace.existingPane(.editor(path)) as? EditorPane {
            editor.apply(textEdits: edits)
            return true
        }
        guard let data = FileManager.default.contents(atPath: path), let text = String(data: data, encoding: .utf8) else { return false }
        let changed = TextEdits.apply(edits, to: text)
        do {
            try changed.write(toFile: path, atomically: true, encoding: .utf8)
            return true
        } catch {
            return false
        }
    }
}

/// Applying the protocol's text edits to plain text.
enum TextEdits {
    /// The UTF-16 offset of the start of every line.
    static func lineStarts(_ text: NSString) -> [Int] {
        var starts = [0]
        let length = text.length
        var i = 0
        let chunk = 1 << 16
        var buffer = [unichar](repeating: 0, count: chunk)
        while i < length {
            let n = min(chunk, length - i)
            text.getCharacters(&buffer, range: NSRange(location: i, length: n))
            for j in 0..<n where buffer[j] == 10 { starts.append(i + j + 1) }
            i += n
        }
        return starts
    }

    static func offset(line: Int, character: Int, starts: [Int], length: Int) -> Int {
        guard line >= 0 else { return 0 }
        guard line < starts.count else { return length }
        let lineEnd = line + 1 < starts.count ? starts[line + 1] - 1 : length
        return min(max(starts[line] + max(0, character), starts[line]), max(lineEnd, starts[line]))
    }

    /// The edits as ranges in the text, last first, so applying them in that
    /// order leaves the earlier ranges valid.
    static func ranges(_ edits: [[String: Any]], in text: NSString, starts: [Int]) -> [(NSRange, String)] {
        let length = text.length
        let mapped: [(Int, NSRange, String)] = edits.enumerated().compactMap { index, edit in
            guard let range = LSP.range(edit["range"] ?? edit["replace"] ?? edit["insert"]) else { return nil }
            let from = offset(line: range.start.line, character: range.start.character, starts: starts, length: length)
            let to = offset(line: range.end.line, character: range.end.character, starts: starts, length: length)
            return (index, NSRange(location: from, length: max(0, to - from)), edit["newText"] as? String ?? "")
        }
        // Edits at one spot keep the order they were given in.
        return mapped.sorted { a, b in
            a.1.location != b.1.location ? a.1.location > b.1.location : a.0 > b.0
        }.map { ($0.1, $0.2) }
    }

    static func apply(_ edits: [[String: Any]], to text: String) -> String {
        let ns = NSMutableString(string: text)
        for (range, replacement) in ranges(edits, in: ns, starts: lineStarts(ns)) where NSMaxRange(range) <= ns.length {
            ns.replaceCharacters(in: range, with: replacement)
        }
        return ns as String
    }
}
