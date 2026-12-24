// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Gaze",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Gaze", path: "Sources/Gaze"),
        .testTarget(name: "GazeTests", dependencies: ["Gaze"], path: "Tests/GazeTests"),
    ]
)
