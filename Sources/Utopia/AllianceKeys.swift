import Foundation
import Security

/// Where this copy's alliance key is kept. The key is made the first time it
/// is wanted and never leaves this Mac: it lives in the login keychain, or,
/// for a check run that has a folder of its own (UTOPIA_SUPPORT_DIR), in a
/// file there that only its owner can read.
enum AllianceKeys {
    struct Problem: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private struct Pair: Codable {
        let `private`: String
        let `public`: String

        var isSound: Bool {
            [`private`, `public`].allSatisfy { $0.utf8.count == 64 && $0.allSatisfy { $0.isASCII && $0.isHexDigit } }
        }
    }

    private static let service = "app.utopia.ide.alliance"
    private static let account = "identity"
    private static var known: Pair?

    private static var file: String? {
        ProcessInfo.processInfo.environment["UTOPIA_SUPPORT_DIR"] == nil
            ? nil : AppState.supportDir.appendingPath("alliance-key.json")
    }

    /// This copy's key, as hex. Made on first use.
    static func identity() throws -> (private: String, public: String) {
        if let known { return (known.private, known.public) }
        let stored: Pair?
        if let file { stored = try read(file: file) } else { stored = try readKeychain() }
        let pair: Pair
        if let stored {
            pair = stored
        } else {
            pair = try Core.call(Pair.self, "alliance.identity")
            guard pair.isSound else { throw Problem(message: "A key could not be made.") }
            let data = try JSONEncoder().encode(pair)
            if let file { try write(data, file: file) } else { try writeKeychain(data) }
        }
        known = pair
        return (pair.private, pair.public)
    }

    private static func decode(_ data: Data) throws -> Pair {
        guard let pair = try? JSONDecoder().decode(Pair.self, from: data), pair.isSound else {
            throw Problem(message: "This copy's alliance key is damaged.")
        }
        return pair
    }

    // MARK: A file, for check runs

    private static func read(file: String) throws -> Pair? {
        guard FileManager.default.fileExists(atPath: file) else { return nil }
        guard let data = FileManager.default.contents(atPath: file) else {
            throw Problem(message: "This copy's alliance key could not be read.")
        }
        return try decode(data)
    }

    private static func write(_ data: Data, file: String) throws {
        // Made with its permissions, so it is never readable by anybody else.
        guard FileManager.default.createFile(atPath: file, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw Problem(message: "This copy's alliance key could not be saved.")
        }
    }

    // MARK: The keychain

    private static func words(_ status: OSStatus) -> String {
        (SecCopyErrorMessageString(status, nil) as String?) ?? "error \(status)"
    }

    private static func readKeychain() throws -> Pair? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        if status == errSecItemNotFound { return nil }
        // A key that is there but may not be read is not replaced by a new
        // one: that would silently end every alliance this copy is in.
        guard status == errSecSuccess, let data = found as? Data else {
            throw Problem(message: "The keychain did not give this copy's alliance key: \(words(status)).")
        }
        return try decode(data)
    }

    private static func writeKeychain(_ data: Data) throws {
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrLabel as String: "Utopia alliance key",
            kSecValueData as String: data,
        ]
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw Problem(message: "The keychain did not take this copy's alliance key: \(words(status)).")
        }
    }
}
