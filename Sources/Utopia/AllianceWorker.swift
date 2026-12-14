import AppKit
import SwiftTerm
import UtopiaAlliance

/// A program a worker runs for its prime: Claude Code, in a counterpart. It
/// has a pseudo-terminal of its own and no window; what it prints is kept
/// here and passed to the prime while the prime is attached.
final class HostedTerminal: LocalProcessDelegate {
    let id: String
    /// The counterpart it runs in.
    let path: String
    /// Whether it was started with an instruction, which makes it a run.
    let isRun: Bool
    private(set) var running = true
    var recent = RecentBytes()
    var onData: ((ArraySlice<UInt8>) -> Void)?
    var onEnd: ((Int32?) -> Void)?

    private var size: winsize
    private var lastOutput = ProcessInfo.processInfo.systemUptime
    private var process: LocalProcess?

    init(id: String, path: String, isRun: Bool, cols: Int, rows: Int) {
        self.id = id
        self.path = path
        self.isRun = isRun
        size = winsize(ws_row: UInt16(rows), ws_col: UInt16(cols), ws_xpixel: 0, ws_ypixel: 0)
    }

    func start(executable: String, args: [String], environment: [String]) {
        // What it prints and its end arrive on the main thread, in order.
        let process = LocalProcess(delegate: self, dispatchQueue: .main)
        self.process = process
        process.startProcess(executable: executable, args: args, environment: environment, execName: nil, currentDirectory: path)
    }

    /// How long it has printed nothing, by the clock that does not jump when
    /// the time is set.
    var quietSeconds: Double {
        running ? max(0, ProcessInfo.processInfo.systemUptime - lastOutput) + HostedTerminal.addedQuiet : 0
    }

    /// UTOPIA_ALLIANCE_QUIET adds seconds, so a check need not wait half an hour.
    private static let addedQuiet = ProcessInfo.processInfo.environment["UTOPIA_ALLIANCE_QUIET"].flatMap { Double($0) } ?? 0

    var described: RemoteTerminal {
        RemoteTerminal(terminal: id, path: path, running: running, isRun: isRun, quietSeconds: quietSeconds)
    }

    func write(_ bytes: [UInt8]) {
        guard running, !bytes.isEmpty else { return }
        process?.send(data: bytes[...])
    }

    func resize(cols: Int, rows: Int) {
        size.ws_col = UInt16(cols)
        size.ws_row = UInt16(rows)
        _ = process?.updateWindowSize(&size)
    }

    /// Ends the program as closing its window would: it is hung up on, and
    /// killed if it has not gone a few seconds later.
    func end() {
        guard running, let process else { return }
        let pid = process.shellPid
        guard pid > 0 else {
            process.terminate()
            return
        }
        kill(pid, SIGHUP)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.running, self.process?.shellPid == pid else { return }
            kill(pid, SIGKILL)
        }
    }

    // MARK: LocalProcessDelegate

    func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        guard running else { return }
        running = false
        onEnd?(exitCode)
    }

    func processFailedToStart(_ source: LocalProcess, error: LocalProcessError) {
        dataReceived(slice: Array("The program could not be started: \(error)\r\n".utf8)[...])
        processTerminated(source, exitCode: nil)
    }

    func dataReceived(slice: ArraySlice<UInt8>) {
        recent.append(slice)
        lastOutput = ProcessInfo.processInfo.systemUptime
        onData?(slice)
    }

    func getWindowSize() -> winsize {
        size
    }
}

/// The worker's role: it answers its prime, and nobody else, and only what
/// the list in `AllianceMethod` names. It starts Claude Code for the prime
/// only in a folder the prime has made a counterpart, and a counterpart can
/// only be one of this copy's own workspaces.
final class AllianceWorker: ObservableObject {
    static let shared = AllianceWorker()

    @Published private(set) var terminals: [HostedTerminal] = []
    /// The terminals whose text is passed to the prime as it arrives.
    private var attached: Set<String> = []

    private init() {}

