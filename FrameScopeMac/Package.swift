// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FrameScopeMac",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "FrameKit", targets: ["FrameKit"]),
        .executable(name: "fsctl", targets: ["fsctl"]),
        .executable(name: "FrameScopeApp", targets: ["FrameScopeApp"]),
    ],
    targets: [
        // System sqlite3 (ships with macOS) exposed as a Swift module.
        .systemLibrary(name: "CSQLite", path: "Sources/CSQLite"),

        // Pure-logic core: adb wrapper, timestats parser, non-root system
        // metrics, SQLite store, exporters. Ported from the Rust backend 1:1
        // so it produces the same numbers and the same files.
        .target(
            name: "FrameKit",
            dependencies: ["CSQLite"],
            resources: [.process("Resources")]
        ),

        // Headless verifier: parse a dump, drive adb, dump session stats, and
        // run the parity self-test (`fsctl selftest`). The checks live here
        // rather than in a test target so they run on a bare Command Line
        // Tools install, which ships neither XCTest nor swift-testing.
        .executableTarget(name: "fsctl", dependencies: ["FrameKit"]),

        // The native macOS app.
        .executableTarget(name: "FrameScopeApp", dependencies: ["FrameKit"]),
    ]
)
