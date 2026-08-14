// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EjectNya",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "EjectNya", targets: ["EjectNya"])],
    targets: [
        .target(name: "EjectNyaCore", path: "Sources/EjectNyaCore"),
        .executableTarget(
            name: "EjectNya",
            dependencies: ["EjectNyaCore"],
            path: "Sources/EjectNya"
        ),
        .testTarget(
            name: "EjectNyaTests",
            dependencies: ["EjectNyaCore"],
            path: "Tests/EjectNyaTests"
        ),
    ]
)
