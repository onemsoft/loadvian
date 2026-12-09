// swift-tools-version: 6.0
// Simulator Resource Manager (working name). Phase 01 read-only foundation, Phase 02 resource intelligence,
// Phase 03 storage intelligence (read-only).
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
        .library(name: "HostIntelKit", targets: ["HostIntelKit"]),
        .library(name: "ProviderKit", targets: ["ProviderKit"]),
        .library(name: "StorageKit", targets: ["StorageKit"]),
    ],
    targets: [
        .target(name: "SRMCore"),
        .target(name: "SimulatorKit", dependencies: ["SRMCore"]),
        .target(name: "ResourceKit", dependencies: ["SRMCore"]),
        .target(name: "HostIntelKit", dependencies: ["SRMCore"]),
        .target(name: "ProviderKit", dependencies: ["SRMCore"]),
        // Phase 03: read-only storage intelligence and non-executable cleanup planning.
        .target(name: "StorageKit", dependencies: ["SRMCore"]),
        .target(name: "SRMCLI",
                dependencies: ["SRMCore", "SimulatorKit", "ResourceKit", "HostIntelKit", "ProviderKit", "StorageKit"]),
        .executableTarget(name: "srm", dependencies: ["SRMCLI"]),
        .testTarget(name: "SRMCoreTests", dependencies: ["SRMCore"]),
        .testTarget(
            name: "SimulatorKitTests",
            dependencies: ["SimulatorKit", "SRMCore"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(name: "ResourceKitTests", dependencies: ["ResourceKit", "SRMCore"]),
        .testTarget(name: "HostIntelKitTests", dependencies: ["HostIntelKit", "SRMCore"]),
        .testTarget(name: "ProviderKitTests", dependencies: ["ProviderKit", "SRMCore"]),
        .testTarget(name: "StorageKitTests", dependencies: ["StorageKit", "SRMCore"]),
        .testTarget(name: "SRMCLITests",
                    dependencies: ["SRMCLI", "SRMCore", "SimulatorKit", "ResourceKit", "HostIntelKit", "ProviderKit",
                                   "StorageKit"]),
    ],
    swiftLanguageModes: [.v6]
)
