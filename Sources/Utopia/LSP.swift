import Foundation

/// What code intelligence can be asked for.
enum Feature: String, CaseIterable {
    case completion, hover, definition, typeDefinition, implementation, references
    case documentSymbol, workspaceSymbol, codeAction, formatting, rename, signatureHelp

    /// The language-server method for it.
    var method: String {
        switch self {
        case .workspaceSymbol: return "workspace/symbol"
        default: return "textDocument/\(rawValue)"
        }
    }

    /// Where a server says whether it offers it.
    var capability: String {
        switch self {
        case .formatting: return "documentFormattingProvider"
        default: return "\(rawValue)Provider"
        }
    }
}

/// Something that answers code-intelligence questions about documents: a
/// language server, or the extension host on behalf of its extensions.
protocol CodeProvider: AnyObject {
    var name: String { get }
    func offers(_ feature: Feature, for languageID: String) -> Bool
    func completionTriggers(for languageID: String) -> Set<String>
    func signatureTriggers(for languageID: String) -> Set<String>
    /// Makes sure the provider has this text for the document, opening it if need be.
    func sync(uri: String, languageID: String, version: Int, text: String)
    func saved(uri: String, text: String)
    func close(uri: String)
    /// Asks a question. `params` is in the language-server protocol's shape,
    /// and so is the answer; nil means "nothing to say".
    func ask(_ feature: Feature, _ params: [String: Any], completion: @escaping (Any?) -> Void)
    func resolveCompletion(_ item: [String: Any], completion: @escaping ([String: Any]) -> Void)
    func resolveCodeAction(_ action: [String: Any], completion: @escaping ([String: Any]) -> Void)
    func execute(command: [String: Any])
}

enum LSP {
    static func uri(_ path: String) -> String {
        URL(fileURLWithPath: path).absoluteString
    }

    static func path(_ uri: String) -> String? {
        guard let url = URL(string: uri), url.isFileURL else { return nil }
        return url.path
    }

    static func position(_ value: Any?) -> (line: Int, character: Int)? {
        guard let d = value as? [String: Any], let line = d["line"] as? Int, let character = d["character"] as? Int else { return nil }
        return (line, character)
    }

    static func range(_ value: Any?) -> (start: (line: Int, character: Int), end: (line: Int, character: Int))? {
        guard let d = value as? [String: Any], let start = position(d["start"]), let end = position(d["end"]) else { return nil }
        return (start, end)
    }

    static func position(_ line: Int, _ character: Int) -> [String: Any] {
        ["line": line, "character": character]
    }

    /// A location, whichever of the protocol's shapes it came in.
    static func location(_ value: Any?) -> (uri: String, range: [String: Any])? {
        guard let d = value as? [String: Any] else { return nil }
        if let uri = d["uri"] as? String, let range = d["range"] as? [String: Any] { return (uri, range) }
        if let uri = d["targetUri"] as? String, let range = (d["targetSelectionRange"] ?? d["targetRange"]) as? [String: Any] {
            return (uri, range)
        }
        return nil
    }

    static func locations(_ value: Any?) -> [(uri: String, range: [String: Any])] {
        if let list = value as? [Any] { return list.compactMap(location) }
        return location(value).map { [$0] } ?? []
    }

    /// Plain text from the protocol's several ways of carrying documentation.
    static func markup(_ value: Any?) -> String {
        if let s = value as? String { return s }
        if let d = value as? [String: Any] {
            if let language = d["language"] as? String, let v = d["value"] as? String { return "```\(language)\n\(v)\n```" }
            return d["value"] as? String ?? ""
        }
        if let list = value as? [Any] { return list.map(markup).filter { !$0.isEmpty }.joined(separator: "\n\n") }
        return ""
    }
}

/// Maps file names to the language ids that servers and extensions use.
enum LanguageID {
    /// Languages that extensions add: id, file extensions, exact file names.
    static var contributed: [(id: String, extensions: [String], names: [String])] = []

