// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Awake",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Awake", targets: ["Awake"]),
        .executable(name: "AwakeLidGuard", targets: ["AwakeLidGuard"]),
    ],
    targets: [
        .target(name: "AwakePower"),
        .target(name: "AwakeCore", dependencies: ["AwakePower"]),
        .executableTarget(name: "Awake", dependencies: ["AwakeCore", "AwakePower"]),
        .executableTarget(name: "AwakeLidGuard", dependencies: ["AwakePower"]),
        .testTarget(name: "AwakeCoreTests", dependencies: ["AwakeCore", "AwakePower"]),
    ]
)
