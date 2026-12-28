// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "CleanupKit", platforms: [.macOS(.v26)],
    products: [.library(name: "CleanupKit", targets: ["CleanupKit"])],
    dependencies: [.package(path: "../OrbitCore")],
    targets: [
        .target(name: "CleanupKit", dependencies: ["OrbitCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "CleanupKitTests", dependencies: ["CleanupKit", "OrbitCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ])