    private static let byExtension: [String: String] = [
        "swift": "swift", "rs": "rust", "c": "c", "h": "c", "cpp": "cpp", "cc": "cpp", "cxx": "cpp", "hpp": "cpp", "hh": "cpp",
        "hxx": "cpp", "m": "objective-c", "mm": "objective-cpp", "py": "python", "pyi": "python", "js": "javascript",
        "mjs": "javascript", "cjs": "javascript", "jsx": "javascriptreact", "ts": "typescript", "mts": "typescript",
        "cts": "typescript", "tsx": "typescriptreact", "go": "go", "json": "json", "jsonc": "jsonc", "yaml": "yaml",
        "yml": "yaml", "html": "html", "htm": "html", "css": "css", "scss": "scss", "less": "less", "md": "markdown",
        "markdown": "markdown", "sh": "shellscript", "bash": "shellscript", "zsh": "shellscript", "lua": "lua", "zig": "zig",
        "rb": "ruby", "java": "java", "kt": "kotlin", "kts": "kotlin", "cs": "csharp", "php": "php", "toml": "toml",
        "xml": "xml", "sql": "sql", "dart": "dart", "ex": "elixir", "exs": "elixir", "hs": "haskell", "tf": "terraform",
        "vue": "vue", "svelte": "svelte", "ps1": "powershell", "r": "r", "nix": "nix", "gd": "gdscript", "bicep": "bicep",
        "txt": "plaintext", "tex": "latex", "scala": "scala", "erl": "erlang", "clj": "clojure", "fs": "fsharp",
    ]

    private static let byName: [String: String] = [
        "Dockerfile": "dockerfile", "Makefile": "makefile", "makefile": "makefile", "CMakeLists.txt": "cmake",
        "Cargo.lock": "toml", "Package.resolved": "json", ".gitignore": "ignore", "Gemfile": "ruby", "Rakefile": "ruby",
    ]

    static func forPath(_ path: String) -> String {
        let name = path.lastPathComponent
        let ext = path.pathExtension.lowercased()
        for language in contributed {
            if language.names.contains(name) || (!ext.isEmpty && language.extensions.contains("." + ext)) { return language.id }
        }
        if let id = byName[name] { return id }
        return byExtension[ext] ?? "plaintext"
    }
}

/// A language server Utopia knows how to start.
struct ServerSpec {
    let id: String
    let languages: [String]
    /// Command lines to try, in order; the first whose program exists is used.
    let commands: [[String]]

    static let builtin: [ServerSpec] = [
        ServerSpec(id: "sourcekit-lsp", languages: ["swift"], commands: [["sourcekit-lsp"]]),
        ServerSpec(id: "clangd", languages: ["c", "cpp", "objective-c", "objective-cpp"], commands: [["clangd", "--background-index"]]),
        ServerSpec(id: "rust-analyzer", languages: ["rust"], commands: [["rust-analyzer"]]),
        ServerSpec(id: "gopls", languages: ["go"], commands: [["gopls"]]),
        ServerSpec(id: "python", languages: ["python"], commands: [
            ["basedpyright-langserver", "--stdio"], ["pyright-langserver", "--stdio"], ["pylsp"], ["ruff", "server"],
        ]),
        ServerSpec(id: "typescript", languages: ["typescript", "typescriptreact", "javascript", "javascriptreact"], commands: [
            ["vtsls", "--stdio"], ["typescript-language-server", "--stdio"],
        ]),
        ServerSpec(id: "json", languages: ["json", "jsonc"], commands: [["vscode-json-language-server", "--stdio"]]),
        ServerSpec(id: "html", languages: ["html"], commands: [["vscode-html-language-server", "--stdio"]]),
        ServerSpec(id: "css", languages: ["css", "scss", "less"], commands: [["vscode-css-language-server", "--stdio"]]),
        ServerSpec(id: "yaml", languages: ["yaml"], commands: [["yaml-language-server", "--stdio"]]),
        ServerSpec(id: "bash", languages: ["shellscript"], commands: [["bash-language-server", "start"]]),
        ServerSpec(id: "lua", languages: ["lua"], commands: [["lua-language-server"]]),
        ServerSpec(id: "zig", languages: ["zig"], commands: [["zls"]]),
        ServerSpec(id: "ruby", languages: ["ruby"], commands: [["ruby-lsp"], ["solargraph", "stdio"]]),
        ServerSpec(id: "toml", languages: ["toml"], commands: [["taplo", "lsp", "stdio"]]),
        ServerSpec(id: "php", languages: ["php"], commands: [["intelephense", "--stdio"], ["phpactor", "language-server"]]),
        ServerSpec(id: "csharp", languages: ["csharp"], commands: [["csharp-ls"], ["OmniSharp", "-lsp"]]),
        ServerSpec(id: "dart", languages: ["dart"], commands: [["dart", "language-server"]]),
        ServerSpec(id: "elixir", languages: ["elixir"], commands: [["elixir-ls"], ["expert"]]),
        ServerSpec(id: "haskell", languages: ["haskell"], commands: [["haskell-language-server-wrapper", "--lsp"]]),
        ServerSpec(id: "terraform", languages: ["terraform"], commands: [["terraform-ls", "serve"]]),
        ServerSpec(id: "kotlin", languages: ["kotlin"], commands: [["kotlin-language-server"], ["kotlin-lsp", "--stdio"]]),
        ServerSpec(id: "java", languages: ["java"], commands: [["jdtls"]]),
        ServerSpec(id: "nix", languages: ["nix"], commands: [["nil"], ["nixd"]]),
        ServerSpec(id: "gdscript", languages: [], commands: []),
    ]

