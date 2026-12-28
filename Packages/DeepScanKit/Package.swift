// swift-tools-version: 6.2
import PackageDescription

let settings: [SwiftSetting] = [.swiftLanguageMode(.v5)]
let core: Target.Dependency = .product(name: "OrbitCore", package: "OrbitCore"), sweep: Target.Dependency = .product(name: "SweepCore", package: "SweepCore")

let package = Package(
    name: "DeepScanKit", platforms: [.macOS(.v26)],
    products: [.library(name: "DeepScanKit", targets: ["DeepScanKit"])],
    dependencies: [.package(path: "../OrbitCore"), .package(path: "../SweepCore")],
    targets: [
        .target(name: "DeepScanKit", dependencies: [core, sweep], swiftSettings: settings),
        .testTarget(name: "DeepScanKitTests", dependencies: ["DeepScanKit", core, sweep], swiftSettings: settings),
    ])
