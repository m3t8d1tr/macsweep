// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "macsweep",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "macsweep", targets: ["macsweep"])],
    targets: [
        .target(name: "SweepCore"),
        .executableTarget(name: "macsweep", dependencies: ["SweepCore"]),
        .testTarget(name: "SweepCoreTests", dependencies: ["SweepCore"]),
    ]
)
