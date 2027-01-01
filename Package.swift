// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LoScaricone",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "MegaKit"),
        .executableTarget(name: "LoScaricone", dependencies: ["MegaKit"]),
        .testTarget(name: "MegaKitTests", dependencies: ["MegaKit", "LoScaricone"]),
    ]
)
