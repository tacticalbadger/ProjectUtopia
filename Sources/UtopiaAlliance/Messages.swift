// What two allied copies say to each other: JSON-RPC requests from the prime
// to the worker, and two notifications the other way. These are all a prime
// may ask; a worker answers anything else with "method not found".
import Foundation

public enum AllianceMethod {
    /// `{}` → `{}`. Each side asks, to learn that the other is still there.
    public static let ping = "ping"
    /// `{}` → `{"workspaces": [RemoteWorkspace]}`: the folders open on the worker.
    public static let workspaces = "workspaces"
    /// `{path}` → `{"repository": "owner/name" | null}`
    public static let repository = "repository"
    /// `{path}` → `{}`: makes one of the worker's workspaces a counterpart.
    public static let counterpartSet = "counterpart/set"
    /// `{path}` → `{}`
    public static let counterpartClear = "counterpart/clear"
    /// `{path, instruction?, cols, rows}` → `{"terminal": id}`: Claude Code in a counterpart.
    public static let terminalStart = "terminal/start"
    /// `{}` → `{"terminals": [RemoteTerminal]}`
    public static let terminalList = "terminal/list"
    /// `{terminal}` → `{}`, then its recent text and what follows, as `terminal/data`.
    public static let terminalAttach = "terminal/attach"
    /// `{terminal, data}`: keys typed on the prime; `data` is base64.
    public static let terminalInput = "terminal/input"
    /// `{terminal, cols, rows}`
    public static let terminalResize = "terminal/resize"
    /// `{terminal}` → `{}`
    public static let terminalEnd = "terminal/end"
    /// Worker to prime: `{terminal, data}`; `data` is base64.
    public static let terminalData = "terminal/data"
    /// Worker to prime: `{terminal, code}`
    public static let terminalEnded = "terminal/ended"
}

/// A value that travels between two copies as a JSON object.
public protocol AllianceMessage: Codable {}

extension AllianceMessage {
    public var json: Any {
        guard let data = try? JSONEncoder().encode(self), let object = try? JSONSerialization.jsonObject(with: data)
        else { return [String: Any]() }
        return object
    }

    public init(json: Any) throws {
        guard JSONSerialization.isValidJSONObject(json) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "not a JSON object"))
        }
        self = try JSONDecoder().decode(Self.self, from: JSONSerialization.data(withJSONObject: json))
    }
}

/// A folder open on the worker.
public struct RemoteWorkspace: AllianceMessage, Equatable {
    public var name: String
    public var path: String

    public init(name: String, path: String) {
        self.name = name
        self.path = path
    }
}

/// A terminal the worker runs for its prime.
public struct RemoteTerminal: AllianceMessage, Equatable {
    public var terminal: String
    /// The counterpart it runs in.
    public var path: String
    public var running: Bool
    /// Whether it was started with an instruction, which makes it a run.
    public var isRun: Bool
    /// How long it has printed nothing.
    public var quietSeconds: Double

    public init(terminal: String, path: String, running: Bool, isRun: Bool, quietSeconds: Double) {
        self.terminal = terminal
        self.path = path
        self.running = running
        self.isRun = isRun
        self.quietSeconds = quietSeconds
    }
}

public enum WorkerRules {
    /// Why Claude Code may not be started in `path` for the prime, in words;
    /// nil when it may. `hosted` are the worker's counterparts, `open` its
    /// terminals.
    public static func refusal(toStartIn path: String, hosted: [String], open: [RemoteTerminal]) -> String? {
        guard hosted.contains(path) else {
            return "That folder is not a counterpart on this worker."
        }
        if open.contains(where: { $0.path == path && $0.running }) {
            return "Claude Code is already running in that counterpart."
        }
        return nil
    }

    /// Whether a link that has just become allied is this worker's prime.
    /// It is, if its key is the prime this worker knows; and a worker that
    /// knows none takes only the one whose request its owner has just
    /// allowed. So a worker that has left does not get its old prime back
    /// from a link that was already on its way.
    public static func takesPrime(key: String, known: String?, allowedByOwner: Bool) -> Bool {
        if let known { return known == key }
        return allowedByOwner
    }
}

/// How many bytes of terminal text one message carries, before base64.
public let terminalChunk = 16384
