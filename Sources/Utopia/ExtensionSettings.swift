import Foundation

/// Settings for language servers and extensions, in VS Code's own form: a
/// JSON object keyed by dotted names such as "yaml.format.enable". They are
/// read from Utopia's `extension-settings.json`, and a workspace's own
/// `.vscode/settings.json` is laid over that.
final class ExtensionSettings {
    static let shared = ExtensionSettings()

    static var userFile: String { AppState.supportDir.appendingPath("extension-settings.json") }

    private var cache: [String: (Date, [String: Any])] = [:]

    private func read(_ path: String) -> [String: Any] {
        let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        guard let modified else { return [:] }
        if let (date, value) = cache[path], date == modified { return value }
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [:] }
        // The files may hold comments and trailing commas; the core strips them.
        let raw = (try? Core.call(JSONValue.self, "jsonc.parse", ["text": text]))?.object as? [String: Any] ?? [:]
        let nested = ExtensionSettings.nest(raw)
        cache[path] = (modified, nested)
        return nested
    }

    /// {"a.b": 1} becomes {"a": {"b": 1}}, merged with anything already nested.
    static func nest(_ flat: [String: Any]) -> [String: Any] {
        var out: [String: Any] = [:]
        func insert(_ parts: ArraySlice<String>, _ value: Any, into dict: inout [String: Any]) {
            guard let first = parts.first else { return }
            if parts.count == 1 {
                if let existing = dict[first] as? [String: Any], let incoming = value as? [String: Any] {
                    dict[first] = merge(existing, nest(incoming))
                } else if let incoming = value as? [String: Any] {
                    dict[first] = nest(incoming)
                } else {
                    dict[first] = value
                }
            } else {
                var child = dict[first] as? [String: Any] ?? [:]
                insert(parts.dropFirst(), value, into: &child)
                dict[first] = child
            }
        }
        for (key, value) in flat {
            insert(ArraySlice(key.split(separator: ".").map(String.init)), value, into: &out)
        }
        return out
    }

    static func merge(_ base: [String: Any], _ over: [String: Any]) -> [String: Any] {
        var out = base
        for (key, value) in over {
            if let b = base[key] as? [String: Any], let o = value as? [String: Any] {
                out[key] = merge(b, o)
            } else {
                out[key] = value
            }
        }
        return out
    }

    /// Every setting that applies in a workspace, as a nested object.
    func all(workspace: String?) -> [String: Any] {
        var merged = read(ExtensionSettings.userFile)
        if let workspace {
            merged = ExtensionSettings.merge(merged, read(workspace.appendingPath(".vscode/settings.json")))
        }
        return merged
    }

    /// Saves one setting, by its dotted name, in Utopia's own settings file.
    func set(_ key: String, to value: Any) {
        let path = ExtensionSettings.userFile
        var flat: [String: Any] = [:]
        if let text = try? String(contentsOfFile: path, encoding: .utf8),
           let existing = (try? Core.call(JSONValue.self, "jsonc.parse", ["text": text]))?.object as? [String: Any] {
            flat = existing
        }
        if value is NSNull { flat[key] = nil } else { flat[key] = value }
        if let data = try? JSONSerialization.data(withJSONObject: flat, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
        cache[path] = nil
    }

    /// The value at a dotted section, or everything when there is none.
    func value(section: String?, workspace: String?) -> Any? {
        var current: Any = all(workspace: workspace)
        guard let section, !section.isEmpty else { return current }
        for part in section.split(separator: ".") {
            guard let dict = current as? [String: Any], let next = dict[String(part)] else { return nil }
            current = next
        }
        return current
    }
}

/// Any JSON value, for replies whose shape is not known ahead of time.
enum JSONValue: Decodable {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), dictionary([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? c.decode(Double.self) {
            self = .number(n)
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else if let a = try? c.decode([JSONValue].self) {
            self = .array(a)
        } else {
            self = .dictionary(try c.decode([String: JSONValue].self))
        }
    }

    /// As the Foundation objects JSONSerialization would give.
    var object: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return b
        case .number(let n): return n == n.rounded() && abs(n) < 1e15 ? Int(n) : n
        case .string(let s): return s
        case .array(let a): return a.map(\.object)
        case .dictionary(let d): return d.mapValues(\.object)
        }
    }
}
