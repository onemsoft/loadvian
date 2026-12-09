// swift-tools-version: 6.0
// Simulator Resource Manager (working name). Phase 01: read-only foundation.
// No third-party dependencies by design (no installs without approval).
import PackageDescription

let package = Package(
    name: "SimulatorResourceManager",
    platforms: [.macOS("26.0")],
    products: [
        // Temporary developer CLI name; replaceable once branding is decided (Q-001).
        .executable(name: "srm", targets: ["srm"]),
        .library(name: "SRMCore", targets: ["SRMCore"]),
        .library(name: "SimulatorKit", targets: ["SimulatorKit"]),
        .library(name: "ResourceKit", targets: ["ResourceKit"]),
    ],
    targets: [
        .target(name: "SRMCore"),
        .target(name: "SimulatorKit", dependencies: ["SRMCore"]),
        .target(name: "ResourceKit", dependencies: ["SRMCore"]),
        .target(name: "SRMCLI", dependencies: ["SRMCore", "SimulatorKit", "ResourceKit"]),
        .executableTarget(name: "srm", dependencies: ["SRMCLI"]),
        .testTarget(name: "SRMCoreTests", dependencies: ["SRMCore"]),
        .testTarget(
            name: "SimulatorKitTests",
            dependencies: ["SimulatorKit", "SRMCore"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(name: "ResourceKitTests", dependencies: ["ResourceKit", "SRMCore"]),
        .testTarget(name: "SRMCLITests", dependencies: ["SRMCLI", "SRMCore", "SimulatorKit", "ResourceKit"]),
    ],
    swiftLanguageModes: [.v6]
)