    /// The server for a language: the user's own if they set one, else a built-in one.
    static func forLanguage(_ languageID: String) -> ServerSpec? {
        if let line = AppState.shared.settings.languageServers[languageID], !line.trimmingCharacters(in: .whitespaces).isEmpty {
            return ServerSpec(id: "user-\(languageID)", languages: [languageID], commands: [Shell.words(line)])
        }
        return builtin.first { $0.languages.contains(languageID) }
    }

    /// The first command whose program is installed.
    var resolved: (program: String, args: [String])? {
        for command in commands {
            guard let first = command.first, let program = Shell.which(first) else { continue }
            return (program, Array(command.dropFirst()))
        }
        return nil
    }
}

/// One running language server, for one workspace.
final class LanguageServer: CodeProvider {
    enum State {
        case starting, ready, stopped
    }

    let spec: ServerSpec
    let root: String
    private(set) var state: State = .starting
    private var peer: RPCPeer?
    private var capabilities: [String: Any] = [:]
    private var registered = Set<String>()
    private var waiting: [() -> Void] = []
    private var open: [String: Int] = [:]
    private weak var intelligence: Intelligence?
    private var progress: [String: String] = [:]

    var name: String { spec.id }

    init?(spec: ServerSpec, root: String, intelligence: Intelligence) {
        guard let (program, args) = spec.resolved else { return nil }
        self.spec = spec
        self.root = root
        self.intelligence = intelligence
        do {
            let transport = try Transport.start(command: program, args: args, cwd: root)
            let peer = RPCPeer(transport: transport)
            self.peer = peer
            transport.onStderr = { [weak self] text in self?.log(text) }
            transport.onExit = { [weak self] code in self?.exited(code) }
            peer.onNotification = { [weak self] method, params in self?.notified(method, params) }
            peer.onRequest = { [weak self] method, params, reply in self?.requested(method, params, reply) }
            log("Started \(program) \(args.joined(separator: " "))\n")
            initialize()
        } catch {
            intelligence.log(spec.id, "Could not start: \(error.localizedDescription)\n")
            return nil
        }
    }

    private func log(_ text: String) {
        intelligence?.log(spec.id, text)
    }

