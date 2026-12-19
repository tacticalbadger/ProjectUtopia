// Tests for UtopiaUpdate, the checks made on a downloaded update before it
// is installed, (in AllianceChecks.swift) for UtopiaAlliance and (in
// DockChecks.swift) for UtopiaDock. Run them with
//
//     swift run UtopiaChecks
//
// Three more checks need an app signed with a Developer ID certificate,
// which cannot be made up on the spot. Name one to run them:
//
//     UTOPIA_CHECKS_SIGNED_APP=/Applications/Some.app swift run UtopiaChecks
//
// The program exits with 1 when any check fails.
import Foundation
import UtopiaUpdate

// MARK: A small test harness

struct Failed: Error, CustomStringConvertible {
    let description: String
}

var total = 0
var failures = 0

func group(_ name: String) {
    print(name)
}

func check(_ name: String, _ body: () throws -> Void) {
    total += 1
    do {
        try body()
        print("  ok    \(name)")
    } catch {
        failures += 1
        print("  FAIL  \(name): \(error)")
    }
}

func expect(_ condition: Bool, _ what: @autoclosure () -> String = "", line: UInt = #line) throws {
    if !condition { throw Failed(description: "line \(line): expectation not met \(what())") }
}

func expectEqual<T: Equatable>(_ got: T, _ wanted: T, line: UInt = #line) throws {
    if got != wanted { throw Failed(description: "line \(line): got \(got), wanted \(wanted)") }
}

/// The body must throw exactly this error.
func expectThrows<E: Error & Equatable>(_ wanted: E, line: UInt = #line, _ body: () throws -> Void) throws {
    do {
        try body()
    } catch let error as E {
        if error == wanted { return }
        throw Failed(description: "line \(line): threw \(error), wanted \(wanted)")
    } catch {
        throw Failed(description: "line \(line): threw \(error), wanted \(wanted)")
    }
    throw Failed(description: "line \(line): threw nothing, wanted \(wanted)")
}

/// The body must throw an error of this type.
func expectThrows<E: Error>(_ type: E.Type, line: UInt = #line, _ body: () throws -> Void) throws {
    do {
        try body()
    } catch is E {
        return
    } catch {
        throw Failed(description: "line \(line): threw \(error), wanted a \(type)")
    }
    throw Failed(description: "line \(line): threw nothing, wanted a \(type)")
}

func unwrap<T>(_ value: T?, line: UInt = #line) throws -> T {
    guard let value else { throw Failed(description: "line \(line): got nil") }
    return value
}

struct ToolFailed: Error {
    let output: String
}

@discardableResult
func run(_ tool: String, _ arguments: [String]) throws -> String {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: tool)
    task.arguments = arguments
    let pipe = Pipe()
    task.standardOutput = pipe
    task.standardError = pipe
    try task.run()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    task.waitUntilExit()
    if task.terminationStatus != 0 { throw ToolFailed(output: output) }
    return output
}

/// A folder of its own for one check, removed afterwards.
final class Scratch {
    let path: String

    init() throws {
        path = NSTemporaryDirectory() + "utopia-checks-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    }

    deinit {
        _ = try? run("/bin/chmod", ["-R", "u+rwx", path])
        try? FileManager.default.removeItem(atPath: path)
    }

    @discardableResult
    func file(_ name: String, _ contents: Data = Data()) throws -> String {
        let full = path + "/" + name
        try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try contents.write(to: URL(fileURLWithPath: full))
        return full
    }

    @discardableResult
    func folder(_ name: String) throws -> String {
        let full = path + "/" + name
        try FileManager.default.createDirectory(atPath: full, withIntermediateDirectories: true)
        return full
    }

    /// A small app, signed for this Mac only, with the given identifier.
    func app(identifier: String = "test.utopia.fixture", version: String = "9.9.9", signed: Bool = true) throws -> String {
        let app = path + "/Fixture.app"
        try FileManager.default.createDirectory(atPath: app + "/Contents/MacOS", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: app + "/Contents/Resources", withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: app + "/Contents/MacOS/Fixture")
        try Data("some data\n".utf8).write(to: URL(fileURLWithPath: app + "/Contents/Resources/data.txt"))
        let plist: [String: Any] = [
            "CFBundleIdentifier": identifier,
            "CFBundleExecutable": "Fixture",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": version,
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: app + "/Contents/Info.plist"))
        if signed {
            try run("/usr/bin/codesign", ["--force", "--sign", "-", "--identifier", identifier, app])
        } else {
            // The program was copied from the system, so it arrives signed by Apple.
            try run("/usr/bin/codesign", ["--remove-signature", app + "/Contents/MacOS/Fixture"])
        }
        return app
    }
}

