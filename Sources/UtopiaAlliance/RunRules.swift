// When a run starts, and what it is told.
import Foundation

public enum RunRules {
    /// What a run is told unless the owner writes something else. `{lead}`
    /// and `{version}` are filled in.
    public static let defaultInstruction =
        "{lead} has published version {version}. Bring this app level with it, as this repository's notes "
        + "describe for a parity update, and test it. Then build the release and leave it on GitHub as a draft. "
        + "Do not publish it. If you cannot finish, say what stopped you."

    /// A run that has printed nothing for this long needs the owner.
    public static let quietLimit = 1800.0

    public static func instruction(_ template: String, lead: String, version: String) -> String {
        var filled = ""
        var rest = Substring(template)
        // One pass, so that what is filled in is never itself filled in.
        while let brace = rest.firstIndex(of: "{") {
            filled += rest[..<brace]
            rest = rest[brace...]
            if rest.hasPrefix("{lead}") {
                filled += lead
                rest = rest.dropFirst("{lead}".count)
            } else if rest.hasPrefix("{version}") {
                filled += version
                rest = rest.dropFirst("{version}".count)
            } else {
                filled += "{"
                rest = rest.dropFirst()
            }
        }
        return filled + rest
    }

    /// The text as one word for a POSIX shell, whatever it holds.
    public static func shellQuoted(_ text: String) -> String {
        // A program's argument cannot hold a NUL, so none is passed on.
        let plain = text.replacingOccurrences(of: "\0", with: "")
        return "'" + plain.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Whether this is a GitHub repository's name: "owner/name" and nothing else.
    public static func isRepository(_ name: String) -> Bool {
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { part in
            !part.isEmpty && part != "." && part != ".."
                && part.unicodeScalars.allSatisfy { scalar in
                    scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "._-".unicodeScalars.contains(scalar))
                }
        }
    }

    /// "owner/name" from the address of a remote on GitHub, in any of the
    /// forms git accepts. Nil for anywhere else.
    public static func repository(fromRemote url: String) -> String? {
        let text = url.trimmingCharacters(in: .whitespacesAndNewlines)
        var host: Substring
        var path: Substring
        if let scheme = text.range(of: "://") {
            // https://[user@]host[:port]/owner/name
            let rest = text[scheme.upperBound...]
            guard let slash = rest.firstIndex(of: "/") else { return nil }
            host = rest[..<slash]
            path = rest[rest.index(after: slash)...]
            if let port = host.lastIndex(of: ":") { host = host[..<port] }
        } else if let colon = text.firstIndex(of: ":") {
            // [user@]host:owner/name
            host = text[..<colon]
            path = text[text.index(after: colon)...]
        } else {
            return nil
        }
        if let at = host.lastIndex(of: "@") { host = host[host.index(after: at)...] }
        guard host.lowercased() == "github.com" else { return nil }
        while path.hasSuffix("/") { path = path.dropLast() }
        if path.hasSuffix(".git") { path = path.dropLast(4) }
        return isRepository(String(path)) ? String(path) : nil
    }

    /// Everything that decides whether a run starts by itself.
    public struct Question {
        public var standing: Standing
        /// The counterpart's "by itself" switch.
        public var byItself: Bool
        public var workerConnected: Bool
        /// A run on that worker is working or needs the owner.
        public var workerBusy: Bool
        /// A session the owner started in the counterpart is still going.
        public var paneOpen: Bool
        /// A run was already started for this workspace and version.
        public var alreadyRan: Bool

        public init(
            standing: Standing, byItself: Bool, workerConnected: Bool, workerBusy: Bool, paneOpen: Bool, alreadyRan: Bool
        ) {
            self.standing = standing
            self.byItself = byItself
            self.workerConnected = workerConnected
            self.workerBusy = workerBusy
            self.paneOpen = paneOpen
            self.alreadyRan = alreadyRan
        }
    }

    public static func shouldStart(_ q: Question) -> Bool {
        guard case .behind = q.standing else { return false }
        return q.byItself && q.workerConnected && !q.workerBusy && !q.paneOpen && !q.alreadyRan
    }
}
