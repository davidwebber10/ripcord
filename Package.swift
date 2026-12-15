// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Ripcord",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "Ripcord", targets: ["Ripcord"])],
    targets: [
        .target(name: "RipcordCore"),
        .executableTarget(name: "Ripcord", dependencies: ["RipcordCore"]),
        .testTarget(name: "RipcordCoreTests", dependencies: ["RipcordCore"])
    ]
)
