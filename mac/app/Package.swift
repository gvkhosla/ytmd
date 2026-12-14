// swift-tools-version: 5.9
import PackageDescription

// The Rust engine is linked as a static library so the app ships as one binary
// with no runtime dependency beyond the system SQLite macOS already provides.
let coreDirectory = Context.packageDirectory + "/../../core/target/release"

let package = Package(
    name: "ytmd",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "ytmd", targets: ["YtmdApp"])
    ],
    targets: [
        .target(name: "YtmdIntegration", path: "Sources/YtmdIntegration"),
        // Command-line tools do not ship XCTest. Keep these checks runnable
        // with the same toolchain that builds the app, without full Xcode.
        .executableTarget(name: "YtmdIntegrationChecks", dependencies: ["YtmdIntegration"], path: "Tests/YtmdIntegrationChecks"),
        // Writes a brief for a saved video from the command line, through the
        // same code path as the app. Used to try agents and prompts quickly.
        .executableTarget(name: "BriefProbe", dependencies: ["YtmdIntegration"], path: "Tools/BriefProbe"),
        // Asks one question about a saved video, through the same code path as the app.
        .executableTarget(name: "AskProbe", dependencies: ["YtmdIntegration"], path: "Tools/AskProbe"),
        .target(name: "CYtmd", path: "Sources/CYtmd"),
        .executableTarget(
            name: "YtmdApp",
            dependencies: ["CYtmd", "YtmdIntegration"],
            path: "Sources/Ytmd",
            linkerSettings: [
                .unsafeFlags(["-L\(coreDirectory)"]),
                .linkedLibrary("ytmd_core"),
                .linkedLibrary("sqlite3"),
                .linkedFramework("Security"),
            ]
        ),
    ]
)
