// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Ronda",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "RondaEngine", path: "Sources/RondaEngine"),
        .executableTarget(name: "RondaApp", dependencies: ["RondaEngine"], path: "Sources/RondaApp"),
        .executableTarget(name: "ronda-cli", dependencies: ["RondaEngine"], path: "Sources/ronda-cli"),
        .testTarget(name: "RondaEngineTests", dependencies: ["RondaEngine"], path: "Tests/RondaEngineTests"),
    ]
)
