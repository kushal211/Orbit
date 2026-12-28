// swift-tools-version:6.2
import PackageDescription

let settings: [SwiftSetting] = [.swiftLanguageMode(.v5)]
func local(_ n: String) -> Target.Dependency { .product(name: n, package: n) }

let package = Package(
    name: "App", platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Orbit", targets: ["Orbit"]), .executable(name: "OrbitMenu", targets: ["OrbitMenu"]),
        .executable(name: "OrbitSelfTest", targets: ["OrbitSelfTest"]),
    ],
    dependencies: ["OrbitCore", "CleanupKit", "AppsKit", "MonitorKit", "GuardKit", "SweepCore", "DeepScanKit", "BackupKit", "OrbitUI", "MenuUI"].map { .package(path: "../Packages/\($0)") },
    targets: [
        // Shared by both apps: links between them, single instance.
        .target(name: "OrbitLink", dependencies: [local("OrbitCore")], swiftSettings: settings),
        // Connects the engines to the interface, and holds the Assistant.
        .target(name: "OrbitWiring", dependencies: ["OrbitLink"] + ["OrbitCore", "CleanupKit", "AppsKit", "MonitorKit", "GuardKit", "DeepScanKit", "BackupKit", "OrbitUI", "MenuUI"].map(local), swiftSettings: settings),
        .executableTarget(name: "Orbit", dependencies: ["OrbitWiring", "OrbitLink", local("OrbitCore"), local("OrbitUI")], swiftSettings: settings),
        .executableTarget(name: "OrbitMenu", dependencies: ["OrbitLink", local("OrbitCore"), local("MenuUI"), local("MonitorKit"), local("DeepScanKit")], swiftSettings: settings),
        .executableTarget(name: "OrbitSelfTest", dependencies: ["OrbitWiring", local("OrbitCore"), local("OrbitUI"), local("AppsKit"), local("GuardKit"), local("MonitorKit"), local("BackupKit")], swiftSettings: settings),
        .testTarget(name: "OrbitWiringTests", dependencies: ["OrbitWiring", "OrbitLink", local("OrbitCore"), local("OrbitUI"), local("MenuUI")], swiftSettings: settings),
    ])
