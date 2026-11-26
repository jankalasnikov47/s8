// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ClaudeSubSwitcher",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .library(name: "CSubCore", targets: ["CSubCore"]),
        .executable(name: "csub", targets: ["csub"]),
        .executable(name: "S8", targets: ["S8"]),
    ],
    targets: [
        .target(
            name: "CSubCore",
            path: "Sources/CSubCore"
        ),
        .executableTarget(
            name: "csub",
            dependencies: ["CSubCore"],
            path: "Sources/csub"
        ),
        .executableTarget(
            name: "S8",
            dependencies: ["CSubCore"],
            path: "Sources/S8"
        ),
        .testTarget(
            name: "CSubCoreTests",
            dependencies: ["CSubCore"],
            path: "Tests/CSubCoreTests"
        ),
    ]
)
