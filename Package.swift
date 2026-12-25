// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Swissroll",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "Swissroll", path: "Sources/Swissroll"),
        .testTarget(name: "SwissrollTests", dependencies: ["Swissroll"])
    ]
)