let calculator = "/System/Applications/Calculator.app"
let fixtureRequirement = "identifier \"test.utopia.fixture\""

// MARK: Checksums

group("Checksums")

check("a small file's checksum is the known one") {
    let scratch = try Scratch()
    let file = try scratch.file("abc.txt", Data("abc".utf8))
    try expectEqual(try UpdateFiles.sha256(ofFileAt: file), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
}

check("a file of several megabytes matches the system's own tool") {
    let scratch = try Scratch()
    var bytes = Data(count: 3_300_001)
    for i in stride(from: 0, to: bytes.count, by: 997) { bytes[i] = UInt8(i % 251) }
    let file = try scratch.file("big.bin", bytes)
    let wanted = String(try run("/usr/bin/shasum", ["-a", "256", file]).prefix(64))
    try expectEqual(try UpdateFiles.sha256(ofFileAt: file), wanted)
}

check("a missing file is an error") {
    let scratch = try Scratch()
    try expectThrows(UpdateError.self) { _ = try UpdateFiles.sha256(ofFileAt: scratch.path + "/nothing.zip") }
}

// MARK: What was unpacked

group("An unpacked update")

check("the app in the folder is found") {
    let scratch = try Scratch()
    let folder = try scratch.folder("unpacked")
    try scratch.folder("unpacked/Utopia.app/Contents")
    try scratch.folder("unpacked/__MACOSX")
    try scratch.file("unpacked/.DS_Store")
    try expectEqual(try UpdateFiles.app(in: folder), folder + "/Utopia.app")
}

check("a folder without an app is an error") {
    let scratch = try Scratch()
    let folder = try scratch.folder("unpacked")
    try scratch.file("unpacked/readme.txt", Data("hello".utf8))
    try expectThrows(UpdateError.self) { _ = try UpdateFiles.app(in: folder) }
}

check("a folder with two apps is an error") {
    let scratch = try Scratch()
    let folder = try scratch.folder("unpacked")
    try scratch.folder("unpacked/Utopia.app/Contents")
    try scratch.folder("unpacked/Other.app/Contents")
    try expectThrows(UpdateError.self) { _ = try UpdateFiles.app(in: folder) }
}

check("a file that is only named like an app is not one") {
    let scratch = try Scratch()
    let folder = try scratch.folder("unpacked")
    try scratch.file("unpacked/Utopia.app", Data("not a folder".utf8))
    try expectThrows(UpdateError.self) { _ = try UpdateFiles.app(in: folder) }
}

check("an app's version is read") {
    let scratch = try Scratch()
    let app = try scratch.app(version: "1.2.3", signed: false)
    try expectEqual(UpdateFiles.version(ofAppAt: app), "1.2.3")
    try expectEqual(UpdateFiles.version(ofAppAt: scratch.path + "/Missing.app"), nil)
}

// MARK: Where the app is

group("Where the running app is")

check("an app in a folder that can be changed is fine") {
    let scratch = try Scratch()
    let folder = try scratch.folder("Applications")
    try expectEqual(UpdateFiles.problemInstalling(at: folder + "/Utopia.app"), nil)
}

check("an app that macOS runs from a temporary copy cannot update") {
    let path = "/private/var/folders/ab/xyz/T/AppTranslocation/6D0C3A9B-0000-4E7A-9A51-000000000000/d/Utopia.app"
    let problem = try unwrap(UpdateFiles.problemInstalling(at: path))
    try expect(problem.contains("Applications"), problem)
}

check("an app in a folder that cannot be changed cannot update") {
    let scratch = try Scratch()
    let folder = try scratch.folder("Locked")
    try run("/bin/chmod", ["555", folder])
    let problem = try unwrap(UpdateFiles.problemInstalling(at: folder + "/Utopia.app"))
    try expect(problem.contains("Locked"), problem)
}

check("a program that is not an app cannot update") {
    let scratch = try Scratch()
    try expect(UpdateFiles.problemInstalling(at: scratch.path + "/debug") != nil)
}

// MARK: Signatures

group("Signatures")

check("code that meets the requirement passes") {
    try CodeSignature.check(calculator, requirement: "anchor apple")
    let scratch = try Scratch()
    try CodeSignature.check(try scratch.app(), requirement: fixtureRequirement)
}

check("code signed as something else is turned away") {
    let scratch = try Scratch()
    let app = try scratch.app()
    try expectThrows(SignatureProblem.wrongSigner) {
        try CodeSignature.check(app, requirement: "identifier \"some.other.app\"")
    }
}

check("an Apple app does not pass for a developer's app") {
    let signer = CodeSignature.Signer(team: "ABCDE12345", identifier: "com.apple.calculator")
    let requirement = try unwrap(CodeSignature.requirement(for: signer))
    try expectThrows(SignatureProblem.wrongSigner) { try CodeSignature.check(calculator, requirement: requirement) }
}

check("an app signed for this Mac only does not pass for a developer's app") {
    let scratch = try Scratch()
    let app = try scratch.app()
    let signer = CodeSignature.Signer(team: "ABCDE12345", identifier: "test.utopia.fixture")
    let requirement = try unwrap(CodeSignature.requirement(for: signer))
    try expectThrows(SignatureProblem.wrongSigner) { try CodeSignature.check(app, requirement: requirement) }
}

check("a file changed after signing is noticed") {
    let scratch = try Scratch()
    let app = try scratch.app()
    try Data("something else\n".utf8).write(to: URL(fileURLWithPath: app + "/Contents/Resources/data.txt"))
    try expectThrows(SignatureProblem.changed) { try CodeSignature.check(app, requirement: fixtureRequirement) }
}

check("a file added after signing is noticed") {
    let scratch = try Scratch()
    let app = try scratch.app()
    try Data("#!/bin/sh\n".utf8).write(to: URL(fileURLWithPath: app + "/Contents/Resources/extra.sh"))
    try expectThrows(SignatureProblem.changed) { try CodeSignature.check(app, requirement: fixtureRequirement) }
}

check("a program changed after signing is noticed") {
    let scratch = try Scratch()
    let app = try scratch.app()
    let program = URL(fileURLWithPath: app + "/Contents/MacOS/Fixture")
    var bytes = try Data(contentsOf: program)
    bytes[bytes.count / 2] ^= 0xFF
    try bytes.write(to: program)
    try expectThrows(SignatureProblem.changed) { try CodeSignature.check(app, requirement: fixtureRequirement) }
}

check("an app without a signature is turned away") {
    let scratch = try Scratch()
    let app = try scratch.app(signed: false)
    try expectThrows(SignatureProblem.unsigned) { try CodeSignature.check(app, requirement: fixtureRequirement) }
}

check("a requirement names the team and the app") {
    let signer = CodeSignature.Signer(team: "ABCDE12345", identifier: "app.example.editor")
    let requirement = try unwrap(CodeSignature.requirement(for: signer))
    try expect(requirement.contains("\"ABCDE12345\""), requirement)
    try expect(requirement.contains("\"app.example.editor\""), requirement)
    try expect(requirement.contains("anchor apple generic"), requirement)
}

check("a signer that could break out of the requirement gets none") {
    try expectEqual(CodeSignature.requirement(for: .init(team: "ABCDE\" or anchor apple", identifier: "app.example.editor")), nil)
    try expectEqual(CodeSignature.requirement(for: .init(team: "ABCDE12345", identifier: "x\" or \"y")), nil)
    try expectEqual(CodeSignature.requirement(for: .init(team: "", identifier: "app.example.editor")), nil)
}

check("an app signed for this Mac only has no developer") {
    let scratch = try Scratch()
    let app = try scratch.app()
    try expectEqual(CodeSignature.signer(ofAppAt: app), nil)
    try expectEqual(CodeSignature.signer(ofAppAt: scratch.path + "/Missing.app"), nil)
}

// MARK: A developer's signature

group("A developer's signature")

if let signed = ProcessInfo.processInfo.environment["UTOPIA_CHECKS_SIGNED_APP"] {
    check("an app signed by a developer names that developer") {
        let signer = try unwrap(CodeSignature.signer(ofAppAt: signed))
        try expectEqual(signer.team.count, 10)
        try expect(!signer.identifier.isEmpty)
    }

    check("a developer's app meets the requirement made from its own signer") {
        let signer = try unwrap(CodeSignature.signer(ofAppAt: signed))
        try CodeSignature.check(signed, requirement: try unwrap(CodeSignature.requirement(for: signer)))
    }

    check("a developer's app does not pass for another team's") {
        let signer = try unwrap(CodeSignature.signer(ofAppAt: signed))
        let other = CodeSignature.Signer(team: "ABCDE12345", identifier: signer.identifier)
        let requirement = try unwrap(CodeSignature.requirement(for: other))
        try expectThrows(SignatureProblem.wrongSigner) { try CodeSignature.check(signed, requirement: requirement) }
    }
} else {
    print("  skip  three checks that need a developer-signed app (see the top of this file)")
}

allianceChecks()
dockChecks()

print()
if failures > 0 {
    print("\(failures) of \(total) checks failed")
    exit(1)
}
print("all \(total) checks passed")