    /// A terminal is running for the prime.
    var isBusy: Bool {
        terminals.contains(where: \.running)
    }

    func start() {
        let alliance = Alliance.shared
        alliance.requests = { [weak self] link, method, params, reply in
            guard let self, link == Alliance.primeID else {
                reply(.failure(AllianceWorker.unknown(method)))
                return
            }
            self.answer(method, params as? [String: Any] ?? [:], reply)
        }
        alliance.whenNotified { [weak self] link, method, params in
            guard link == Alliance.primeID else { return }
            self?.answer(method, params as? [String: Any] ?? [:]) { _ in }
        }
        // A prime that has just connected is attached to nothing yet.
        alliance.whenAllied { [weak self] link, _ in
            if link == Alliance.primeID { self?.attached = [] }
        }
        alliance.whenLost { [weak self] link in
            if link == Alliance.primeID { self?.attached = [] }
        }
        alliance.addToDump { [weak self] in
            guard let self else { return [:] }
            return [
                "hosted": Alliance.shared.state.hosted,
                "terminals": self.terminals.map { terminal -> [String: Any] in
                    ["path": terminal.path, "running": terminal.running, "isRun": terminal.isRun,
                     "text": String(decoding: terminal.recent.bytes, as: UTF8.self)]
                },
            ]
        }
    }

    /// The pane's Stop.
    func stop(_ terminal: String) {
        terminals.first { $0.id == terminal }?.end()
    }

    /// Utopia is quitting, and what it ran for the prime ends with it.
    func endAll() {
        terminals.forEach { $0.end() }
    }

    /// The name this worker has for one of its folders.
    func name(of path: String) -> String {
        AppState.shared.file.workspaces.first { $0.path == path }?.name ?? path.lastPathComponent
    }

    // MARK: Answering the prime

    private static func unknown(_ method: String) -> RPCFailure {
        RPCFailure(code: -32601, message: "\(method) is not something a worker does for its prime")
    }

    private static func refusal(_ message: String) -> RPCFailure {
        RPCFailure(code: -32000, message: message)
    }

    /// The folders this worker would let its prime make counterparts.
    private var listed: [RemoteWorkspace] {
        AppState.shared.file.workspaces
            .filter { isDirectory($0.path) }
            .map { RemoteWorkspace(name: $0.name, path: $0.path) }
    }

    private func answer(_ method: String, _ params: [String: Any], _ reply: @escaping (Result<Any?, RPCFailure>) -> Void) {
        func done(_ value: [String: Any] = [:]) {
            reply(.success(value))
        }
        func refuse(_ message: String) {
            reply(.failure(AllianceWorker.refusal(message)))
        }
        /// The folder the request names, if it is one this worker lists.
        var listedPath: String? {
            guard let path = params["path"] as? String, listed.contains(where: { $0.path == path }) else { return nil }
            return path
        }
        var terminal: HostedTerminal? {
            guard let id = params["terminal"] as? String else { return nil }
            return terminals.first { $0.id == id }
        }
        let notListed = "That folder is not one of this worker's workspaces."
        let notKnown = "That terminal is not one this worker is running."

        switch method {
        case AllianceMethod.workspaces:
            done(["workspaces": listed.map(\.json)])

        case AllianceMethod.repository:
            guard let path = listedPath else { return refuse(notListed) }
            Git.run(path, ["remote", "get-url", "origin"]) { run in
                let name = run.ok ? RunRules.repository(fromRemote: run.out) : nil
                done(["repository": name ?? NSNull()])
            }

        case AllianceMethod.counterpartSet:
            guard let path = listedPath else { return refuse(notListed) }
            Alliance.shared.update { state in
                if !state.hosted.contains(path) { state.hosted.append(path) }
            }
            done()

        case AllianceMethod.counterpartClear:
            guard let path = params["path"] as? String else { return refuse(notListed) }
            Alliance.shared.update { $0.hosted.removeAll { $0 == path } }
            done()

        case AllianceMethod.terminalStart:
            startTerminal(params, reply)

        case AllianceMethod.terminalList:
            done(["terminals": terminals.map(\.described.json)])

        case AllianceMethod.terminalAttach:
            guard let terminal else { return refuse(notKnown) }
            done()
            // First what it has printed lately, then whatever follows.
            forward(terminal.id, terminal.recent.bytes[...])
            attached.insert(terminal.id)

        case AllianceMethod.terminalInput:
            guard let terminal else { return refuse(notKnown) }
            if let data = (params["data"] as? String).flatMap({ Data(base64Encoded: $0) }) {
                terminal.write([UInt8](data))
            }
            done()

        case AllianceMethod.terminalResize:
            guard let terminal else { return refuse(notKnown) }
            terminal.resize(cols: AllianceWorker.columns(params["cols"]), rows: AllianceWorker.rows(params["rows"]))
            done()

        case AllianceMethod.terminalEnd:
            guard let terminal else { return refuse(notKnown) }
            terminal.end()
            done()

        default:
            reply(.failure(AllianceWorker.unknown(method)))
        }
    }

