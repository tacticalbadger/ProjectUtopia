import CryptoKit
import Foundation
import Security

/// Why a downloaded update was turned away.
public struct UpdateError: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// What is wrong with a piece of code's signature.
public enum SignatureProblem: Error, Equatable {
    /// It has no signature at all.
    case unsigned
    /// Its files are not what was signed.
    case changed
    /// The signature is sound, but it is someone else's.
    case wrongSigner
    /// Anything else, with the system's error number.
    case other(Int32)
}

/// Reads and checks code signatures.
public enum CodeSignature {
    /// Who signed an app: the developer's team and the app's identifier.
    public struct Signer: Equatable {
        public let team: String
        public let identifier: String

        public init(team: String, identifier: String) {
            self.team = team
            self.identifier = identifier
        }
    }

    private static func code(at path: String) -> (SecStaticCode?, OSStatus) {
        var code: SecStaticCode?
        let status = SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code)
        return (code, status)
    }

    /// The developer who signed an app. Nil when there is none: the app is
    /// missing, unsigned, or signed for one Mac only.
    public static func signer(ofAppAt path: String) -> Signer? {
        guard FileManager.default.fileExists(atPath: path), let code = code(at: path).0 else { return nil }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let fields = information as? [String: Any],
              let team = fields[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty,
              let identifier = fields[kSecCodeInfoIdentifier as String] as? String, !identifier.isEmpty else {
            return nil
        }
        return Signer(team: team, identifier: identifier)
    }

    /// What code must meet to count as that signer's app, given out with a
    /// Developer ID certificate. Nil when the names could not be quoted safely.
    public static func requirement(for signer: Signer) -> String? {
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.-")
        func isPlain(_ text: String) -> Bool { !text.isEmpty && text.unicodeScalars.allSatisfy(plain.contains) }
        guard isPlain(signer.team), isPlain(signer.identifier) else { return nil }
        // Apple's root, its Developer ID authority, a Developer ID
        // Application certificate, and that certificate's team.
        return "anchor apple generic and identifier \"\(signer.identifier)\""
            + " and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
            + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
            + " and certificate leaf[subject.OU] = \"\(signer.team)\""
    }

    /// Throws a `SignatureProblem` unless every file of the code at `path`
    /// is as it was signed and the signature meets the requirement.
    public static func check(_ path: String, requirement text: String) throws {
        var requirement: SecRequirement?
        let made = SecRequirementCreateWithString(text as CFString, [], &requirement)
        guard made == errSecSuccess, let requirement else { throw SignatureProblem.other(made) }
        let (found, status) = code(at: path)
        guard let code = found else { throw problem(status) }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        // Whether it is intact is asked first, so a changed file is not
        // reported as somebody else's signature.
        let intact = SecStaticCodeCheckValidity(code, flags, nil)
        guard intact == errSecSuccess else { throw problem(intact) }
        let meets = SecStaticCodeCheckValidity(code, flags, requirement)
        guard meets == errSecSuccess else { throw problem(meets) }
    }

    private static func problem(_ status: OSStatus) -> SignatureProblem {
        switch status {
        case errSecCSUnsigned:
            return .unsigned
        case errSecCSReqFailed:
            return .wrongSigner
        case errSecCSSignatureFailed, errSecCSBadResource, errSecCSResourcesNotSealed, errSecCSResourcesNotFound,
             errSecCSResourcesInvalid, errSecCSUnsealedAppRoot, errSecCSUnsealedFrameworkRoot, errSecCSBadMainExecutable:
            return .changed
        default:
            return .other(status)
        }
    }
}

/// The checks made on a downloaded update's files before it is installed.
public enum UpdateFiles {
    /// A file's SHA-256, as 64 lower-case hexadecimal digits.
    public static func sha256(ofFileAt path: String) throws -> String {
        guard let handle = FileHandle(forReadingAtPath: path) else {
            throw UpdateError("The download is not where it was saved (\(path)).")
        }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try autoreleasepool { try handle.read(upToCount: 1 << 20) } ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The one app in the folder a download was unpacked into.
    public static func app(in folder: String) throws -> String {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        let apps = names.sorted().filter { name in
            // A real folder: not a file or a link that is only named like an app.
            let type = (try? FileManager.default.attributesOfItem(atPath: folder + "/" + name))?[.type] as? FileAttributeType
            return name.hasSuffix(".app") && type == .typeDirectory
        }
        guard let app = apps.first else { throw UpdateError("The download did not hold an app.") }
        guard apps.count == 1 else { throw UpdateError("The download held more than one app.") }
        return folder + "/" + app
    }

    /// The version an app gives in its Info.plist.
    public static func version(ofAppAt path: String) -> String? {
        guard let data = FileManager.default.contents(atPath: path + "/Contents/Info.plist"),
              let fields = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else {
            return nil
        }
        return fields["CFBundleShortVersionString"] as? String
    }

    /// Why the app at this path could not be replaced where it is, in words
    /// for the user. Nil when it could.
    public static func problemInstalling(at bundlePath: String) -> String? {
        guard bundlePath.hasSuffix(".app") else {
            return "This copy of Utopia was not started as an app, so there is nothing for an update to replace."
        }
        if bundlePath.contains("/AppTranslocation/") {
            return "macOS is running Utopia from a temporary copy, because the app has not been moved since it was downloaded. "
                + "Move Utopia to your Applications folder, open it from there, and it will be able to update itself."
        }
        let folder = (bundlePath as NSString).deletingLastPathComponent
        guard FileManager.default.isWritableFile(atPath: folder) else {
            let shown = (folder as NSString).abbreviatingWithTildeInPath
            return "Utopia is in \(shown), a folder your account is not allowed to change, so it cannot replace itself there. "
                + "Move Utopia to a folder of your own, or install the new version by hand."
        }
        return nil
    }
}
