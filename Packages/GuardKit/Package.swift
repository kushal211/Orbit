// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "GuardKit", platforms: [.macOS(.v26)],
    products: [.library(name: "GuardKit", targets: ["GuardKit"])],
    dependencies: [.package(path: "../OrbitCore")],
    targets: [
        .target(name: "GuardKit", dependencies: ["OrbitCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "GuardKitTests", dependencies: ["GuardKit", "OrbitCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ])
