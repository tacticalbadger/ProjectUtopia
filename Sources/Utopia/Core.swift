import CUtopiaCore
import Foundation

/// The bridge to the Rust core.
enum Core {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private struct Envelope<T: Decodable>: Decodable {
        let ok: T?
        let err: String?
    }

    private static let queue = DispatchQueue(label: "utopia.core", qos: .userInitiated, attributes: .concurrent)

    private static func raw(_ method: String, _ args: [String: Any]) throws -> Data {
        let json = try JSONSerialization.data(withJSONObject: args)
        guard let text = String(data: json, encoding: .utf8),
              let reply = utopia_call(method, text) else {
            throw Failure(message: "The core gave no reply to \(method)")
        }
        defer { utopia_free_string(reply) }
        return Data(bytes: reply, count: strlen(reply))
    }

    /// Calls a core method and decodes its reply.
    static func call<T: Decodable>(_ type: T.Type, _ method: String, _ args: [String: Any] = [:]) throws -> T {
        let data = try raw(method, args)
        let envelope = try JSONDecoder().decode(Envelope<T>.self, from: data)
        if let err = envelope.err { throw Failure(message: err) }
        guard let value = envelope.ok else { throw Failure(message: "The core gave an empty reply to \(method)") }
        return value
    }

    /// As `call`, but off the main thread; the completion runs on the main thread.
    static func async<T: Decodable>(_ type: T.Type, _ method: String, _ args: [String: Any] = [:],
                                    completion: @escaping (Result<T, Error>) -> Void) {
        queue.async {
            let result = Result { try call(type, method, args) }
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// Colour spans for a document: groups of start, length, 0xRRGGBB and flags.
    static func highlight(text: String, path: String, themeID: String) -> [UInt32] {
        var copy = text
        var count = 0
        let pointer: UnsafeMutablePointer<UInt32>? = copy.withUTF8 { buffer in
            utopia_highlight(buffer.baseAddress, buffer.count, path, themeID, &count)
        }
        guard let pointer, count > 0 else { return [] }
        defer { utopia_free_u32(pointer, count) }
        return Array(UnsafeBufferPointer(start: pointer, count: count))
    }

    static func background(_ work: @escaping () -> Void) {
        queue.async(execute: work)
    }
}

// MARK: - Replies

struct DirEntry: Decodable {
    let name: String
    let path: String
    let dir: Bool
}

struct FileHit: Decodable {
    let path: String
    let score: Int
}

struct SearchMatch: Decodable {
    let line: Int
    let col: Int
    let len: Int
    let text: String
    let pre: Int
    let mlen: Int
}

struct SearchFile: Decodable {
    let path: String
    let rel: String
    let matches: [SearchMatch]
}

struct SearchReply: Decodable {
    let files: [SearchFile]
    let matches: Int
    let truncated: Bool
}

struct GitFile: Decodable, Hashable {
    let path: String
    let x: String
    let y: String
    let orig: String?
    let conflict: Bool

    var isUntracked: Bool { x == "?" }
    /// Something is staged for commit.
    var hasStaged: Bool { !isUntracked && !conflict && x != "." }
    /// Something in the working tree is not staged.
    var hasUnstaged: Bool { isUntracked || conflict || y != "." }
}

struct GitStatus: Decodable {
    let repo: Bool
    let root: String?
    let branch: String?
    let oid: String?
    let upstream: String?
    let ahead: Int?
    let behind: Int?
    let files: [GitFile]?

    static let none = GitStatus(repo: false, root: nil, branch: nil, oid: nil, upstream: nil, ahead: nil, behind: nil, files: nil)

    var changed: [GitFile] { files ?? [] }
    var branchLabel: String {
        guard repo else { return "" }
        if branch == "(detached)" { return String((oid ?? "").prefix(7)) }
        return branch ?? ""
    }
}

struct GraphRef: Decodable {
    let name: String
    let kind: String
}

struct GraphRow: Decodable {
    let id: String
    let parents: [String]
    let author: String
    let email: String
    let time: Double
    let subject: String
    let refs: [GraphRef]
    let col: Int
    let color: Int
    let lines: [[Int]]

    var isWIP: Bool { id == "WIP" }
}

struct GraphLog: Decodable {
    let rows: [GraphRow]
    let maxCols: Int
    let head: String?
}

struct GitRefEntry: Decodable {
    let name: String
    let full: String
    let oid: String
    let upstream: String
    let track: String
    let current: Bool
    let time: Double
    let subject: String
}

struct GitStash: Decodable {
    let name: String
    let subject: String
    let oid: String
}

struct GitRefs: Decodable {
    let local: [GitRefEntry]
    let remote: [GitRefEntry]
    let tags: [GitRefEntry]
    let stashes: [GitStash]
}

struct CommitFile: Decodable {
    let status: String
    let path: String
    let orig: String?
}

struct GitRun: Decodable {
    let code: Int
    let out: String
    let err: String

    var ok: Bool { code == 0 }
    var message: String {
        let text = err.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? out.trimmingCharacters(in: .whitespacesAndNewlines) : text
    }
}

struct ThemeInfo: Decodable, Hashable, Identifiable {
    let id: String
    let name: String
    let kind: String
    let source: String
    let `extension`: String
}

struct ThemeReply: Decodable {
    let id: String
    let name: String
    let colors: [String: ColorValue]
}

/// A theme colour entry: every key is a "#rrggbb" string except `dark`.
enum ColorValue: Decodable {
    case text(String)
    case flag(Bool)

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let b = try? c.decode(Bool.self) { self = .flag(b) } else { self = .text(try c.decode(String.self)) }
    }
}

struct InstalledExtension: Decodable {
    let id: String
    let version: String
    let name: String
    let path: String
    let themes: [ThemeInfo]
    let grammars: Int
    let snippets: Int
    let iconThemes: Int
    let runsCode: Bool
}

// MARK: - Git helpers

enum Git {
    /// Runs git in `root`, off the main thread; the completion runs on the main thread.
    static func run(_ root: String, _ args: [String], completion: @escaping (GitRun) -> Void) {
        Core.async(GitRun.self, "git.run", ["root": root, "args": args]) { result in
            switch result {
            case .success(let r): completion(r)
            case .failure(let e): completion(GitRun(code: -1, out: "", err: e.localizedDescription))
            }
        }
    }

    static func runSync(_ root: String, _ args: [String]) -> GitRun {
        (try? Core.call(GitRun.self, "git.run", ["root": root, "args": args]))
            ?? GitRun(code: -1, out: "", err: "git could not be run")
    }
}
