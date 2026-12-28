// swift-tools-version:6.2
import PackageDescription
let package = Package(
    name: "MonitorKit", platforms: [.macOS(.v26)],
    products: [.library(name: "MonitorKit", targets: ["MonitorKit"])],
    dependencies: [.package(path: "../OrbitCore")],
    targets: [
        .target(name: "MonitorKit", dependencies: ["OrbitCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "MonitorKitTests", dependencies: ["MonitorKit", "OrbitCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ])
