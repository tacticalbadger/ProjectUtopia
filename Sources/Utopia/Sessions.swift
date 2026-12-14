import CUtopiaCore
import Foundation

/// One helper program (or socket) run by the Rust core: a language server,
/// a debug adapter or the extension host. Messages are JSON objects.
final class Transport {
    let id: Int
    var onMessage: (([String: Any]) -> Void)?
    var onStderr: ((String) -> Void)?
    var onExit: ((Int?) -> Void)?
    private(set) var isOpen = true

    private static var live: [Int: Transport] = [:]
    private static var installed = false
    private static let parseQueue = DispatchQueue(label: "utopia.session-events")

    private struct Started: Decodable {
        let session: Int
    }

    private init(id: Int) {
        self.id = id
        Transport.live[id] = self
    }

    /// What the core reports about alliance links that are not yet sessions.
    static var onAllianceEvent: (([String: Any]) -> Void)?

    /// A session the core opened itself: an alliance link, once it is allied.
    static func adopt(session: Int) -> Transport {
        install()
        return Transport(id: session)
    }

    /// Events come from the core's reader threads; they are parsed off the
    /// main thread and delivered on it, in order.
    static func install() {
        guard !installed else { return }
        installed = true
        utopia_set_event_handler { pointer in
            guard let pointer else { return }
            let data = Data(bytes: pointer, count: strlen(pointer))
            Transport.parseQueue.async {
                guard let event = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
                DispatchQueue.main.async { Transport.route(event) }
            }
        }
    }

    private static func route(_ event: [String: Any]) {
        if event["kind"] as? String == "alliance" {
            onAllianceEvent?(event)
            return
        }
        guard let id = event["session"] as? Int, let transport = live[id] else { return }
        switch event["kind"] as? String {
        case "message":
            if let message = event["message"] as? [String: Any] { transport.onMessage?(message) }
        case "stderr":
            if let text = event["text"] as? String { transport.onStderr?(text) }
        case "exit":
            transport.isOpen = false
            live[id] = nil
            transport.onExit?(event["code"] as? Int)
        default:
            break
        }
    }

    /// Starts a program. `environment` entries are laid over the login shell's.
    static func start(command: String, args: [String] = [], cwd: String? = nil, environment: [String: String] = [:],
                      lines: Bool = false) throws -> Transport {
        install()
        var env = Shell.environment
        for (key, value) in environment { env[key] = value }
        var call: [String: Any] = ["command": command, "args": args, "env": env]
        if let cwd { call["cwd"] = cwd }
        if lines { call["framing"] = "lines" }
        return Transport(id: try Core.call(Started.self, "rpc.start", call).session)
    }

    /// Connects to a program that is listening on a socket.
    static func connect(host: String, port: Int) throws -> Transport {
        install()
        return Transport(id: try Core.call(Started.self, "rpc.connect", ["host": host, "port": port]).session)
    }

    func send(_ message: [String: Any]) {
        guard isOpen else { return }
        _ = try? Core.call(Bool.self, "rpc.send", ["session": id, "message": message])
    }

    func stop() {
        guard isOpen else { return }
        isOpen = false
        Transport.live[id] = nil
        _ = try? Core.call(Bool.self, "rpc.stop", ["session": id])
    }
}

struct RPCFailure: LocalizedError {
    let code: Int
    let message: String
    var errorDescription: String? { message }
}

/// JSON-RPC 2.0 on a transport: requests with replies, and notifications,
/// in both directions.
final class RPCPeer {
    let transport: Transport
    private var nextID = 1
    private var pending: [Int: (Result<Any?, RPCFailure>) -> Void] = [:]
    /// A notification from the other side: method and parameters.
    var onNotification: ((String, Any?) -> Void)?
    /// A request from the other side; call the reply exactly once.
    var onRequest: ((String, Any?, @escaping (Result<Any?, RPCFailure>) -> Void) -> Void)?

    init(transport: Transport) {
        self.transport = transport
        transport.onMessage = { [weak self] message in self?.received(message) }
    }