    private func initialize() {
        let params: [String: Any] = [
            "processId": Int(ProcessInfo.processInfo.processIdentifier),
            "clientInfo": ["name": "Utopia", "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"],
            "rootPath": root,
            "rootUri": LSP.uri(root),
            "workspaceFolders": [["uri": LSP.uri(root), "name": root.lastPathComponent]],
            "capabilities": LanguageServer.clientCapabilities,
        ]
        peer?.request("initialize", params) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let value):
                self.capabilities = ((value as? [String: Any])?["capabilities"] as? [String: Any]) ?? [:]
                self.peer?.notify("initialized", [String: Any]())
                self.state = .ready
                let work = self.waiting
                self.waiting = []
                work.forEach { $0() }
                self.intelligence?.serverBecameReady(self)
            case .failure(let failure):
                self.log("initialize failed: \(failure.message)\n")
                self.stop()
            }
        }
    }

    private static let clientCapabilities: [String: Any] = [
        "general": ["positionEncodings": ["utf-16"]],
        "textDocument": [
            "synchronization": ["didSave": true, "dynamicRegistration": false],
            "completion": [
                "completionItem": [
                    "snippetSupport": true, "documentationFormat": ["markdown", "plaintext"], "deprecatedSupport": true,
                    "insertReplaceSupport": true, "labelDetailsSupport": true,
                    "resolveSupport": ["properties": ["documentation", "detail", "additionalTextEdits"]],
                ],
                "contextSupport": true,
            ],
            "hover": ["contentFormat": ["markdown", "plaintext"]],
            "signatureHelp": [
                "signatureInformation": ["documentationFormat": ["markdown", "plaintext"], "parameterInformation": ["labelOffsetSupport": true],
                                         "activeParameterSupport": true],
                "contextSupport": true,
            ],
            "definition": ["linkSupport": true], "typeDefinition": ["linkSupport": true], "implementation": ["linkSupport": true],
            "references": [String: Any](),
            "documentSymbol": ["hierarchicalDocumentSymbolSupport": true],
            "codeAction": [
                "codeActionLiteralSupport": ["codeActionKind": ["valueSet": ["", "quickfix", "refactor", "refactor.extract", "refactor.inline",
                                                                             "refactor.rewrite", "source", "source.organizeImports"]]],
                "resolveSupport": ["properties": ["edit"]], "dataSupport": true, "isPreferredSupport": true,
            ],
            "formatting": [String: Any](), "rename": ["prepareSupport": false],
            "publishDiagnostics": ["relatedInformation": true, "versionSupport": true, "codeDescriptionSupport": true,
                                   "tagSupport": ["valueSet": [1, 2]]],
        ],
        "workspace": [
            "applyEdit": true, "configuration": true, "workspaceFolders": true,
            "workspaceEdit": ["documentChanges": true, "resourceOperations": ["create", "rename", "delete"]],
            "symbol": [String: Any](), "executeCommand": [String: Any](),
            "didChangeWatchedFiles": ["dynamicRegistration": true],
        ],
        "window": ["workDoneProgress": true, "showMessage": [String: Any](), "showDocument": ["support": true]],
    ]

    /// Runs work once the server has answered `initialize`.
    private func whenReady(_ work: @escaping () -> Void) {
        switch state {
        case .ready: work()
        case .starting: waiting.append(work)
        case .stopped: break
        }
    }

    func stop() {
        guard state != .stopped else { return }
        let wasReady = state == .ready
        state = .stopped
        waiting = []
        if wasReady {
            // Ask nicely first; the transport is killed a moment later regardless.
            peer?.request("shutdown") { [weak self] _ in self?.peer?.notify("exit") }
            let transport = peer?.transport
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { transport?.stop() }
        } else {
            peer?.transport.stop()
        }
        peer?.failAll("The language server stopped")
    }

    private func exited(_ code: Int?) {
        log("Exited\(code.map { " with code \($0)" } ?? "")\n")
        let unexpected = state != .stopped
        state = .stopped
        peer?.failAll("The language server exited")
        intelligence?.serverStopped(self, unexpected: unexpected)
    }

    // MARK: From the server

    private func notified(_ method: String, _ params: Any?) {
        let p = params as? [String: Any] ?? [:]
        switch method {
        case "textDocument/publishDiagnostics":
            if let uri = p["uri"] as? String {
                intelligence?.setDiagnostics(owner: spec.id, uri: uri, items: p["diagnostics"] as? [[String: Any]] ?? [])
            }
        case "window/logMessage":
            if let message = p["message"] as? String { log(message + "\n") }
        case "window/showMessage":
            if let message = p["message"] as? String {
                log(message + "\n")
                intelligence?.note("\(spec.id): \(message)")
            }
        case "$/progress":
            guard let value = p["value"] as? [String: Any] else { return }
            let token = "\(p["token"] ?? "")"
            switch value["kind"] as? String {
            case "begin":
                progress[token] = value["title"] as? String ?? spec.id
                intelligence?.setProgress(spec.id, [progress[token], value["message"] as? String].compactMap { $0 }.joined(separator: ": "))
            case "report":
                if let message = value["message"] as? String {
                    intelligence?.setProgress(spec.id, [progress[token], message].compactMap { $0 }.joined(separator: ": "))
                }
            default:
                progress[token] = nil
                if progress.isEmpty { intelligence?.setProgress(spec.id, nil) }
            }
        default:
            break
        }
    }

    private func requested(_ method: String, _ params: Any?, _ reply: @escaping (Result<Any?, RPCFailure>) -> Void) {
        let p = params as? [String: Any] ?? [:]
        switch method {
        case "workspace/configuration":
            let items = p["items"] as? [[String: Any]] ?? []
            reply(.success(items.map { intelligence?.configuration(section: $0["section"] as? String) ?? NSNull() }))
        case "client/registerCapability":
            for registration in p["registrations"] as? [[String: Any]] ?? [] {
                if let m = registration["method"] as? String { registered.insert(m) }
            }
            reply(.success(nil))
        case "client/unregisterCapability":
            for registration in (p["unregisterations"] ?? p["unregistrations"]) as? [[String: Any]] ?? [] {
                if let m = registration["method"] as? String { registered.remove(m) }
            }
            reply(.success(nil))
        case "window/workDoneProgress/create", "workspace/semanticTokens/refresh", "workspace/inlayHint/refresh",
             "workspace/codeLens/refresh", "workspace/diagnostic/refresh", "workspace/inlineValue/refresh":
            reply(.success(nil))
        case "workspace/applyEdit":
            let applied = (p["edit"] as? [String: Any]).map { intelligence?.apply(edit: $0) ?? false } ?? false
            reply(.success(["applied": applied]))
        case "workspace/workspaceFolders":
            reply(.success([["uri": LSP.uri(root), "name": root.lastPathComponent]]))
        case "window/showMessageRequest":
            if let message = p["message"] as? String { intelligence?.note("\(spec.id): \(message)") }
            reply(.success(nil))
        case "window/showDocument":
            if let uri = p["uri"] as? String, let path = LSP.path(uri) {
                intelligence?.reveal(path: path, range: p["selection"] as? [String: Any])
                reply(.success(["success": true]))
            } else {
                reply(.success(["success": false]))
            }
        default:
            reply(.failure(RPCFailure(code: -32601, message: "\(method) is not supported")))
        }
    }

    // MARK: CodeProvider

    private func has(_ key: String) -> Bool {
        if let flag = capabilities[key] as? Bool { return flag }
        return capabilities[key] is [String: Any]
    }

    func offers(_ feature: Feature, for languageID: String) -> Bool {
        guard state != .stopped, spec.languages.contains(languageID) else { return false }
        // Until the server has said what it can do, assume it can.
        if state == .starting { return true }
        return has(feature.capability) || registered.contains(feature.method)
    }

    private func triggers(_ key: String) -> Set<String> {
        Set(((capabilities[key] as? [String: Any])?["triggerCharacters"] as? [String]) ?? [])
    }

    func completionTriggers(for languageID: String) -> Set<String> { triggers("completionProvider") }
    func signatureTriggers(for languageID: String) -> Set<String> { triggers("signatureHelpProvider") }

    func sync(uri: String, languageID: String, version: Int, text: String) {
        guard state != .stopped else { return }
        if let known = open[uri] {
            guard known != version else { return }
            open[uri] = version
            whenReady { [weak self] in
                self?.peer?.notify("textDocument/didChange", [
                    "textDocument": ["uri": uri, "version": version],
                    "contentChanges": [["text": text]],
                ])
            }
        } else {
            open[uri] = version
            whenReady { [weak self] in
                self?.peer?.notify("textDocument/didOpen", [
                    "textDocument": ["uri": uri, "languageId": languageID, "version": version, "text": text],
                ])
            }
        }
    }

    func saved(uri: String, text: String) {
        guard open[uri] != nil else { return }
        whenReady { [weak self] in
            self?.peer?.notify("textDocument/didSave", ["textDocument": ["uri": uri], "text": text])
        }
    }

    func close(uri: String) {
        guard open.removeValue(forKey: uri) != nil else { return }
        whenReady { [weak self] in
            self?.peer?.notify("textDocument/didClose", ["textDocument": ["uri": uri]])
        }
    }

    func ask(_ feature: Feature, _ params: [String: Any], completion: @escaping (Any?) -> Void) {
        guard state != .stopped else {
            completion(nil)
            return
        }
        whenReady { [weak self] in
            guard let self, let peer = self.peer else {
                completion(nil)
                return
            }
            peer.request(feature.method, params) { result in
                completion(try? result.get())
            }
        }
    }

    func resolveCompletion(_ item: [String: Any], completion: @escaping ([String: Any]) -> Void) {
        let resolves = (capabilities["completionProvider"] as? [String: Any])?["resolveProvider"] as? Bool ?? false
        guard resolves, state == .ready, let peer else {
            completion(item)
            return
        }
        peer.request("completionItem/resolve", item) { result in
            completion(((try? result.get()) as? [String: Any]) ?? item)
        }
    }

    func resolveCodeAction(_ action: [String: Any], completion: @escaping ([String: Any]) -> Void) {
        let resolves = (capabilities["codeActionProvider"] as? [String: Any])?["resolveProvider"] as? Bool ?? false
        guard resolves, state == .ready, let peer else {
            completion(action)
            return
        }
        peer.request("codeAction/resolve", action) { result in
            completion(((try? result.get()) as? [String: Any]) ?? action)
        }
    }

    func execute(command: [String: Any]) {
        guard let id = command["command"] as? String else { return }
        whenReady { [weak self] in
            self?.peer?.request("workspace/executeCommand", ["command": id, "arguments": command["arguments"] ?? [Any]()]) { _ in }
        }
    }

    /// Tells the server that files it is watching changed on disk.
    func filesChanged(_ paths: [String]) {
        guard state == .ready, registered.contains("workspace/didChangeWatchedFiles") else { return }
        let changes = paths.prefix(200).map { path -> [String: Any] in
            ["uri": LSP.uri(path), "type": FileManager.default.fileExists(atPath: path) ? 2 : 3]
        }
        peer?.notify("workspace/didChangeWatchedFiles", ["changes": changes])
    }
}
