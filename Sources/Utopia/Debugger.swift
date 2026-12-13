import AppKit

extension Notification.Name {
    /// Posted with the workspace as object whenever the debugger's state changes.
    static let debugChanged = Notification.Name("utopia.debugChanged")
}

/// Debugging for one workspace, through the Debug Adapter Protocol: the same
/// protocol VS Code speaks to its debuggers. `lldb-dap`, which comes with
/// Apple's developer tools, is used for Swift, Rust, C and C++; debuggers
/// from extensions are started the way the extension says.
final class Debugger {
    enum State: String {
        case idle, starting, running, paused
    }

    struct Frame {
        let id: Int
        let name: String
        let path: String?
        let line: Int
    }

    final class Variable {
        let name: String
        let value: String
        let type: String
        let reference: Int
        var children: [Variable]?

        init(name: String, value: String, type: String, reference: Int) {
            self.name = name
            self.value = value
            self.type = type
            self.reference = reference
        }
    }

    unowned let workspace: WorkspaceController
    private(set) var state: State = .idle
    private(set) var configuration: [String: Any] = [:]
    private(set) var frames: [Frame] = []
    private(set) var selectedFrame = 0
    private(set) var scopes: [Variable] = []
    private(set) var stopReason = ""
    private var transport: Transport?
    private var sequence = 1
    private var pending: [Int: (Bool, [String: Any], String) -> Void] = [:]
    private var capabilities: [String: Any] = [:]
    private var thread: Int?
    private var sessionID = ""
    private weak var markedEditor: EditorPane?
    private var lastConfiguration: [String: Any]?
    static let console = "Debug Console"

    init(workspace: WorkspaceController) {
        self.workspace = workspace
        workspace.onShutdown { [weak self] in self?.stop() }
        workspace.onBreakpointsChange { [weak self] file in
            guard let self, self.state == .running || self.state == .paused else { return }
            self.sendBreakpoints(for: file)
        }
    }

    var isActive: Bool { state != .idle }
    var name: String { configuration["name"] as? String ?? "" }

    private func changed() {
        NotificationCenter.default.post(name: .debugChanged, object: workspace)
        workspace.window?.workspaceUpdated(workspace)
    }

    private func print(_ text: String) {
        workspace.intelligence.output.append(Debugger.console, text)
    }

    // MARK: Configurations

    /// What can be launched: the workspace's `.vscode/launch.json`, then the
    /// programs found in the usual build folders.
    func configurations() -> [[String: Any]] {
        var out: [[String: Any]] = []
        let file = workspace.path.appendingPath(".vscode/launch.json")
        if let text = try? String(contentsOfFile: file, encoding: .utf8),
           let parsed = (try? Core.call(JSONValue.self, "jsonc.parse", ["text": text]))?.object as? [String: Any] {
            out += (parsed["configurations"] as? [[String: Any]] ?? []).filter { $0["name"] is String }
        }
        // Programs built by Cargo and by the Swift package manager.
        for folder in ["target/debug", ".build/debug"] {
            let dir = workspace.path.appendingPath(folder)
            for entry in ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted() {
                let path = dir.appendingPath(entry)
                guard entry.pathExtension.isEmpty, !entry.hasPrefix("."), !isDirectory(path),
                      FileManager.default.isExecutableFile(atPath: path) else { continue }
                out.append(["type": "lldb-dap", "request": "launch", "name": "\(entry) (\(folder))", "program": path, "cwd": workspace.path])
            }
        }
        return out
    }