    private func received(_ message: [String: Any]) {
        let id = message["id"]
        if let method = message["method"] as? String {
            let params = message["params"].flatMap { $0 is NSNull ? nil : $0 }
            guard let id, !(id is NSNull) else {
                onNotification?(method, params)
                return
            }
            let reply: (Result<Any?, RPCFailure>) -> Void = { [weak self] result in
                switch result {
                case .success(let value):
                    self?.transport.send(["jsonrpc": "2.0", "id": id, "result": value ?? NSNull()])
                case .failure(let failure):
                    self?.transport.send(["jsonrpc": "2.0", "id": id, "error": ["code": failure.code, "message": failure.message]])
                }
            }
            if let onRequest {
                onRequest(method, params, reply)
            } else {
                reply(.failure(RPCFailure(code: -32601, message: "\(method) is not supported")))
            }
        } else if let number = id as? Int, let handler = pending.removeValue(forKey: number) {
            if let error = message["error"] as? [String: Any] {
                handler(.failure(RPCFailure(code: error["code"] as? Int ?? -1, message: error["message"] as? String ?? "The request failed")))
            } else {
                handler(.success(message["result"].flatMap { $0 is NSNull ? nil : $0 }))
            }
        }
    }

    /// Sends a request. The completion runs on the main thread, once.
    @discardableResult
    func request(_ method: String, _ params: Any? = nil, completion: @escaping (Result<Any?, RPCFailure>) -> Void) -> Int {
        let id = nextID
        nextID += 1
        pending[id] = completion
        var message: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
        if let params { message["params"] = params }
        transport.send(message)
        return id
    }

    func notify(_ method: String, _ params: Any? = nil) {
        var message: [String: Any] = ["jsonrpc": "2.0", "method": method]
        if let params { message["params"] = params }
        transport.send(message)
    }

    /// Gives up on a request: its completion will not run.
    func forget(_ id: Int) {
        pending[id] = nil
    }

    /// Fails everything still waiting, for when the other side has gone.
    func failAll(_ message: String) {
        let waiting = pending
        pending = [:]
        waiting.values.forEach { $0(.failure(RPCFailure(code: -1, message: message))) }
    }
}

/// The environment a terminal would have, and where programs are in it.
enum Shell {
    private(set) static var environment: [String: String] = ProcessInfo.processInfo.environment
    private static var loaded = false
    private static var waiting: [() -> Void] = []

    /// Asks the login shell for its environment, once, in the background.
    static func load() {
        Core.async([String: String].self, "env.login") { result in
            if case .success(let env) = result {
                var merged = environment
                for (key, value) in env where key != "PWD" && key != "SHLVL" && key != "OLDPWD" && key != "_" {
                    merged[key] = value
                }
                environment = merged
            }
            loaded = true
            let work = waiting
            waiting = []
            work.forEach { $0() }
        }
    }

    /// Runs work once the environment is known.
    static func whenReady(_ work: @escaping () -> Void) {
        if loaded { work() } else { waiting.append(work) }
    }

    private static let extraDirectories = [
        "/Library/Developer/CommandLineTools/usr/bin",
        "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin",
        "/Applications/Xcode.app/Contents/Developer/usr/bin",
        "/opt/homebrew/bin", "/usr/local/bin",
    ]

    /// The full path of a program, searching the PATH and the developer tools.
    static func which(_ name: String) -> String? {
        if name.contains("/") {
            let full = name.expandingTilde
            return FileManager.default.isExecutableFile(atPath: full) ? full : nil
        }
        let path = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        for directory in path + extraDirectories {
            let candidate = directory.appendingPath(name)
            if FileManager.default.isExecutableFile(atPath: candidate), !isDirectory(candidate) { return candidate }
        }
        return nil
    }

    /// Splits a command line into words, honouring quotes.
    static func words(_ line: String) -> [String] {
        var out: [String] = []
        var current = ""
        var quote: Character?
        var started = false
        for ch in line {
            if let q = quote {
                if ch == q { quote = nil } else { current.append(ch) }
            } else if ch == "\"" || ch == "'" {
                quote = ch
                started = true
            } else if ch == " " || ch == "\t" {
                if started || !current.isEmpty { out.append(current) }
                current = ""
                started = false
            } else {
                current.append(ch)
            }
        }
        if started || !current.isEmpty { out.append(current) }
        return out
    }
}
