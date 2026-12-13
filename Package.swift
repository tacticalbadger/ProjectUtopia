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
        .executableTarget(
            name: "Utopia",
            dependencies: [
                "CUtopiaCore",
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
