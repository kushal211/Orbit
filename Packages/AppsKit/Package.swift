// swift-tools-version:6.2
import PackageDescription
let package = Package(
    name: "AppsKit", platforms: [.macOS(.v26)],
    products: [.library(name: "AppsKit", targets: ["AppsKit"])],
    dependencies: [.package(path: "../OrbitCore")],
    targets: [
        .target(name: "AppsKit", dependencies: ["OrbitCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "AppsKitTests", dependencies: ["AppsKit", "OrbitCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ])
