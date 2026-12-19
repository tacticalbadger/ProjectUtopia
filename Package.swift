// swift-tools-version:5.9
import Foundation
import PackageDescription

// The Rust core is built first (scripts/build.sh does it) as a static library.
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let coreLibrary = ProcessInfo.processInfo.environment["UTOPIA_CORE_LIB"] ?? "\(root)/core/target/release"

let package = Package(
    name: "Utopia",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", from: "1.2.0"),
    ],
    targets: [
        .target(name: "CUtopiaCore", path: "Sources/CUtopiaCore"),
        // The checks made on a downloaded update. They are a module of their
        // own so that UtopiaChecks can run them without the rest of the app.
        .target(name: "UtopiaUpdate", path: "Sources/UtopiaUpdate"),
        // The rules of an alliance that need no window: where a port stands,
        // when a run starts, what a worker allows, what is saved.
        .target(name: "UtopiaAlliance", path: "Sources/UtopiaAlliance"),
        // The pane layout: the tree of rows and columns, and the rules for
        // rearranging and resizing it. They need no window either.
        .target(name: "UtopiaDock", path: "Sources/UtopiaDock"),
        // `swift run UtopiaChecks` tests UtopiaUpdate, UtopiaAlliance and UtopiaDock. It is a plain program
        // because the Command Line Tools alone cannot build Swift's test targets reliably.
        .executableTarget(
            name: "UtopiaChecks", dependencies: ["UtopiaUpdate", "UtopiaAlliance", "UtopiaDock"], path: "Sources/UtopiaChecks"),
        .executableTarget(
            name: "Utopia",
            dependencies: [
                "CUtopiaCore",
                "UtopiaUpdate",
                "UtopiaAlliance",
                "UtopiaDock",
                .product(name: "SwiftTerm", package: "SwiftTerm"),
            ],
            path: "Sources/Utopia",
            linkerSettings: [
                .unsafeFlags(["-L\(coreLibrary)"]),
                .linkedLibrary("utopia_core"),
            ]
        ),
    ]
)