    /// Replaces VS Code's ${…} variables in a launch configuration.
    private func substitute(_ value: Any) -> Any {
        if let text = value as? String {
            let editorPath = workspace.activeEditor?.path ?? ""
            var out = text
            let pairs: [(String, String)] = [
                ("${workspaceFolder}", workspace.path), ("${workspaceRoot}", workspace.path),
                ("${workspaceFolderBasename}", workspace.path.lastPathComponent),
                ("${file}", editorPath), ("${fileBasename}", editorPath.lastPathComponent),
                ("${fileDirname}", editorPath.deletingLastPathComponent),
                ("${fileBasenameNoExtension}", (editorPath.lastPathComponent as NSString).deletingPathExtension),
                ("${fileExtname}", editorPath.pathExtension.isEmpty ? "" : "." + editorPath.pathExtension),
                ("${relativeFile}", editorPath.relative(to: workspace.path)), ("${cwd}", workspace.path), ("${pathSeparator}", "/"),
                ("${userHome}", NSHomeDirectory()),
            ]
            for (name, replacement) in pairs { out = out.replacingOccurrences(of: name, with: replacement) }
            while let open = out.range(of: "${env:"), let close = out.range(of: "}", range: open.upperBound..<out.endIndex) {
                let name = String(out[open.upperBound..<close.lowerBound])
                out.replaceSubrange(open.lowerBound..<close.upperBound, with: Shell.environment[name] ?? "")
            }
            return out
        }
        if let list = value as? [Any] { return list.map(substitute) }
        if let dict = value as? [String: Any] { return dict.mapValues(substitute) }
        return value
    }

    // MARK: Starting and stopping

    /// Starts debugging: a configuration given outright, one found by name,
    /// the one used last, or the first there is.
    func start(named name: String? = nil, configuration given: [String: Any]? = nil, completion: ((Bool) -> Void)? = nil) {
        guard state == .idle else {
            completion?(false)
            return
        }
        let all = configurations()
        guard let chosen = given ?? all.first(where: { $0["name"] as? String == name }) ?? (name == nil ? (lastConfiguration ?? all.first) : nil) else {
            workspace.intelligence.note(all.isEmpty
                ? "There is nothing to debug yet: build the program, or add a .vscode/launch.json."
                : "No debug configuration is called “\(name ?? "")”.")
            completion?(false)
            return
        }
        guard var config = substitute(chosen) as? [String: Any], let type = config["type"] as? String else {
            completion?(false)
            return
        }
        if config["request"] == nil { config["request"] = "launch" }
        if config["name"] == nil { config["name"] = type }
        lastConfiguration = chosen
        state = .starting
        configuration = config
        sessionID = UUID().uuidString
        workspace.intelligence.output.clear(Debugger.console)
        workspace.showTool(.debug, focus: false)
        changed()
        workspace.saveAll()

        // Extensions may complete the configuration, or refuse it.
        let host = workspace.extensionHost
        host.resolveDebug(type: type, configuration: config) { [weak self] resolved in
            guard let self, self.state == .starting else { return }
            guard let resolved else {
                self.print("The debugger's extension declined to start this configuration.\n")
                self.finish()
                completion?(false)
                return
            }
            self.configuration = resolved
            self.findAdapter(type: type) { [weak self] result in
                guard let self, self.state == .starting else { return }
                switch result {
                case .failure(let failure):
                    self.print(failure.message + "\n")
                    self.workspace.intelligence.note(failure.message)
                    self.finish()
                    completion?(false)
                case .success(let transport):
                    self.attach(transport)
                    self.initialize(type: type)
                    completion?(true)
                }
            }
        }
    }

    private var sessionInfo: [String: Any] {
        ["id": sessionID, "type": configuration["type"] as? String ?? "", "name": name, "configuration": configuration]
    }

