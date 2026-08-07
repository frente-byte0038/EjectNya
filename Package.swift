// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EjectNya",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "EjectNya", targets: ["EjectNya"])],
    targets: [.executableTarget(name: "EjectNya", path: "Sources/EjectNya")]
)
