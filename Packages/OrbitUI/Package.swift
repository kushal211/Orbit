// swift-tools-version: 6.2
import PackageDescription

let settings: [SwiftSetting] = [.swiftLanguageMode(.v5)]
let core: Target.Dependency = .product(name: "OrbitCore", package: "OrbitCore")

let package = Package(
    name: "OrbitUI", platforms: [.macOS(.v26)],
    products: [.library(name: "OrbitUI", targets: ["OrbitUI"]), .executable(name: "OrbitShots", targets: ["OrbitShots"])],
    dependencies: [.package(path: "../OrbitCore")],
    targets: [
        .target(name: "OrbitUI", dependencies: [core], swiftSettings: settings),
        .executableTarget(name: "OrbitShots", dependencies: ["OrbitUI", core], swiftSettings: settings),
        .testTarget(name: "OrbitUITests", dependencies: ["OrbitUI", core], swiftSettings: settings),
    ])
