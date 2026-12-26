// swift-tools-version: 6.0
// Loadvian (formerly the working title Simulator Resource Manager; D-111, D-115). Phase 01 read-only foundation, Phase 02 resource intelligence,
// Phase 03 storage intelligence (read-only), Phase 04 foreground daemon and exclusive leasing foundation,
// Phase 05 resource policy engine and build/workload coordinator, Phase 06 (M3) native macOS app,
// Phase 07 (M4-A) native MCP stdio server, Phase 08 (M4-C) menu bar and local notifications.
// No third-party dependencies by design (no installs without approval).
import PackageDescription

let package = Package(
    name: "SimulatorResourceManager",
    defaultLocalization: "en",
    platforms: [.macOS("26.0")],
    products: [
        // CLI and daemon names (D-115). The app executable stays `SRMApp`: on case-insensitive volumes a
        // `Loadvian` binary would collide with `loadvian` in the same build directory.
        .executable(name: "loadvian", targets: ["loadvian"]),
        // Phase 04 foreground daemon (never installed as a LaunchAgent in Phase 04).
        .executable(name: "loadviand", targets: ["loadviand"]),
        // Phase 06 (M3): native SwiftUI app; bundled into an .app by scripts/build-app.sh.
        .executable(name: "SRMApp", targets: ["SRMApp"]),
        .library(name: "SRMCore", targets: ["SRMCore"]),
        .library(name: "SimulatorKit", targets: ["SimulatorKit"]),
        .library(name: "ResourceKit", targets: ["ResourceKit"]),
        .library(name: "HostIntelKit", targets: ["HostIntelKit"]),
        .library(name: "ProviderKit", targets: ["ProviderKit"]),
        .library(name: "StorageKit", targets: ["StorageKit"]),
        .library(name: "LeaseKit", targets: ["LeaseKit"]),
        .library(name: "StateStore", targets: ["StateStore"]),
        .library(name: "IPCKit", targets: ["IPCKit"]),
        .library(name: "PolicyKit", targets: ["PolicyKit"]),
        .library(name: "SRMDaemon", targets: ["SRMDaemon"]),
        .library(name: "AdvisorKit", targets: ["AdvisorKit"]),
    ],
    targets: [
        .target(name: "SRMCore"),
        .target(name: "SimulatorKit", dependencies: ["SRMCore"]),
        .target(name: "ResourceKit", dependencies: ["SRMCore"]),
        .target(name: "HostIntelKit", dependencies: ["SRMCore"]),
        .target(name: "ProviderKit", dependencies: ["SRMCore"]),
        // Phase 03: read-only storage intelligence and non-executable cleanup planning.
        .target(name: "StorageKit", dependencies: ["SRMCore"],
                // Development builds only: test homes, the DerivedData Trash mover and the test seams of the remover (D-290).
                swiftSettings: [.define("LOADVIAN_CLEANUP_DEVELOPMENT", .when(configuration: .debug))]),
        // Phase 04: pure lease model and rules (no I/O).
        .target(name: "LeaseKit"),
        // Phase 04: native SQLite (Darwin SQLite3 module, no package dependency).
        .target(name: "StateStore", dependencies: ["LeaseKit"]),
        // Phase 05: pure, deterministic admission policy (no I/O, no clock).
        .target(name: "PolicyKit"),
        // M11: pure, deterministic resource recommendations over already collected facts (no I/O, no clock).
        .target(name: "AdvisorKit", dependencies: ["SRMCore", "HostIntelKit", "PolicyKit", "ProviderKit", "StorageKit"]),
        // Phase 04: Unix socket transport, framing and protocol types.
        .target(name: "IPCKit", dependencies: ["SRMCore", "LeaseKit", "PolicyKit"]),
        // M8-F.2A: StorageKit for validating AI history snapshots (pure models; no scanning in the daemon).
        .target(name: "SRMDaemon", dependencies: ["SRMCore", "LeaseKit", "StateStore", "IPCKit", "PolicyKit", "StorageKit"]),
        .target(name: "SRMCLI",
                dependencies: ["SRMCore", "SimulatorKit", "ResourceKit", "HostIntelKit", "ProviderKit", "StorageKit",
                               "IPCKit", "LeaseKit", "PolicyKit", "StateStore", "AdvisorKit"],
                // Development builds only: cleanup in a marked test home (D-243, D-290). Release builds follow
                // `CleanupReleaseGate` alone.
                swiftSettings: [.define("LOADVIAN_CLEANUP_DEVELOPMENT", .when(configuration: .debug))]),
        // Phase 07 (M4-A): MCP stdio server over the CLI and the daemon protocol (no dependencies).
        .target(name: "SRMMCP", dependencies: ["SRMCLI", "SRMCore", "StorageKit", "IPCKit", "LeaseKit", "PolicyKit"]),
        .executableTarget(name: "loadvian", dependencies: ["SRMCLI", "SRMMCP"]),
        // Phase 06: UI-independent app logic (IPC client, observation, insights, launcher). Testable.
        .target(name: "SRMAppCore",
                dependencies: ["SRMCore", "IPCKit", "LeaseKit", "PolicyKit", "ResourceKit", "HostIntelKit",
                               "SimulatorKit", "StorageKit", "ProviderKit", "SRMCLI", "AdvisorKit"]),
        .executableTarget(name: "SRMApp",
                          dependencies: ["SRMAppCore", "SRMMCP", "SRMCore", "IPCKit", "LeaseKit", "PolicyKit", "ResourceKit",
                                         "HostIntelKit", "SimulatorKit", "StorageKit", "ProviderKit", "SRMCLI", "AdvisorKit"],
                          resources: [.process("Resources")]),
        .executableTarget(name: "loadviand",
                          dependencies: ["SRMDaemon", "SRMCore", "LeaseKit", "StateStore", "IPCKit", "SimulatorKit",
                                         "ResourceKit", "StorageKit", "PolicyKit"]),
        .testTarget(name: "SRMCoreTests", dependencies: ["SRMCore"]),
        .testTarget(
            name: "SimulatorKitTests",
            dependencies: ["SimulatorKit", "SRMCore"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(name: "ResourceKitTests", dependencies: ["ResourceKit", "SRMCore"]),
        .testTarget(name: "HostIntelKitTests", dependencies: ["HostIntelKit", "SRMCore"]),
        .testTarget(name: "ProviderKitTests", dependencies: ["ProviderKit", "SRMCore"]),
        .testTarget(name: "StorageKitTests", dependencies: ["StorageKit", "SRMCore"],
                    swiftSettings: [.define("LOADVIAN_CLEANUP_DEVELOPMENT", .when(configuration: .debug))]),
        .testTarget(name: "LeaseKitTests", dependencies: ["LeaseKit"]),
        .testTarget(name: "AdvisorKitTests", dependencies: ["AdvisorKit", "SRMCore", "HostIntelKit", "PolicyKit", "ProviderKit", "StorageKit"]),
        .testTarget(name: "PolicyKitTests", dependencies: ["PolicyKit"]),
        .testTarget(name: "StateStoreTests", dependencies: ["StateStore", "LeaseKit"],
                    resources: [.copy("Fixtures")]),
        .testTarget(name: "IPCKitTests", dependencies: ["IPCKit", "LeaseKit", "SRMCore"]),
        // Multi-process tests spawn the built `loadviand` and `loadvian` executables (test-owned subprocesses only).
        .testTarget(name: "SRMDaemonTests",
                    dependencies: ["SRMDaemon", "StateStore", "IPCKit", "LeaseKit", "SRMCore", "PolicyKit", "StorageKit", "loadviand", "loadvian"]),
        .testTarget(name: "SRMCLITests",
                    dependencies: ["SRMCLI", "SRMCore", "SimulatorKit", "ResourceKit", "HostIntelKit", "ProviderKit",
                                   "StorageKit", "IPCKit", "LeaseKit", "PolicyKit", "StateStore", "SRMDaemon", "AdvisorKit"],
                    swiftSettings: [.define("LOADVIAN_CLEANUP_DEVELOPMENT", .when(configuration: .debug))]),
        .testTarget(name: "SRMMCPTests",
                    dependencies: ["SRMMCP", "SRMCLI", "SRMDaemon", "StorageKit", "IPCKit", "LeaseKit", "PolicyKit", "SRMCore", "loadviand", "loadvian"]),
        .testTarget(name: "SRMAppCoreTests",
                    dependencies: ["SRMAppCore", "SRMCLI", "AdvisorKit", "ProviderKit", "SRMDaemon", "HostIntelKit", "IPCKit", "LeaseKit", "PolicyKit", "SRMCore"],
                    swiftSettings: [.define("LOADVIAN_CLEANUP_DEVELOPMENT", .when(configuration: .debug))]),
    ],
    swiftLanguageModes: [.v6]
)