    /// Works out how the debug adapter for a type is started, and starts it.
    private func findAdapter(type: String, completion: @escaping (Result<Transport, RPCFailure>) -> Void) {
        var executable: [String: Any]?
        var owner: InstalledCode?
        if let declared = ExtensionCatalog.debuggers().first(where: { $0.type == type }) {
            owner = declared.ext
            var info = declared.info
            if let mac = info["osx"] as? [String: Any] { for (key, value) in mac { info[key] = value } }
            if let program = info["program"] as? String {
                let full = program.hasPrefix("/") ? program : declared.ext.path.appendingPath(program)
                let args = info["args"] as? [String] ?? []
                if let runtime = info["runtime"] as? String {
                    let runner = runtime == "node" ? (ExtensionCatalog.node ?? "node") : runtime
                    executable = ["command": runner, "args": (info["runtimeArgs"] as? [String] ?? []) + [full] + args]
                } else if full.hasSuffix(".js") {
                    executable = ["command": ExtensionCatalog.node ?? "node", "args": [full] + args]
                } else {
                    executable = ["command": full, "args": args]
                }
            }
        }
        let launch: ([String: Any]) -> Void = { [weak self] descriptor in
            guard let self else { return }
            do {
                if descriptor["kind"] as? String == "server" {
                    completion(.success(try Transport.connect(host: descriptor["host"] as? String ?? "127.0.0.1", port: descriptor["port"] as? Int ?? 0)))
                    return
                }
                guard let command = descriptor["command"] as? String else {
                    completion(.failure(RPCFailure(code: 0, message: "The debugger for “\(type)” did not say how to start it.")))
                    return
                }
                let options = descriptor["options"] as? [String: Any] ?? [:]
                let program = Shell.which(command) ?? command
                self.print("Starting \(program.lastPathComponent)\n")
                completion(.success(try Transport.start(command: program, args: descriptor["args"] as? [String] ?? [],
                                                        cwd: options["cwd"] as? String ?? self.workspace.path,
                                                        environment: options["env"] as? [String: String] ?? [:])))
            } catch {
                completion(.failure(RPCFailure(code: 0, message: "The debugger could not be started: \(error.localizedDescription)")))
            }
        }
        let builtIn: () -> Void = { [weak self] in
            guard let self else { return }
            // lldb-dap takes the same launch fields as the debuggers it stands in for.
            let nativeTypes: Set<String> = ["lldb-dap", "lldb", "cppdbg", "swift", "swift-lldb", "codelldb"]
            if owner == nil, nativeTypes.contains(type), let lldb = Shell.which("lldb-dap") {
                launch(["kind": "executable", "command": lldb, "args": [String]()])
            } else if owner == nil, type == "python" || type == "debugpy",
                      let python = (self.configuration["python"] as? String).flatMap(Shell.which) ?? Shell.which("python3") {
                // debugpy's adapter runs under the interpreter the configuration names.
                launch(["kind": "executable", "command": python, "args": ["-m", "debugpy.adapter"]])
            } else if let executable {
                launch(executable)
            } else {
                completion(.failure(RPCFailure(code: 0, message: nativeTypes.contains(type)
                    ? "lldb-dap was not found. It comes with Xcode and with the Command Line Tools."
                    : "No debugger for “\(type)” is installed. Install an extension that provides one.")))
            }
        }
        guard owner != nil else {
            builtIn()
            return
        }
        // The extension may start the adapter its own way (a socket, a different program).
        workspace.extensionHost.debugAdapter(session: sessionInfo, executable: executable) { result in
            switch result {
            case .success(.some(let descriptor)): launch(descriptor)
            case .success(.none): builtIn()
            case .failure(let failure): completion(.failure(failure))
            }
        }
    }

    private func attach(_ transport: Transport) {
        self.transport = transport
        transport.onMessage = { [weak self] message in self?.received(message) }
        transport.onStderr = { [weak self] text in self?.print(text) }
        transport.onExit = { [weak self] _ in
            guard let self, self.transport === transport else { return }
            self.print("The debugger has ended.\n")
            self.finish()
        }
    }

    private func initialize(type: String) {
        let arguments: [String: Any] = [
            "clientID": "utopia", "clientName": "Utopia", "adapterID": type, "pathFormat": "path", "locale": "en",
            "linesStartAt1": true, "columnsStartAt1": true, "supportsVariableType": true, "supportsRunInTerminalRequest": true,
        ]
        request("initialize", arguments) { [weak self] ok, body, message in
            guard let self else { return }
            guard ok else {
                self.print("The debugger refused to start: \(message)\n")
                self.stop()
                return
            }
            self.capabilities = body
            var config = self.configuration
            // lldb-dap wants the environment as a list of NAME=value.
            if let env = config["env"] as? [String: Any], Shell.which("lldb-dap") != nil, ["lldb-dap", "lldb", "swift", "cppdbg"].contains(type) {
                config["env"] = env.map { "\($0.key)=\($0.value)" }
            }
            let kind = config["request"] as? String == "attach" ? "attach" : "launch"
            self.request(kind, config) { [weak self] ok, _, message in
                guard let self, !ok else { return }
                self.print("The program could not be started: \(message)\n")
                self.workspace.intelligence.note("Debugging did not start: \(message)")
                self.stop()
            }
        }
    }

