// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Ronda",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "RondaEngine", path: "Sources/RondaEngine"),
        // A página vai para dentro do app pelo `build-app.sh`.
        .target(name: "RondaPanel", dependencies: ["RondaEngine"], path: "Sources/RondaPanel", exclude: ["Web"]),
        .executableTarget(name: "RondaApp", dependencies: ["RondaEngine", "RondaPanel"], path: "Sources/RondaApp"),
        .executableTarget(name: "ronda-cli", dependencies: ["RondaEngine"], path: "Sources/ronda-cli"),
        .testTarget(name: "RondaEngineTests", dependencies: ["RondaEngine", "RondaPanel"], path: "Tests/RondaEngineTests"),
    ]
)
