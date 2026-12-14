// Where a port stands against its lead, worked out from the two
// repositories' releases on GitHub and from the run, if one was started.
import Foundation

/// A version such as 0.6.1: one to four numbers with dots between, as the
/// updater reads them. A tag may put a "v" in front.
public struct Version: Comparable {
    private let numbers: [Int]
    /// Without the "v".
    public let text: String

    public init?(tag: String) {
        let text = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 9, part.utf8.allSatisfy({ (48...57).contains($0) }), let number = Int(part)
            else { return nil }
            numbers.append(number)
        }
        self.numbers = numbers
        self.text = text
    }

    /// A number that is missing counts as zero, so 1.2 is 1.2.0.
    private func number(_ index: Int) -> Int {
        index < numbers.count ? numbers[index] : 0
    }

    public static func < (a: Version, b: Version) -> Bool {
        for index in 0..<max(a.numbers.count, b.numbers.count) where a.number(index) != b.number(index) {
            return a.number(index) < b.number(index)
        }
        return false
    }

    public static func == (a: Version, b: Version) -> Bool {
        !(a < b) && !(b < a)
    }
}

/// A release, with the parts of GitHub's description that matter here.
public struct Release: Decodable, Equatable {
    public let tagName: String
    public let draft: Bool
    public let prerelease: Bool
    /// How many files it holds.
    public let assetCount: Int

    public init(tagName: String, draft: Bool, prerelease: Bool, assetCount: Int) {
        self.tagName = tagName
        self.draft = draft
        self.prerelease = prerelease
        self.assetCount = assetCount
    }

    private enum Keys: String, CodingKey {
        case tagName = "tag_name"
        case draft, prerelease, assets
    }

    private struct Asset: Decodable {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        tagName = try c.decode(String.self, forKey: .tagName)
        draft = try c.decodeIfPresent(Bool.self, forKey: .draft) ?? false
        prerelease = try c.decodeIfPresent(Bool.self, forKey: .prerelease) ?? false
        assetCount = try c.decodeIfPresent([Asset].self, forKey: .assets)?.count ?? 0
    }

    /// Its version, if it is published and its tag is one.
    var published: Version? {
        draft || prerelease ? nil : Version(tag: tagName)
    }

    /// The newest published version in a list of releases, by number.
    public static func newest(_ releases: [Release]) -> Version? {
        releases.compactMap(\.published).max()
    }
}

/// A run, as its worker last described it.
public struct RunView: Equatable {
    /// Whether its program is still going.
    public var running: Bool
    /// How long it has printed nothing.
    public var quietSeconds: Double

    public init(running: Bool, quietSeconds: Double) {
        self.running = running
        self.quietSeconds = quietSeconds
    }
}

public enum Standing: Equatable {
    /// The port's newest published release has the lead's version (or a later one).
    case level(String)
    /// The lead has a newer published release. `port` is nil when the port has none.
    case behind(port: String?, lead: String)
    /// A run is going on the worker.
    case working
    /// The run has printed nothing for half an hour and there is no draft.
    case needsYou
    /// The port has a draft release with the lead's version, holding its files.
    case draftWaiting(String)
    /// The run's program ended and there is no draft.
    case stopped
    /// It could not be worked out, for this reason.
    case unknown(String)

    /// `run` is the run for the lead's newest version, if one was started.
    public static func of(lead: [Release], port: [Release], run: RunView?) -> Standing {
        guard let leads = Release.newest(lead) else {
            return .unknown("The lead has no published release.")
        }
        let ports = Release.newest(port)
        if let ports, ports >= leads { return .level(ports.text) }
        if port.contains(where: { $0.draft && $0.assetCount > 0 && Version(tag: $0.tagName) == leads }) {
            return .draftWaiting(leads.text)
        }
        if let run {
            if !run.running { return .stopped }
            return run.quietSeconds >= RunRules.quietLimit ? .needsYou : .working
        }
        return .behind(port: ports?.text, lead: leads.text)
    }

    /// One word for each, for checks to read.
    public var name: String {
        switch self {
        case .level: return "level"
        case .behind: return "behind"
        case .working: return "working"
        case .needsYou: return "needsYou"
        case .draftWaiting: return "draftWaiting"
        case .stopped: return "stopped"
        case .unknown: return "unknown"
        }
    }

    /// The words for the status bar and the Alliance pane. The systems are
    /// named as a person would: "Windows", "Mac".
    public func text(portSystem: String, leadSystem: String) -> String {
        switch self {
        case .level(let version): return "\(portSystem) \(version): level"
        case .behind(let port?, let lead): return "\(portSystem) \(port), \(leadSystem) \(lead): behind"
        case .behind(nil, let lead): return "\(portSystem) has no release, \(leadSystem) \(lead): behind"
        case .working: return "\(portSystem): working"
        case .needsYou: return "\(portSystem): needs you"
        case .draftWaiting(let version): return "\(portSystem) \(version): draft waiting"
        case .stopped: return "\(portSystem): stopped"
        case .unknown: return "\(portSystem): unknown"
        }
    }
}
