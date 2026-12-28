// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "BackupKit", platforms: [.macOS(.v26)],
    products: [.library(name: "BackupKit", targets: ["BackupKit"])],
    dependencies: [.package(path: "../OrbitCore")],
    targets: [
        .target(name: "BackupKit", dependencies: ["OrbitCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "BackupKitTests", dependencies: ["BackupKit", "OrbitCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ])
