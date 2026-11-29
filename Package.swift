// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Awake",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Awake", targets: ["Awake"]),
        .executable(name: "AwakeLidGuard", targets: ["AwakeLidGuard"]),
        .executable(name: "AwakeCLI", targets: ["AwakeCLI"])
    ],
    targets: [
        .target(name: "AwakePower"),
        .target(name: "AwakeCore", dependencies: ["AwakePower"]),
        .executableTarget(name: "Awake", dependencies: ["AwakeCore", "AwakePower"]),
        .executableTarget(name: "AwakeLidGuard", dependencies: ["AwakePower"]),
        // Installed as Contents/Helpers/awake. The target is not named "awake" because the
        // build directory is case-insensitive and already holds "Awake".
        .executableTarget(name: "AwakeCLI", dependencies: ["AwakeCore", "AwakePower"]),
        .testTarget(name: "AwakeCoreTests", dependencies: ["AwakeCore", "AwakePower"])
    ]
)