    /// Ends the session, and the program with it.
    func stop() {
        guard state != .idle else { return }
        guard let transport else {
            finish()
            return
        }
        request("disconnect", ["terminateDebuggee": true]) { _, _, _ in }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            transport.stop()
            if self?.transport === transport { self?.finish() }
        }
    }

    func restart() {
        let again = lastConfiguration
        stop()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in self?.start(configuration: again) }
    }

    private func finish() {
        guard state != .idle || transport != nil else { return }
        let wasRunning = state != .starting
        transport?.stop()
        transport = nil
        pending = [:]
        state = .idle
        frames = []
        scopes = []
        thread = nil
        stopReason = ""
        markedEditor?.debugLine = nil
        markedEditor = nil
        if wasRunning { workspace.extensionHost.debugEvent("terminated", session: sessionInfo) }
        changed()
    }

    // MARK: The protocol

    private func request(_ command: String, _ arguments: Any? = nil, completion: @escaping (Bool, [String: Any], String) -> Void) {
        guard let transport else {
            completion(false, [:], "No debugger is running")
            return
        }
        let number = sequence
        sequence += 1
        pending[number] = completion
        var message: [String: Any] = ["seq": number, "type": "request", "command": command]
        if let arguments { message["arguments"] = arguments }
        transport.send(message)
    }

    private func received(_ message: [String: Any]) {
        switch message["type"] as? String {
        case "response":
            guard let number = message["request_seq"] as? Int, let handler = pending.removeValue(forKey: number) else { return }
            let body = message["body"] as? [String: Any] ?? [:]
            let text = (message["message"] as? String) ?? ((body["error"] as? [String: Any])?["format"] as? String) ?? ""
            handler(message["success"] as? Bool ?? false, body, text)
        case "event":
            event(message["event"] as? String ?? "", message["body"] as? [String: Any] ?? [:])
        case "request":
            reverse(message)
        default:
            break
        }
    }

    private func event(_ name: String, _ body: [String: Any]) {
        switch name {
        case "initialized":
            // The adapter is ready for breakpoints; then it may run the program.
            for file in workspace.breakpoints.keys { sendBreakpoints(for: file) }
            request("setExceptionBreakpoints", ["filters": [String]()]) { _, _, _ in }
            if capabilities["supportsConfigurationDoneRequest"] as? Bool ?? false {
                request("configurationDone") { _, _, _ in }
            }
            if state == .starting {
                state = .running
                workspace.extensionHost.debugEvent("started", session: sessionInfo)
                changed()
            }
        case "stopped":
            state = .paused
            thread = body["threadId"] as? Int
            stopReason = (body["description"] as? String) ?? (body["reason"] as? String) ?? "paused"
            if let text = body["text"] as? String, !text.isEmpty { stopReason += ": \(text)" }
            loadStack()
        case "continued":
            resumed()
        case "output":
            let category = body["category"] as? String ?? "console"
            if category != "telemetry", let text = body["output"] as? String { print(text) }
        case "exited":
            if let code = body["exitCode"] as? Int { print("The program exited with code \(code).\n") }
        case "terminated":
            stop()
        case "capabilities":
            for (key, value) in body["capabilities"] as? [String: Any] ?? [:] { capabilities[key] = value }
        default:
            if !["thread", "breakpoint", "module", "process", "loadedSource", "progressStart", "progressUpdate", "progressEnd", "memory", "invalidated"].contains(name) {
                workspace.extensionHost.debugEvent("custom", session: sessionInfo, body: ["event": name, "body": body])
            }
        }
    }

    /// Requests the adapter makes of the editor.
    private func reverse(_ message: [String: Any]) {
        let command = message["command"] as? String ?? ""
        let arguments = message["arguments"] as? [String: Any] ?? [:]
        var response: [String: Any] = ["seq": sequence, "type": "response", "request_seq": message["seq"] ?? 0, "command": command]
        sequence += 1
        if command == "runInTerminal" {
            // The program is to run in a terminal the user can type into.
            let args = arguments["args"] as? [String] ?? []
            let line = args.map { $0.contains(where: { " \"'$&|;<>()".contains($0) }) ? "'\($0.replacingOccurrences(of: "'", with: "'\\''"))'" : $0 }
                .joined(separator: " ")
            let ref = workspace.newExtensionTerminal(name: arguments["title"] as? String ?? name, directory: arguments["cwd"] as? String,
                                                     shell: nil, arguments: [], environment: [:])
            (workspace.pane(for: ref) as? TerminalPane)?.typeWhenReady("exec " + line + "\n")
            response["success"] = true
            response["body"] = [String: Any]()
        } else {
            response["success"] = false
            response["message"] = "\(command) is not supported"
        }
        transport?.send(response)
    }

    private func sendBreakpoints(for file: String) {
        let lines = workspace.breakpoints[file] ?? []
        request("setBreakpoints", [
            "source": ["path": file, "name": file.lastPathComponent],
            "breakpoints": lines.map { ["line": $0] }, "lines": lines, "sourceModified": false,
        ]) { _, _, _ in }
    }

    private func loadStack() {
        guard let thread else {
            // Adapters that stop without naming a thread: ask which there are.
            request("threads") { [weak self] _, body, _ in
                guard let self else { return }
                self.thread = (body["threads"] as? [[String: Any]])?.first?["id"] as? Int
                if self.thread != nil { self.loadStack() } else { self.changed() }
            }
            return
        }
        request("stackTrace", ["threadId": thread, "startFrame": 0, "levels": 60]) { [weak self] ok, body, _ in
            guard let self, self.state == .paused else { return }
            self.frames = (body["stackFrames"] as? [[String: Any]] ?? []).compactMap { frame in
                guard let id = frame["id"] as? Int else { return nil }
                return Frame(id: id, name: frame["name"] as? String ?? "?",
                             path: (frame["source"] as? [String: Any])?["path"] as? String, line: frame["line"] as? Int ?? 0)
            }
            // Show the first frame that has source, which is where the user's code is.
            let first = self.frames.firstIndex { $0.path.map { FileManager.default.fileExists(atPath: $0) } ?? false } ?? 0
            self.select(frame: first)
        }
    }

    /// Shows a frame of the stopped thread: its line in the editor, and its variables.
    func select(frame index: Int) {
        guard frames.indices.contains(index) else {
            changed()
            return
        }
        selectedFrame = index
        let frame = frames[index]
        markedEditor?.debugLine = nil
        markedEditor = nil
        if let path = frame.path, FileManager.default.fileExists(atPath: path), frame.line > 0 {
            if let editor = workspace.openFile(path, line: frame.line, focus: false) {
                editor.debugLine = frame.line
                markedEditor = editor
            }
        }
        scopes = []
        changed()
        request("scopes", ["frameId": frame.id]) { [weak self] _, body, _ in
            guard let self, self.state == .paused, self.selectedFrame == index else { return }
            self.scopes = (body["scopes"] as? [[String: Any]] ?? []).map { scope in
                Variable(name: scope["name"] as? String ?? "Scope", value: "", type: "", reference: scope["variablesReference"] as? Int ?? 0)
            }
            self.changed()
        }
    }

    /// The members of a scope or of a structured value.
    func children(of variable: Variable, completion: @escaping () -> Void) {
        guard variable.reference > 0, variable.children == nil else {
            completion()
            return
        }
        request("variables", ["variablesReference": variable.reference]) { _, body, _ in
            variable.children = (body["variables"] as? [[String: Any]] ?? []).prefix(500).map { v in
                Variable(name: v["name"] as? String ?? "", value: v["value"] as? String ?? "", type: v["type"] as? String ?? "",
                         reference: v["variablesReference"] as? Int ?? 0)
            }
            completion()
        }
    }

    private func resumed() {
        guard state == .paused else { return }
        state = .running
        frames = []
        scopes = []
        stopReason = ""
        markedEditor?.debugLine = nil
        markedEditor = nil
        changed()
    }

    private func step(_ command: String) {
        guard state == .paused, let thread else {
            NSSound.beep()
            return
        }
        request(command, ["threadId": thread]) { [weak self] ok, _, _ in
            if ok { self?.resumed() }
        }
    }

    func resume() { step("continue") }
    func stepOver() { step("next") }
    func stepIn() { step("stepIn") }
    func stepOut() { step("stepOut") }

    func pause() {
        guard state == .running else { return }
        request("threads") { [weak self] _, body, _ in
            guard let self, let id = (body["threads"] as? [[String: Any]])?.first?["id"] as? Int else { return }
            self.request("pause", ["threadId": id]) { _, _, _ in }
        }
    }

    /// Evaluates an expression in the selected frame and prints the result.
    func evaluate(_ expression: String) {
        print("> \(expression)\n")
        guard state == .paused || state == .running else {
            print("Nothing is being debugged.\n")
            return
        }
        var arguments: [String: Any] = ["expression": expression, "context": "repl"]
        if frames.indices.contains(selectedFrame) { arguments["frameId"] = frames[selectedFrame].id }
        request("evaluate", arguments) { [weak self] ok, body, message in
            self?.print((ok ? (body["result"] as? String ?? "") : message) + "\n")
        }
    }

    func customRequest(_ command: String, _ arguments: Any?, completion: @escaping (Any?) -> Void) {
        request(command, arguments) { ok, body, _ in completion(ok ? body : nil) }
    }

    /// Start, or carry on if stopped at a breakpoint: what F5 does.
    func startOrContinue() {
        switch state {
        case .idle: start()
        case .paused: resume()
        default: break
        }
    }
}

