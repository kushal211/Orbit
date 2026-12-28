// swift-tools-version:6.2
import PackageDescription

let settings: [SwiftSetting] = [.swiftLanguageMode(.v5)]
let core: Target.Dependency = .product(name: "OrbitCore", package: "OrbitCore")

let package = Package(
    name: "MenuUI", platforms: [.macOS(.v26)],
    products: [
        .library(name: "MenuUI", targets: ["MenuUI"]),
        .executable(name: "MenuShots", targets: ["MenuShots"]),
    ],
    dependencies: [.package(path: "../OrbitCore")],
    targets: [
        .target(name: "MenuUI", dependencies: [core], swiftSettings: settings),
        // Sample data for screenshots and tests only. The app never links this.
        .target(name: "MenuFixtures", dependencies: [core, "MenuUI"], swiftSettings: settings),
        .executableTarget(name: "MenuShots", dependencies: [core, "MenuUI", "MenuFixtures"], swiftSettings: settings),
        .testTarget(name: "MenuUITests", dependencies: [core, "MenuUI", "MenuFixtures"], swiftSettings: settings),
    ])