    private static func columns(_ value: Any?) -> Int {
        min(max(value as? Int ?? 80, 20), 500)
    }

    private static func rows(_ value: Any?) -> Int {
        min(max(value as? Int ?? 24, 5), 300)
    }

    /// Starts Claude Code in a counterpart, as this worker's own Claude pane
    /// would: the command from this worker's settings, in a login shell. All
    /// that is added is the instruction, when the prime gives one.
    private func startTerminal(_ params: [String: Any], _ reply: @escaping (Result<Any?, RPCFailure>) -> Void) {
        let path = params["path"] as? String ?? ""
        let hosted = Alliance.shared.state.hosted
        if let refusal = WorkerRules.refusal(toStartIn: path, hosted: hosted, open: terminals.map(\.described)) {
            reply(.failure(AllianceWorker.refusal(refusal)))
            return
        }
        guard isDirectory(path) else {
            reply(.failure(AllianceWorker.refusal("That folder is no longer there.")))
            return
        }
        let instruction = params["instruction"] as? String
        var command = AppState.shared.settings.claudeCommand.trimmingCharacters(in: .whitespaces)
        if command.isEmpty { command = "claude" }
        if let instruction { command += " " + RunRules.shellQuoted(instruction) }

        let terminal = HostedTerminal(
            id: UUID().uuidString, path: path, isRun: instruction != nil,
            cols: AllianceWorker.columns(params["cols"]), rows: AllianceWorker.rows(params["rows"]))
        let id = terminal.id
        terminal.onData = { [weak self] slice in
            if self?.attached.contains(id) == true { self?.forward(id, slice) }
        }
        terminal.onEnd = { [weak self] code in self?.ended(id, code) }
        // One that ended earlier in this counterpart gives way to the new one.
        terminals.removeAll { $0.path == path && !$0.running }
        terminals.append(terminal)
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        terminal.start(executable: shell, args: ["-l", "-i", "-c", command], environment: TerminalPane.environment(shell: shell))
        reply(.success(["terminal": id]))
    }

    /// Passes a terminal's text to the prime, a piece at a time.
    private func forward(_ id: String, _ bytes: ArraySlice<UInt8>) {
        guard let prime = Alliance.shared.peer(Alliance.primeID) else { return }
        var rest = bytes
        while !rest.isEmpty {
            let piece = rest.prefix(terminalChunk)
            rest = rest.dropFirst(piece.count)
            prime.notify(AllianceMethod.terminalData, ["terminal": id, "data": Data(piece).base64EncodedString()])
        }
    }

    private func ended(_ id: String, _ code: Int32?) {
        attached.remove(id)
        objectWillChange.send()
        Alliance.shared.peer(Alliance.primeID)?.notify(
            AllianceMethod.terminalEnded, ["terminal": id, "code": code.map { Int($0) as Any } ?? NSNull()])
    }
}