// MARK: - Pane

/// The Debug pane: what to run, the controls, the call stack, the variables
/// and a console.
final class DebugPane: Pane, NSTableViewDataSource, NSTableViewDelegate, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate {
    private let container = FlippedView()
    private let toolbar = FlippedView()
    private let picker = NSPopUpButton(frame: .zero, pullsDown: false)
    private var buttons: [IconButton] = []
    private let status = makeLabel("", size: 11.5)
    private let stack = KeyTableView()
    private let stackScroll: NSScrollView
    private let variables = KeyOutlineView()
    private let variablesScroll: NSScrollView
    private let consoleScroll: NSScrollView
    private let consoleText: NSTextView
    private let input = NSTextField()
    private let consoleHolder = FlippedView()
    private var split: SplitView?
    private var shownLength = 0
    private var debugger: Debugger { workspace.debugger }

    override init(workspace: WorkspaceController, ref: PaneRef) {
        stackScroll = ListStyle.scroll(stack)
        variablesScroll = ListStyle.scroll(variables)
        (consoleScroll, consoleText) = DiffRenderer.makeView()
        super.init(workspace: workspace, ref: ref)

        picker.controlSize = .small
        picker.font = .systemFont(ofSize: 11.5)
        let d = workspace.debugger
        buttons = [
            IconButton(symbol: "play.fill", size: 12, tooltip: "Start, or continue (F5)") { [weak self] in self?.startOrContinue() },
            IconButton(symbol: "pause.fill", size: 12, tooltip: "Pause") { d.pause() },
            IconButton(symbol: "arrow.turn.up.right", size: 12, tooltip: "Step over (F10)") { d.stepOver() },
            IconButton(symbol: "arrow.down.to.line", size: 12, tooltip: "Step into (F11)") { d.stepIn() },
            IconButton(symbol: "arrow.up.to.line", size: 12, tooltip: "Step out (⇧F11)") { d.stepOut() },
            IconButton(symbol: "arrow.clockwise", size: 12, tooltip: "Restart") { d.restart() },
            IconButton(symbol: "stop.fill", size: 12, tooltip: "Stop (⇧F5)") { d.stop() },
        ]
        toolbar.addSubview(picker)
        buttons.forEach(toolbar.addSubview)
        toolbar.addSubview(status)

        ListStyle.configure(stack, rowHeight: 21)
        stack.dataSource = self
        stack.delegate = self
        stack.target = self
        stack.action = #selector(frameClicked)
        ListStyle.configure(variables, rowHeight: 21)
        variables.indentationPerLevel = 12
        variables.dataSource = self
        variables.delegate = self

        input.placeholderString = "Evaluate an expression in the selected frame"
        input.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
        input.isBordered = false
        input.focusRingType = .none
        input.delegate = self
        input.target = self
        input.action = #selector(evaluate)
        consoleHolder.addSubview(consoleScroll)
        consoleHolder.addSubview(input)
        consoleHolder.postsFrameChangedNotifications = true

        let left = SplitView(vertical: true, views: [stackScroll, variablesScroll], fractions: [0.4, 0.6])
        let whole = SplitView(vertical: false, views: [left, consoleHolder], fractions: [0.42, 0.58])
        split = whole
        container.addSubview(toolbar)
        container.addSubview(whole)
        container.postsFrameChangedNotifications = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(layoutViews), name: NSView.frameDidChangeNotification, object: container)
        center.addObserver(self, selector: #selector(layoutViews), name: NSView.frameDidChangeNotification, object: consoleHolder)
        center.addObserver(self, selector: #selector(debugChanged(_:)), name: .debugChanged, object: nil)
        center.addObserver(self, selector: #selector(outputChanged(_:)), name: .outputChanged, object: workspace.intelligence.output)
        reload()
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    override var view: NSView { container }
    override func focus() { view.window?.makeFirstResponder(input) }

    override func didShow() {
        layoutViews()
        reloadConfigurations()
    }

    @objc private func layoutViews() {
        let b = container.bounds
        toolbar.frame = NSRect(x: 0, y: 0, width: b.width, height: 32)
        picker.frame = NSRect(x: 8, y: 5, width: min(230, max(90, b.width * 0.3)), height: 22)
        var x = picker.frame.maxX + 8
        for button in buttons {
            button.frame = NSRect(x: x, y: 5, width: 26, height: 22)
            x += 27
        }
        status.frame = NSRect(x: x + 8, y: 9, width: max(0, b.width - x - 16), height: 15)
        split?.frame = NSRect(x: 0, y: 32, width: b.width, height: max(0, b.height - 32))
        let c = consoleHolder.bounds
        consoleScroll.frame = NSRect(x: 0, y: 0, width: c.width, height: max(0, c.height - 26))
        input.frame = NSRect(x: 8, y: max(0, c.height - 22), width: max(0, c.width - 16), height: 18)
    }

    override func applyTheme() {
        let theme = T
        container.fill = theme[.panelBg]
        toolbar.fill = theme[.tabBarBg]
        consoleHolder.fill = theme[.inputBg]
        status.textColor = theme[.muted]
        input.textColor = theme[.fg]
        input.backgroundColor = theme[.inputBg]
        DiffRenderer.style(consoleScroll, consoleText)
        consoleText.backgroundColor = theme[.panelBg]
        consoleScroll.backgroundColor = theme[.panelBg]
        for s in [stackScroll, variablesScroll] { s.scrollerKnobStyle = theme.isDark ? .light : .dark }
        reload()
        showConsole(full: true)
    }

    // MARK: State

    private func reloadConfigurations() {
        let names = debugger.configurations().compactMap { $0["name"] as? String }
        let selected = picker.titleOfSelectedItem
        picker.removeAllItems()
        picker.addItems(withTitles: names.isEmpty ? ["Nothing to debug yet"] : names)
        picker.menu?.addItem(.separator())
        picker.menu?.addItem(BlockMenuItem("Choose a Program…") { [weak self] in self?.chooseProgram() })
        if let selected, names.contains(selected) { picker.selectItem(withTitle: selected) }
    }

    private func chooseProgram() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: workspace.path)
        panel.message = "Choose the program to debug"
        panel.prompt = "Debug"
        guard panel.runModal() == .OK, let url = panel.url else {
            reloadConfigurations()
            return
        }
        debugger.start(configuration: ["type": "lldb-dap", "request": "launch", "name": url.lastPathComponent, "program": url.path, "cwd": workspace.path])
    }

    private func startOrContinue() {
        if debugger.state == .idle {
            let title = picker.titleOfSelectedItem
            let known = debugger.configurations().contains { $0["name"] as? String == title }
            if known { debugger.start(named: title) } else { chooseProgram() }
        } else {
            debugger.resume()
        }
    }

    @objc private func debugChanged(_ note: Notification) {
        guard let source = note.object as? WorkspaceController, source === workspace else { return }
        reload()
    }

    private func reload() {
        let d = debugger
        let theme = T
        let enabled: [Bool] = [d.state == .idle || d.state == .paused, d.state == .running, d.state == .paused, d.state == .paused,
                               d.state == .paused, d.state != .idle, d.state != .idle]
        for (button, on) in zip(buttons, enabled) {
            button.isEnabled = on
            button.contentTintColor = on ? theme[.tabActiveFg] : theme[.muted].withAlphaComponent(0.4)
        }
        switch d.state {
        case .idle: status.stringValue = "Not debugging. Click in an editor's margin to set a breakpoint."
        case .starting: status.stringValue = "Starting \(d.name)…"
        case .running: status.stringValue = "Running \(d.name)"
        case .paused: status.stringValue = "Paused: \(d.stopReason)"
        }
        stack.reloadData()
        if d.frames.indices.contains(d.selectedFrame) { stack.selectRowIndexes([d.selectedFrame], byExtendingSelection: false) }
        variables.reloadData()
        // Local variables are what one usually wants to see first.
        if let first = d.scopes.first {
            d.children(of: first) { [weak self] in
                self?.variables.reloadItem(first, reloadChildren: true)
                self?.variables.expandItem(first)
            }
        }
        workspace.paneChanged(self)
    }

    // MARK: Console

    @objc private func outputChanged(_ note: Notification) {
        if note.userInfo?["channel"] as? String == Debugger.console { showConsole(full: false) }
    }

    private func showConsole(full: Bool) {
        let contents = workspace.intelligence.output.contents(Debugger.console)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular), .foregroundColor: T[.fg],
        ]
        guard let storage = consoleText.textStorage else { return }
        let length = (contents as NSString).length
        if !full, length >= shownLength, storage.length == shownLength {
            storage.append(NSAttributedString(string: (contents as NSString).substring(from: shownLength), attributes: attributes))
        } else {
            storage.setAttributedString(NSAttributedString(string: contents, attributes: attributes))
        }
        shownLength = length
        consoleText.scrollToEndOfDocument(nil)
    }

    @objc private func evaluate() {
        let expression = input.stringValue.trimmingCharacters(in: .whitespaces)
        guard !expression.isEmpty else { return }
        input.stringValue = ""
        debugger.evaluate(expression)
    }

    // MARK: Call stack

    func numberOfRows(in tableView: NSTableView) -> Int { debugger.frames.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { ThemedRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let frame = debugger.frames[row]
        let cell = ListStyle.cell(in: tableView)
        cell.leftPadding = 10
        let hasSource = frame.path != nil
        let text = NSAttributedString(string: frame.name, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular),
            .foregroundColor: hasSource ? T[.fg] : T[.muted], .paragraphStyle: ListStyle.truncating,
        ])
        let place = frame.path.map { "\($0.lastPathComponent):\(frame.line)" } ?? ""
        cell.set(icon: nil, text: text, trailing: ListStyle.text(place, color: T[.muted], size: 11))
        return cell
    }

    @objc private func frameClicked() {
        if stack.clickedRow >= 0 { debugger.select(frame: stack.clickedRow) }
    }

    // MARK: Variables

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if item == nil { return debugger.scopes.count }
        return (item as? Debugger.Variable)?.children?.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let variable = item as? Debugger.Variable { return variable.children?[index] as Any }
        return debugger.scopes[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        ((item as? Debugger.Variable)?.reference ?? 0) > 0
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { ThemedRowView() }

    func outlineViewItemWillExpand(_ notification: Notification) {
        guard let variable = notification.userInfo?["NSObject"] as? Debugger.Variable, variable.children == nil else { return }
        debugger.children(of: variable) { [weak self] in
            self?.variables.reloadItem(variable, reloadChildren: true)
        }
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let variable = item as? Debugger.Variable else { return nil }
        let cell = ListStyle.cell(in: outlineView)
        let mono = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        let text = NSMutableAttributedString(string: variable.name, attributes: [
            .font: mono, .foregroundColor: variable.value.isEmpty && variable.type.isEmpty ? T[.muted] : T[.accent],
        ])
        if !variable.value.isEmpty {
            text.append(NSAttributedString(string: " = " + variable.value.replacingOccurrences(of: "\n", with: " "), attributes: [
                .font: mono, .foregroundColor: T[.fg],
            ]))
        }
        text.addAttribute(.paragraphStyle, value: ListStyle.truncating, range: NSRange(location: 0, length: text.length))
        cell.set(icon: nil, text: text, trailing: ListStyle.text(String(variable.type.prefix(28)), color: T[.muted], size: 10.5))
        return cell
    }
}
