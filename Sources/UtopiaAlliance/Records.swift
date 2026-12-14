// What a copy of Utopia remembers about its alliance. It is saved with the
// rest of the app's state, and every part may be missing from a file an
// older build wrote.
import Foundation

/// A worker, as its prime knows it.
public struct WorkerRecord: Codable, Equatable {
    /// Made up by the prime when the alliance is formed; counterparts refer to it.
    public var id: String
    public var name: String
    /// The name or address the prime calls.
    public var address: String
    /// The worker's public key, as hex.
    public var key: String
    public var system: String
    public var version: String

    public init(id: String, name: String, address: String, key: String, system: String, version: String) {
        self.id = id
        self.name = name
        self.address = address
        self.key = key
        self.system = system
        self.version = version
    }
}

/// The prime, as a worker knows it.
public struct PrimeRecord: Codable, Equatable {
    public var name: String
    public var key: String

    public init(name: String, key: String) {
        self.name = name
        self.key = key
    }
}

/// A workspace on the prime and the folder on a worker that matches it.
public struct CounterpartRecord: Codable, Equatable {
    /// The workspace's folder on the prime.
    public var workspace: String
    /// The worker's `id`.
    public var worker: String
    /// The folder on the worker, and what the worker calls it.
    public var path: String
    public var name: String
    /// The port's repository on GitHub, "owner/name", when it has one.
    public var repository: String?
    /// Whether a run starts by itself when the port falls behind.
    public var byItself: Bool

    public init(workspace: String, worker: String, path: String, name: String, repository: String?, byItself: Bool) {
        self.workspace = workspace
        self.worker = worker
        self.path = path
        self.name = name
        self.repository = repository
        self.byItself = byItself
    }
}

/// A run that was started for one version of a workspace's lead.
public struct RunRecord: Codable, Equatable {
    public var workspace: String
    public var version: String
    /// The worker's name for the terminal, once it has started.
    public var terminal: String?
    public var startedAt: Double
    /// The standing the owner was last told of for this run, by its name.
    /// It is kept so that what happened while Utopia was closed is told when
    /// it is opened, and nothing is told twice.
    public var announced: String?

    public init(workspace: String, version: String, terminal: String?, startedAt: Double, announced: String? = nil) {
        self.workspace = workspace
        self.version = version
        self.terminal = terminal
        self.startedAt = startedAt
        self.announced = announced
    }
}

public struct AllianceState: Codable, Equatable {
    /// Worker: whether the port is open to a prime.
    public var accepting = false
    /// Worker: the prime it agreed to.
    public var prime: PrimeRecord?
    /// Prime: its workers.
    public var workers: [WorkerRecord] = []
    /// Prime: which workspace goes with which folder on which worker.
    public var counterparts: [CounterpartRecord] = []
    /// Worker: the folders its prime made counterparts.
    public var hosted: [String] = []
    /// Prime: the runs started, one for a workspace and a version.
    public var runs: [RunRecord] = []
    /// Prime: what a run is told to do.
    public var instruction = RunRules.defaultInstruction

    public enum Role {
        case none, prime, worker
    }

    /// A copy is one or the other at a time.
    public var role: Role {
        if accepting || prime != nil { return .worker }
        return workers.isEmpty ? .none : .prime
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // A part that cannot be read is left at its default, as a missing one
        // is: the app's whole state is in one file, and one bad entry here
        // must not cost the rest.
        accepting = (try? c.decodeIfPresent(Bool.self, forKey: .accepting)) ?? false
        prime = try? c.decodeIfPresent(PrimeRecord.self, forKey: .prime)
        workers = (try? c.decodeIfPresent([WorkerRecord].self, forKey: .workers)) ?? []
        counterparts = (try? c.decodeIfPresent([CounterpartRecord].self, forKey: .counterparts)) ?? []
        hosted = (try? c.decodeIfPresent([String].self, forKey: .hosted)) ?? []
        runs = (try? c.decodeIfPresent([RunRecord].self, forKey: .runs)) ?? []
        instruction = (try? c.decodeIfPresent(String.self, forKey: .instruction)) ?? RunRules.defaultInstruction
    }
}
