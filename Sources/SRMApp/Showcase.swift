import AppKit
import Foundation
import HostIntelKit
import IPCKit
import LeaseKit
import PolicyKit
import ProviderKit
import SRMAppCore
import SRMCLI
import SRMCore
import StorageKit
import SwiftUI

/// M13: design review of the real views with synthetic data, in development builds only (`LOADVIAN_SHOWCASE=<folder>`).
/// Nothing observes or changes this Mac: every loop, daemon call, subprocess and scan is off, and the window says so.
/// One traversal runs over the synthetic AI folders that the showcase itself writes into `<folder>`.
enum Showcase {
    #if DEBUG
    static let folder = ProcessInfo.processInfo.environment["LOADVIAN_SHOWCASE"].flatMap { $0.hasPrefix("/") ? $0 : nil }
    static var isActive: Bool { folder != nil }
    #else
    static let isActive = false
    #endif
}

#if DEBUG
enum ShowcaseScene: String {
    /// A build runs, memory pressure is raised, work waits.
    case busy
    /// Everything normal.
    case calm
    /// Normal, and nothing runs: Smart Optimize has something to propose.
    case idle
    /// No service, no simulators, nothing scanned.
    case empty
}

struct ShowcaseData: Sendable {
    var environment: HostEnvironment
    var history: [HostReading] = []
    var volume: VolumeReading?
    var attribution: AttributionScan?
    var connection: DaemonConnectionState
    var status: DaemonStatusResult?
    var pool: PoolListResult?
    var sessions: [SessionRecord] = []
    var leases: [LeaseRecord] = []
    var policy: PolicyStatusResult?
    var workloads: WorkloadsListResult?
    var production: ProductionStatusResult?
    var approvals: [ApprovalRecord] = []
    var simulators: SimulatorInventory?
    var provider: ProviderStatus?
    var storage: StorageInventory?
    var deviceStorage: DeviceStorageCache?
    var presence: AppPresenceSnapshot?
    var apps: [SimulatorAppInventory] = []
    var optimization: [String: OptimizationStatus] = [:]
    var ai: AIWorkspaceScanResult?
    var aiHistory: AIWorkspaceHistoryState?
}

enum ShowcaseFactory {
    static let gib: UInt64 = 1_073_741_824
    static let mib: UInt64 = 1_048_576
    /// M19: synthetic folders, open apps and growth.
    @MainActor static func m19(_ model: AppModel) {
        let now = Date()
        func ago(_ d: Double) -> Date { now.addingTimeInterval(-d * 86_400) }
        let w = NSHomeDirectory() + "/Work"
        var r = DiscoveryReport(folders: [w], collectedAt: now)
        func dep(_ p: String, _ n: String, _ b: UInt64, _ c: DiscoveryClass, _ why: [DiscoveryReason], shared: Int = 0) -> DependencyFolder {
            DependencyFolder(path: w + "/" + p + "/" + n, name: n, allocatedBytes: b, ownBytes: b, sharedFiles: shared, files: 20_000, complete: true, assessment: c, reasons: why)
        }
        r.projects = [
            ProjectFinding(path: w + "/demo-shop", markers: ["package.json"], use: .inactive, lastSourceChange: ago(140), lastGitActivity: ago(138),
                           dependencies: [dep("demo-shop", "node_modules", 1_340_000_000, .regenerable, [.lockFile, .notTracked, .projectInactive])]),
            ProjectFinding(path: w + "/demo-api", markers: ["composer.json"], use: .active, lastSourceChange: ago(1), lastGitActivity: ago(1),
                           dependencies: [dep("demo-api", "vendor", 214_000_000, .protected, [.lockFile, .notTracked, .projectActive])]),
            ProjectFinding(path: w + "/demo-model", markers: ["pyproject.toml"], use: .inactive, lastSourceChange: ago(75), lastGitActivity: ago(74),
                           dependencies: [dep("demo-model", ".venv", 890_000_000, .review, [.noLockFile, .notTracked, .projectInactive], shared: 4_120)]),
        ]
        func file(_ p: String, _ b: UInt64, _ days: Double, _ c: DiscoveryClass, _ why: DiscoveryReason) -> FileFinding {
            FileFinding(path: w + "/" + p, logicalBytes: b, allocatedBytes: b, modified: ago(days), lastUsed: ago(days - 3), assessment: c, reasons: [why])
        }
        r.largeFiles = [file("releases/DemoShop-2.4.dmg", 1_120_000_000, 210, .review, .oldPackage), file("media/launch-film.mov", 2_800_000_000, 320, .protected, .personalContent),
                        file("exports/customers.sql", 640_000_000, 95, .protected, .backup)]
        r.duplicates = [DuplicateGroup(fileBytes: 410_000_000, paths: [w + "/demo-model/weights.bin", w + "/old/weights copy.bin"], reclaimableUpperBytes: 410_000_000)]
        (r.comparedFiles, r.entries) = (2, 148_000)
        model.discovery.folders = [w]
        model.discovery.result = .init(report: r, orphanedBuildData: [OrphanedBuildData(directory: "DemoOld-ffffffffffffffffffffffffffff", assessment: .review, reasons: [.workspaceGone])])
        func app(_ pid: Int32, _ n: String, _ b: UInt64, _ why: QuitRefusal? = nil) -> OpenAppsModel.Row {
            .init(id: pid, name: n, assessment: QuitAssessment(identity: .init(pid: pid, startMicroseconds: 1), refusal: why, memoryBytes: b))
        }
        model.openApps.rows = [app(1, "Demo Browser", 2_600 * mib), app(2, "Xcode", 2_100 * mib, .developerTool), app(3, "Demo Assistant", 900 * mib, .aiTool), app(4, "Demo Music", 480 * mib)]
        model.storageGrowth = StorageGrowth(points: [.init(at: ago(21), bytes: ["packageCaches": 0, "package-cache": 7_100_000_000]), .init(at: now, bytes: ["package-cache": 9_150_000_000])])
    }

    static func udid(_ n: Int) -> String { "DE000000-0000-4000-8000-" + String(format: "%012d", n) }
    static let ios26 = "com.apple.CoreSimulator.SimRuntime.iOS-26-5"
    static let ios27 = "com.apple.CoreSimulator.SimRuntime.iOS-27-2"
    static let ios18 = "com.apple.CoreSimulator.SimRuntime.iOS-18-6"

    static func measured<V>(_ v: V, _ unit: String = "") -> Measured<V> { .valid(v, unit: unit, source: "showcase") }

    static func decode<T: Decodable>(_ type: T.Type, _ object: Any) -> T {
        do { return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: object)) } catch {
            fatalError("showcase \(T.self): \(error)")
        }
    }

    static func json(_ v: Any?, _ unit: String = "bytes") -> [String: Any] {
        guard let v else { return ["unit": unit, "source": "showcase", "validity": "unavailable", "derivation": "raw"] }
        return ["value": v, "unit": unit, "source": "showcase", "validity": "valid", "derivation": "raw"]
    }

    static func make(_ scene: ShowcaseScene, now: Date) async -> ShowcaseData {
        let env = HostEnvironment(
            architecture: measured("arm64"), modelIdentifier: measured("Mac16,1"), osProductVersion: measured("27.3"),
            osBuildVersion: measured("26D100"), physicalMemoryBytes: measured(16 * gib),
            cpu: CPUConfiguration(logicalCores: measured(10), physicalCores: measured(10), performanceCores: measured(4),
                                  efficiencyCores: measured(6)),
            runningTranslated: measured(false), collectedAt: MeasurementTimestamp(wallClock: now, monotonicNanoseconds: 1))
        var d = ShowcaseData(environment: env, connection: .notRunning(retryInSeconds: 30))
        d.history = history(scene, now)
        d.volume = VolumeReading(collectedAt: now, totalBytes: 494_384_795_648, availableBytes: 71_000_000_000,
                                 importantUsageBytes: 94_200_000_000)
        guard scene != .empty else { return d }
        coordination(&d, scene, now)
        inventory(&d, now)
        d.attribution = attribution(now)
        await ai(&d, now)
        return d
    }

    static func history(_ scene: ShowcaseScene, _ now: Date) -> [HostReading] {
        (0..<300).map { i in
            let x = Double(i) / 299
            let wave = sin(Double(i) / 11) * 0.5 + sin(Double(i) / 4.3) * 0.25
            let load = scene == .busy ? 1 / (1 + exp(-(x - 0.62) * 22)) : 0
            let app = 6.3 + wave * 0.18 + load * 2.6, wired = 2.1 + load * 0.15, compressed = 1.15 + load * 1.9 + wave * 0.05
            let cached = 3.9 - load * 2.6 - wave * 0.1
            func b(_ g: Double) -> UInt64 { UInt64(g * Double(gib)) }
            let m = MemoryComposition(physicalBytes: 16 * gib, appBytes: b(app), wiredBytes: b(wired), compressedBytes: b(compressed),
                                      cachedFilesBytes: b(cached), freeBytes: b(max(0.2, 16 - app - wired - compressed - cached)))
            let pressure: MemoryPressureState = load > 0.55 ? .warning : .normal
            return HostReading(collectedAt: now.addingTimeInterval(Double(i - 299) * 2), pressure: pressure, memory: m,
                               swapTotalBytes: 4 * gib, swapUsedBytes: b(1.1 + load * 1.3), swapInBytesPerSecond: load * 1.1e6 * (1 + wave),
                               swapOutBytesPerSecond: load > 0.4 ? max(0, load * 4.6e6 * (1 + wave)) : 0,
                               cpuUserPercent: 14 + wave * 7 + load * 47, cpuSystemPercent: 6 + wave * 2 + load * 13,
                               loadAverage1m: 2.4 + load * 6)
        }
    }

    static func coordination(_ d: inout ShowcaseData, _ scene: ShowcaseScene, _ now: Date) {
        let hello = HelloResult(protocolVersion: IPCProtocol.maximumSupportedVersion, minimumSupportedVersion: IPCProtocol.minimumSupportedVersion,
                                maximumSupportedVersion: IPCProtocol.maximumSupportedVersion, daemonVersion: SRMIdentity.version, namespaceKind: .default,
                                instanceId: "showcase", maxRequestFrameBytes: 65_536, maxResponseFrameBytes: 1_048_576)
        d.connection = .connected(NegotiatedProtocol(hello: hello, requestVersion: IPCProtocol.maximumSupportedVersion), mode: .normal)
        d.status = DaemonStatusResult(
            daemonVersion: SRMIdentity.version, protocolVersion: IPCProtocol.maximumSupportedVersion, instanceId: "showcase",
            startedAt: now.addingTimeInterval(-19_400), uptimeSeconds: 19_400, namespaceKind: .default, namespaceId: "showcase", epoch: 12,
            mode: .normal, recoveryReason: nil, recoveryDetail: nil, restart: nil, store: nil,
            connections: ConnectionStatistics(active: 4, maximum: 32, accepted: 118), activeSessions: 3,
            process: DaemonProcessMetrics(pid: 4_242, physFootprintBytes: 9_600_000, residentBytes: 15_000_000, userCPUSeconds: 21,
                                          systemCPUSeconds: 9, threadCount: 6),
            clock: ClockStatus(wallClock: now, monotonicNanoseconds: 1, wallClockAdjustments: 0, sleepIntervalsDetected: 0),
            limits: IPCLimits(), timing: LeaseTiming())
        func device(_ n: Int, _ name: String, _ a: DeviceAvailability, lease: String? = nil) -> PoolDeviceView {
            let m = ManagedDevice(id: udid(n), name: name, pool: "default", ownership: .userEnrolled, runtime: ios26, fenceGeneration: 7,
                                  availability: a, availabilityReason: .leaseGranted, availabilitySince: now.addingTimeInterval(-900),
                                  enrolledAt: now.addingTimeInterval(-864_000))
            return PoolDeviceView(device: m, effectiveAvailability: a, effectiveReason: .leaseGranted, activeLeaseId: lease)
        }
        let devices = [device(1, "iPhone 17 Pro", .leased, lease: "lse_9f2c41"), device(2, "iPhone 17 Pro CI", .available)]
        d.pool = PoolListResult(namespaceKind: .default, mode: .normal,
                                pools: [PoolRecord(name: "default", deviceCount: 2, availableCount: 1, waitingCount: 0)], devices: devices,
                                observedUnmanaged: ObservedDevicesView(status: .fresh, observedAt: now, ageSeconds: 3, devices: [], reason: nil))
        func session(_ id: String, _ kind: String, _ label: String, _ minutes: Double) -> SessionRecord {
            SessionRecord(id: id, clientId: "client-" + id, instanceId: "showcase", label: label, clientKind: kind, boundToConnection: true,
                          state: .active, endReason: nil, createdAt: now.addingTimeInterval(-minutes * 60), lastSeenAt: now.addingTimeInterval(-4),
                          endedAt: nil, idleTimeoutMilliseconds: 900_000, peerPID: 5_100)
        }
        d.sessions = [session("ses_claude", "mcp", "claude-code", 42), session("ses_codex", "mcp", "codex", 17),
                      session("ses_cli", "cli", "terminal", 6)]
        d.leases = [LeaseRecord(id: "lse_9f2c41", deviceId: udid(1), sessionId: "ses_claude", project: "Demo Shop", epoch: 12, fence: 7,
                                state: .active, endReason: nil, createdAt: now.addingTimeInterval(-1_320), expiresAt: now.addingTimeInterval(1_080),
                                renewedAt: now.addingTimeInterval(-120), endedAt: nil, ttlMilliseconds: 1_800_000, renewCount: 3)]
        let busy = scene == .busy
        let signals = HostSignals(pressure: busy ? .warning : .normal, swapOutBytesPerSecond: busy ? 4.4e6 : 0, cpuBusyPercent: busy ? 81 : 22,
                                  diskAvailableBytes: 94_200_000_000, swapUsedBytes: 2 * gib)
        let allowed = PolicyEvaluation(decision: .allow, reasons: [PolicyReason(.admitted, blocking: false)], signals: signals, observationAgeMilliseconds: 900)
        let waiting = PolicyEvaluation(decision: .wait, reasons: [PolicyReason(.memoryPressureWarning), PolicyReason(.heavySlotsFull, ["limit": "1"])],
                                       retryAfterMilliseconds: 20_000, signals: signals, observationAgeMilliseconds: 900, constrained: true)
        func work(_ id: String, _ session: String, _ c: WorkloadCategory, _ project: String, _ label: String, _ s: WorkloadState,
                  _ e: PolicyEvaluation, _ minutes: Double, queue: Int? = nil, reason: PolicyReasonCode? = nil) -> WorkloadRecord {
            let at = now.addingTimeInterval(-minutes * 60)
            return WorkloadRecord(id: id, sessionId: session, requestId: "req-" + id, category: c, projectId: project, buildIdentity: nil, leaseId: nil,
                                  deviceId: nil, label: label, state: s, endReason: reason, lastEvaluation: e, evaluationCount: queue == nil ? 1 : 9,
                                  createdAt: at, admittedAt: s == .queued ? nil : at.addingTimeInterval(2), startedAt: s == .queued ? nil : at.addingTimeInterval(4),
                                  endedAt: s.isTerminal ? at.addingTimeInterval(74) : nil, queuePosition: queue)
        }
        var list = [work("wrk_b81", "ses_claude", .build, "Demo Shop", "Debug build", .running, allowed, 3.2)]
        if busy {
            list += [work("wrk_c02", "ses_codex", .test, "Demo Notes", "Unit tests", .queued, waiting, 1.7, queue: 1),
                     work("wrk_c07", "ses_cli", .build, "Demo Game", "Release build", .queued, waiting, 0.6, queue: 2)]
        }
        list += [work("wrk_a70", "ses_claude", .test, "Demo Shop", "UI tests", .completed, allowed, 26, reason: .workloadCompleted),
                 work("wrk_a64", "ses_codex", .build, "Demo Notes", "Debug build", .completed, allowed, 41, reason: .workloadCompleted),
                 work("wrk_a51", "ses_cli", .build, "Demo Game", "Release build", .failed, allowed, 58, reason: .workloadFailed)]
        d.workloads = WorkloadsListResult(workloads: scene == .idle ? [] : list, queueLength: busy ? 2 : 0)
        d.policy = PolicyStatusResult(namespaceKind: .default, health: .normal, mutationsEnabled: true,
                                      observation: PolicyObservation(status: .fresh, signals: signals, ageMilliseconds: 900), constrained: busy,
                                      reserved: scene == .idle ? [:] : ["build": 1], queueLength: busy ? 2 : 0, lastHeavyAdmissionAgoMilliseconds: 192_000,
                                      configuration: .standard, limits: .standard)
        d.approvals = [ApprovalRecord(id: "apr_31c", operation: .bootDevice, target: udid(2), scope: ApprovalScope(), state: .pending,
                                      requestedBySession: "ses_codex", requesterKind: "mcp", createdAt: now.addingTimeInterval(-95),
                                      validityMilliseconds: 600_000),
                       ApprovalRecord(id: "apr_2e8", operation: .authorizeProject, target: "~/Developer/DemoShop", scope: ApprovalScope(schemes: ["DemoShop"]),
                                      state: .granted, requestedBySession: "ses_claude", requesterKind: "mcp", createdAt: now.addingTimeInterval(-5_400),
                                      decidedAt: now.addingTimeInterval(-5_360), expiresAt: now.addingTimeInterval(9_000), validityMilliseconds: 14_400_000,
                                      surface: .app)]
        d.production = ProductionStatusResult(
            namespaceKind: .default, activation: ProductionActivation(enabled: true, scopes: [.simulators, .workloads], changedAt: now.addingTimeInterval(-86_400)),
            pendingApprovals: 1, grantedApprovals: 1, bootedDeviceIdleAttribution: false, managedDevices: 2, runningExecutions: 1, orphanedExecutions: 0)
    }

    static func inventory(_ d: inout ShowcaseData, _ now: Date) {
        let t = MeasurementTimestamp(wallClock: now.addingTimeInterval(-8), monotonicNanoseconds: 1)
        func runtime(_ id: String, _ v: String, _ build: String, _ a: AvailabilityState = .available) -> SimulatorRuntime {
            SimulatorRuntime(identifier: id, name: "iOS " + v, platform: "iOS", version: v, buildVersion: build, availability: a, isInternal: false)
        }
        let type = "com.apple.CoreSimulator.SimDeviceType."
        let types = [("iPhone-17-Pro", "iPhone 17 Pro", "iPhone"), ("iPhone-17e", "iPhone 17e", "iPhone"), ("iPhone-Air", "iPhone Air", "iPhone"),
                     ("iPhone-16", "iPhone 16", "iPhone"), ("iPad-Pro-11-inch-M5", "iPad Pro 11-inch (M5)", "iPad"), ("iPad-mini-A17", "iPad mini (A17 Pro)", "iPad")]
            .map { SimulatorDeviceType(identifier: type + $0.0, name: $0.1, productFamily: $0.2, minRuntimeVersion: nil, maxRuntimeVersion: nil) }
        let iso = ISO8601DateFormatter()
        func device(_ n: Int, _ name: String, _ t: String, _ rt: String, _ s: DeviceState, days: Double, _ a: AvailabilityState = .available) -> SimulatorDevice {
            SimulatorDevice(udid: udid(n), name: name, state: s, availability: a, runtimeIdentifier: rt, deviceTypeIdentifier: type + t,
                            lastUsedAt: iso.string(from: now.addingTimeInterval(-days * 86_400)), reportedDataSizeBytes: nil)
        }
        let gone = AvailabilityState.unavailable(reason: "runtime profile not found")
        let devices = [
            device(1, "iPhone 17 Pro", "iPhone-17-Pro", ios26, .booted, days: 0.1), device(2, "iPhone 17 Pro CI", "iPhone-17-Pro", ios26, .shutdown, days: 1.4),
            device(3, "iPad Pro 11-inch (M5)", "iPad-Pro-11-inch-M5", ios27, .booted, days: 0.2), device(4, "iPhone 17e", "iPhone-17e", ios27, .shutdown, days: 6),
            device(5, "iPhone Air", "iPhone-Air", ios27, .shutdown, days: 38), device(6, "iPad mini (A17 Pro)", "iPad-mini-A17", ios27, .shutdown, days: 71),
            device(7, "iPhone 16", "iPhone-16", ios18, .shutdown, days: 164, gone)]
        let inv = SimulatorInventory(runtimes: [runtime(ios27, "27.2", "24C100"), runtime(ios26, "26.5", "23F73")], deviceTypes: types, devices: devices,
                                     issues: [], isPartial: false, source: "showcase", collectedAt: t)
        d.simulators = inv
        func image(_ id: String, _ rt: String, _ v: String, _ b: String, _ gb: Double) -> RuntimeImage {
            RuntimeImage(imageID: id, runtimeIdentifier: rt, version: v, build: b, platformIdentifier: "com.apple.platform.iphonesimulator", state: "Ready",
                         kind: "Disk Image", reportedBytes: measured(UInt64(gb * 1e9), "bytes"), deletable: true, mounted: true, lastUsedAt: nil)
        }
        let runtimes = RuntimeDependencyResolver.resolve(inventory: inv, images: [image("IMG-27", ios27, "27.2", "24C100", 8.4), image("IMG-26", ios26, "26.5", "23F73", 7.9)])
        let scanned = now.addingTimeInterval(-5_400)
        var s = DemoStorageFixture.inventory(at: scanned)
        s.runtimes = runtimes
        func bytes(_ v: Int64) -> Measured<Int64> { measured(v, "bytes") }
        s.volume = StorageVolumeFactory.make(total: 494_384_795_648, available: 71_000_000_000, important: 94_200_000_000, at: t)
        d.storage = s
        var records: [String: DeviceStorageRecord] = [:]
        for (n, gb) in [(1, 6.8), (2, 3.1), (3, 5.2), (4, 2.7), (5, 4.4), (6, 2.1)] as [(Int, Double)] {
            let b = UInt64(gb * 1e9)
            records[udid(n)] = DeviceStorageRecord(allocatedBytes: b, logicalBytes: b + b / 12, privateBytes: b - b / 9, complete: true, incompleteReasons: [],
                                                   measuredAt: scanned)
        }
        records[udid(7)] = DeviceStorageRecord(allocatedBytes: nil, logicalBytes: nil, privateBytes: nil, complete: false, incompleteReasons: ["duration_budget"],
                                               measuredAt: scanned)
        d.deviceStorage = DeviceStorageCache(lastRunAt: scanned, devices: records, stopReason: nil)
        d.presence = AppPresenceSnapshot(probedAt: now, devices: [udid(1): .apps(3), udid(2): .apps(1), udid(3): .apps(2), udid(4): .none(.emptyBundleDirectory),
                                                                  udid(5): .apps(1), udid(6): .none(.emptyBundleDirectory), udid(7): .unknown("layout")],
                                         census: DeviceSetCensus(previewDevices: 2, testDevices: 1))
        func app(_ n: Int, _ name: String, _ id: String, _ v: String, _ bundle: Double, _ data: Double, _ kind: InstalledAppKind = .application) -> InstalledApp {
            InstalledApp(bundleContainer: "0000000\(n)-0000-4000-8000-000000000000", bundleIdentifier: id, displayName: name, version: v, build: "\(100 + n)",
                         kind: kind, iconFile: nil, reportedBundleBytes: UInt64(bundle * 1e6),
                         bundleSize: .measured(allocated: UInt64(bundle * 1e6), logical: UInt64(bundle * 1e6)),
                         dataSize: .measured(allocated: UInt64(data * 1e6), logical: UInt64(data * 1e6)), dataContainers: ["c\(n)"], problems: [])
        }
        d.apps = [SimulatorAppInventory(udid: udid(1), collectedAt: now, presence: .apps(3), apps: [
            app(1, "Demo Shop", "com.example.demoshop", "3.2", 148, 412), app(2, "Demo Notes", "com.example.demonotes", "1.8", 62, 38),
            app(3, "DemoShopUITests-Runner", "com.example.demoshop.uitests.xctrunner", "1.0", 21, 4, .testRunner)])]
        d.provider = decode(ProviderStatus.self, [
            "providerID": "simslim", "displayName": "SimSlim", "availability": "available", "executable": "/opt/homebrew/bin/simslim", "version": "0.4.1",
            "testedVersionRange": "0.4.1", "compatibility": "tested", "readOnly": false, "capabilities": [], "errors": [], "notes": []])
        func status(_ n: Int, _ name: String, _ rt: String, _ state: String, verified: Bool, refusal: String?, _ extra: [String: Any] = [:]) -> OptimizationStatus {
            var o: [String: Any] = ["udid": udid(n), "name": name, "runtime": rt, "deviceFamily": name.hasPrefix("iPad") ? "iPad" : "iPhone",
                                    "runtimeVerified": verified, "bootState": n == 1 || n == 3 ? "Booted" : "Shutdown", "state": state, "affectedCategories": [],
                                    "restorable": false, "comparisonObstacles": []]
            if let refusal { o["refusal"] = refusal }
            o.merge(extra) { $1 }
            return decode(OptimizationStatus.self, o)
        }
        let at = now.timeIntervalSinceReferenceDate
        let memory: [String: Any] = ["systemBytes": [1_402_000_000, 1_398_000_000, 1_405_000_000], "appBytes": 212_000_000, "appProcessCounts": [1, 1, 1],
                                     "processCount": 164, "secondsSinceBoot": 2_880, "complete": true, "takenAt": at - 1_500]
        d.optimization = [
            udid(1): status(1, "iPhone 17 Pro", "iOS 26.5 (23F73)", "optimized", verified: true, refusal: nil,
                            ["profile": "balanced", "affectedCategories": ["analytics", "siri", "widgets"], "disabledServices": 41, "providerVersion": "0.4.1",
                             "restorable": true, "memory": memory,
                             "comparison": ["differenceBytes": 318_000_000, "uncertaintyBytes": 24_000_000, "percent": 18.5, "quality": "comparable", "caveats": []]]),
            udid(2): status(2, "iPhone 17 Pro CI", "iOS 26.5 (23F73)", "standard", verified: true, refusal: "not_booted"),
            udid(3): status(3, "iPad Pro 11-inch (M5)", "iOS 27.2 (24C100)", "standard", verified: false, refusal: "runtime_unsupported")]
    }

    static let tool = OptimizationToolIdentity(version: "0.4.1", executableSHA256: "showcase", catalogSHA256: "showcase")

    static var catalog: OptimizationCatalog {
        let names = ["widgets", "siri", "family", "health", "messaging", "telemetry", "search", "icloud", "store", "photos"]
        return OptimizationCatalog(tool: tool, categories: names.enumerated().map { i, n in
            decode(OptimizationCategory.self, ["id": n, "name": n, "description": "", "downside": "", "approxMemoryMB": 20 + i * 6,
                                               "labels": (0..<(3 + i)).map { "com.example.\(n).\($0)" }])
        })
    }

    static func preview(_ udid: String, _ profile: OptimizationProfile?, keeping: Set<String>) -> OptimizationPreview {
        let c = catalog, target = profile.map { $0.target(in: c, alsoKeeping: keeping) } ?? []
        var o: [String: Any] = ["id": "plan-showcase", "operation": profile == nil ? "restore" : "optimize", "udid": udid, "name": "iPhone 17 Pro",
                                "runtime": "iOS 26.5 (23F73)", "deviceFamily": "iPhone", "booted": true, "keptCategories": Array(keeping), "effects": [],
                                "current": [], "target": target.sorted(), "session": ["processID": 4_300, "startMicroseconds": 1],
                                "tool": ["version": "0.4.1", "executableSHA256": "showcase", "catalogSHA256": "showcase"]]
        if let profile { o["profile"] = profile.rawValue }
        return decode(OptimizationPreview.self, o)
    }

    static func attribution(_ now: Date) -> AttributionScan {
        func group(_ kind: String, _ label: String, _ count: Int, _ mb: Double, _ cpu: Double, key: String? = nil, confidence: String = "high") -> [String: Any] {
            var g: [String: Any] = ["id": kind + (key ?? ""), "kind": kind, "label": label, "processCount": count, "footprintBytes": json(Int(mb * 1e6)),
                                    "footprintUnreadableCount": 0, "residentBytesNonAdditive": json(Int(mb * 1.4e6)), "cpuPercent": json(cpu, "percent"),
                                    "confidence": confidence, "reasons": [], "topProcesses": []]
            if let key { g["key"] = key }
            return g
        }
        let groups = [
            group("xcodebuild", "xcodebuild", 14, 2_910, 312), group("xcode", "Xcode", 9, 2_240, 18),
            group("simulator_device", "iPhone 17 Pro", 164, 1_610, 22, key: udid(1)), group("simulator_device", "iPad Pro 11-inch (M5)", 171, 1_890, 9, key: udid(3)),
            group("claude_code_cli", "Claude Code", 4, 860, 11), group("cursor", "Cursor", 17, 1_320, 7), group("chrome", "Google Chrome", 31, 1_140, 5),
            group("core_simulator_services", "CoreSimulator", 6, 190, 1), group("macos_services", "macOS services", 212, 1_030, 6, confidence: "partial")]
        return decode(AttributionScan.self, [
            "collectedAt": ["wallClock": now.timeIntervalSinceReferenceDate, "monotonicNanoseconds": 1], "scanDurationSeconds": 0.041, "processesListed": 668,
            "processesRead": 652, "exitedDuringScan": 1, "deniedBasicInfo": 15, "groups": groups, "simulatorDevices": [], "cpuIntervalSeconds": 5, "notes": []])
    }

    /// Real engine, synthetic folders: discovery, traversal, review and preview run over files this function writes.
    static func ai(_ d: inout ShowcaseData, _ now: Date) async {
        guard let folder = Showcase.folder else { return }
        let home = folder + "/home", apps = folder + "/Applications"
        let fm = FileManager.default
        func app(_ name: String, _ id: String, _ version: String) {
            let c = apps + "/\(name).app/Contents"
            try? fm.createDirectory(atPath: c, withIntermediateDirectories: true)
            let info: [String: Any] = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version, "CFBundleVersion": "1"]
            try? PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: URL(fileURLWithPath: c + "/Info.plist"))
        }
        /// Reserves the blocks without writing them, so sizes look real and cost no time.
        func file(_ rel: String, _ mb: Int, days: Double) {
            let p = home + "/" + rel
            guard !fm.fileExists(atPath: p) else { return }
            try? fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            let fd = open(p, O_CREAT | O_RDWR, 0o600)
            guard fd >= 0 else { return }
            var store = fstore_t(fst_flags: UInt32(F_ALLOCATEALL), fst_posmode: F_PEOFPOSMODE, fst_offset: 0, fst_length: off_t(mb) * 1_048_576, fst_bytesalloc: 0)
            _ = fcntl(fd, F_PREALLOCATE, &store)
            _ = ftruncate(fd, off_t(mb) * 1_048_576)
            close(fd)
            try? fm.setAttributes([.modificationDate: now.addingTimeInterval(-days * 86_400)], ofItemAtPath: p)
        }
        app("Claude", "com.anthropic.claudefordesktop", "1.18286.2")
        app("Cursor", "com.todesktop.230313mzl4w4u92", "3.9.8")
        app("Codex", "com.openai.codex", "26.1209.21633")
        file(".claude/projects/-demo-shop/a.jsonl", 420, days: 2); file(".claude/projects/-demo-notes/b.jsonl", 180, days: 47)
        file(".claude/projects/-demo-game/c.jsonl", 90, days: 130); file(".claude/file-history/x", 140, days: 20)
        file(".claude/debug/d.txt", 60, days: 96); file(".claude/shell-snapshots/s", 12, days: 14); file(".claude/cache/c", 38, days: 5)
        file("Library/Application Support/Claude/vm_bundles/v", 640, days: 8); file("Library/Application Support/Claude/Cache/c", 120, days: 3)
        file("Library/Application Support/Cursor/User/globalStorage/state", 310, days: 1); file("Library/Application Support/Cursor/User/workspaceStorage/w", 220, days: 60)
        file("Library/Application Support/Cursor/CachedData/c", 180, days: 33); file("Library/Application Support/Cursor/logs/l", 44, days: 100)
        file(".cursor/extensions/e", 260, days: 25)
        file(".codex/sessions/s", 240, days: 6); file(".codex/log/l", 30, days: 110); file(".codex/worktrees/w", 170, days: 15)
        let env = StorageEnvironment(
            resolver: StorageRootResolver(homeDirectory: home), volume: { _ in nil }, runtimeImages: { .success([]) }, pressure: { .normal },
            activity: { t in ActivityObservation(observedAt: t, xcodeRunning: nil, xcodebuildRunning: nil, xctestRunning: nil, simulatorAppRunning: nil,
                                                 bootedDeviceCount: nil, source: "showcase") },
            environmentVariable: { _ in nil }, applicationDirectories: [apps], standaloneCodexLocations: [])
        let projects = [AIRegisteredProject(id: "prj_shop", displayName: "Demo Shop", provider: nil, registeredAt: now.addingTimeInterval(-2_000_000),
                                            rootPath: "/demo/shop", rootAvailability: .available),
                        AIRegisteredProject(id: "prj_notes", displayName: "Demo Notes", provider: .claude, registeredAt: now.addingTimeInterval(-900_000),
                                            rootPath: "/demo/notes", rootAvailability: .available)]
        guard case .success(let r) = await AIWorkspaceService.scan(env, families: [], thresholdDays: AIWorkspaceService.defaultThresholdDays, projects: projects,
                                                                   admission: ScanAdmission(lockDirectory: folder + "/lock")) else { return }
        d.ai = r
        var snapshots: [AIProviderFamily: [AIFamilySnapshot]] = [:]
        for (i, days) in [0.0, 3, 8, 15, 23, 34].enumerated() {
            let at = now.addingTimeInterval(-days * 86_400)
            for var s in AISnapshotBuilder.snapshots(from: r.report, scanID: "scan_showcase\(i)", startedAt: at.addingTimeInterval(-4), completedAt: at, privateMeasured: true) {
                let k = 1 - days * (s.family == .claude ? 0.013 : s.family == .cursor ? 0.006 : 0.004)
                func f(_ v: UInt64?) -> UInt64? { v.map { UInt64(Double($0) * k) } }
                s.measurement.allocatedBytes = f(s.measurement.allocatedBytes)
                s.measurement.logicalBytes = f(s.measurement.logicalBytes)
                s.measurement.privateBytes = f(s.measurement.privateBytes)
                s.categories = s.categories.map { c in var c = c; c.allocatedBytes = f(c.allocatedBytes); c.logicalBytes = f(c.logicalBytes); return c }
                snapshots[s.family, default: []].append(s)
            }
        }
        let growth = Dictionary(uniqueKeysWithValues: snapshots.map { f, list in
            (f, AIWorkspaceHistory.growthWindows.map { AIGrowthAnalyzer.growth(family: f, snapshots: list, windowDays: $0) })
        })
        d.aiHistory = AIWorkspaceHistoryState(snapshots: snapshots, growth: growth, versionEvents: [], projects: projects, undecodableSnapshots: 0, loadedAt: now)
    }

    enum StorageVolumeFactory {
        static func make(total: Int64, available: Int64, important: Int64, at: MeasurementTimestamp) -> StorageVolume {
            decode(StorageVolume.self, [
                "pathLabel": "~", "volumeName": json("Macintosh HD", "name"), "volumeKey": json("demo", "id"), "fileSystem": json("apfs", "name"),
                "totalBytes": json(total), "availableBytes": json(available), "availableForImportantUsageBytes": json(important),
                "availableForOpportunisticUsageBytes": json(available), "notes": [],
                "collectedAt": ["wallClock": at.wallClock.timeIntervalSinceReferenceDate, "monotonicNanoseconds": 1]])
        }
    }
}

/// Reads `key=value …` lines from standard input, applies them and answers `window <number>`: the capture script
/// (`scripts/showcase.py`) then takes a screenshot of that real window.
@MainActor
enum ShowcaseDriver {
    static func start(_ model: AppModel) {
        Task {
            await model.applyShowcase(.busy)
            for await line in lines() {
                var o: [String: String] = [:]
                for p in line.split(separator: " ") {
                    let kv = p.split(separator: "=", maxSplits: 1).map(String.init)
                    if kv.count == 2 { o[kv[0]] = kv[1] }
                }
                if let l = o["lang"].flatMap(AppLanguage.init(rawValue:)) { model.preferences.language = l }
                if let a = o["look"].flatMap(AppAppearance.init(rawValue:)) { model.preferences.appearance = a }
                if let s = o["scene"].flatMap(ShowcaseScene.init(rawValue:)) { await model.applyShowcase(s) }
                if let t = o["ai"].flatMap(AIWorkspaceTab.init(rawValue:)) { model.aiTab = t }
                if let p = o["page"].flatMap(Destination.init(rawValue:)) {
                    if o["fresh"] != "0" { model.selection = p == .about ? .overview : .about; try? await Task.sleep(for: .milliseconds(120)) }
                    model.simulatorToShow = o["device"].flatMap(Int.init).map(ShowcaseFactory.udid)
                    model.cleanupReviewRequested = o["review"] == "1"
                    model.smartOptimizeRequested = o["smart"] != nil
                    model.discoveryRequested = o["discover"] == "1"
                    model.smartChoice = o["smart"].flatMap(Int.init).map { SmartGoalChoice.gigabytes($0) } ?? .recommended
                    (model.cleanupResults, model.cleanupRunGoal) = o["results"] == "1" ? (cleanupResults(), 5_000_000_000) : ([], nil)
                    model.cleanupHistory = o["history"] == "1" ? cleanupHistory() : []
                    if p == .simulators, let f = o["filter"].flatMap(SimulatorFilter.init(rawValue:)) { model.simulatorQuery.filter = f }
                    model.selection = p
                }
                model.paletteOpen = o["palette"] == "1"
                model.welcomeOpen = o["welcome"] == "1"
                NSApp.activate()
                let panel = o["panel"] == "1" || o["sheet"] != nil
                if let kind = o["sheet"] { showPanel(model, AnyView(sheet(kind, model))) } else if panel { showPanel(model) } else { panelWindow?.orderOut(nil) }
                let window = panel ? panelWindow : mainWindow
                if let size = o["size"]?.split(separator: "x").compactMap({ Double($0) }), size.count == 2, !panel {
                    window?.setContentSize(NSSize(width: size[0], height: size[1]))
                }
                window?.makeKeyAndOrderFront(nil)
                try? await Task.sleep(for: .milliseconds(Int(o["wait"] ?? "") ?? 900))
                if let y = o["scroll"].flatMap(Double.init), let w = window { scroll(w, to: y); try? await Task.sleep(for: .milliseconds(500)) }
                FileHandle.standardOutput.write(Data("window \(window?.windowNumber ?? 0)\n".utf8))
            }
            NSApp.terminate(nil)
        }
    }

    static var mainWindow: NSWindow? { NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true } }
    static var panelWindow: NSWindow?

    /// A finished run: one project deleted, one refused because it was used meanwhile.
    private static func cleanupResults() -> [CleanupItemResult] {
        let at = Date().addingTimeInterval(-60)
        var removed = CleanupRemovalStats()
        (removed.deleted, removed.logicalBytes, removed.allocatedBytes) = (8_412, 2_760_000_000, 2_900_000_000)
        func result(_ id: String, _ folder: String, _ o: CleanupOutcome, _ code: String?, _ estimate: UInt64, _ after: UInt64?, _ r: CleanupRemovalStats?) -> CleanupItemResult {
            CleanupItemResult(approvalID: id, operation: .deleteBuildProducts, target: .buildProducts(directory: folder), label: String(folder.prefix { $0 != "-" }),
                              location: "~/Library/Developer/Xcode/DerivedData/" + folder + "/Build", outcome: o, failures: [], errorCode: code,
                              estimatedBytes: estimate, freeBytesBefore: 71_000_000_000, freeBytesAfter: after, startedAt: at, finishedAt: at.addingTimeInterval(4),
                              removal: r, operationID: id, recordSaved: true)
        }
        return [result("clr_1", "DemoPhotos-dddddddddddddddddddddddddddd", .deleted, nil, 2_900_000_000, 73_300_000_000,
                       removed),
                result("clr_2", "DemoShop-aaaaaaaaaaaaaaaaaaaaaaaaaaaa", .refused, "project_active", 3_400_000_000, nil, nil)]
    }

    /// One row of every kind of operation and of every end that needs words of its own.
    private static func cleanupHistory() -> [OperationHistory.Entry] {
        let at = Date().addingTimeInterval(-7_200)
        func record(_ id: String, _ name: String, _ run: String) -> OperationHistory.Entry? {
            let json = #"{"version":1,"id":"\#(id)","operation":"reset_simulator","target":"\#(ShowcaseFactory.udid(1))","name":"\#(name)","reportedBytes":4800000000,"run":{"id":"\#(id)","startedAt":\#(at.timeIntervalSinceReferenceDate)\#(run)}}"#
            return (try? JSONDecoder().decode(MaintenanceRecord.self, from: Data(json.utf8))).map(OperationHistory.Entry.init)
        }
        let end = #","finishedAt":\#(at.timeIntervalSinceReferenceDate + 9)"#
        return cleanupResults().map(OperationHistory.Entry.init) + [
            record("clr_3", "iPhone 17 Pro", end + #","outcome":"deleted","freeBefore":71000000000,"freeAfter":71200000000"#),
            record("clr_4", "iPhone 17e", end + #","outcome":"uncertain","code":"command_failed""#),
            record("clr_5", "iPad Pro 11-inch (M5)", ""),
        ].compactMap(\.self)
    }

    /// The approval sheets on their own; their buttons stay disabled because the showcase has no execution.
    @ViewBuilder private static func sheet(_ kind: String, _ model: AppModel) -> some View {
        if kind.hasPrefix("approve-") { showcaseApproval(kind) } else if kind == "cleanup" { showcaseCleanupSheet(model) } else { showcaseOptimizationSheet(ShowcaseFactory.udid(1), restore: kind == "restore") }
    }

    private static func showPanel(_ model: AppModel, _ view: AnyView = AnyView(MenuBarPanel())) {
        panelWindow?.orderOut(nil)
        let w = NSWindow(contentViewController: NSHostingController(
            rootView: view.safeAreaInset(edge: .top, spacing: 0) { ShowcaseBanner() }.environment(model).tint(DS.Brand.accent).environment(\.locale, Loc.locale)))
        w.styleMask = [.titled, .fullSizeContentView]
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isReleasedWhenClosed = false
        panelWindow = w
        w.center()
    }

    /// Scrolls the largest vertical scroll view of the window.
    private static func scroll(_ w: NSWindow, to y: Double) {
        func all(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? [] + v.subviews.flatMap(all) }
        guard let s = w.contentView.map(all)?.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else { return }
        s.contentView.scroll(to: NSPoint(x: 0, y: y))
        s.reflectScrolledClipView(s.contentView)
    }

    private static func lines() -> AsyncStream<String> {
        AsyncStream { c in
            Thread.detachNewThread {
                while let l = readLine() { c.yield(l) }
                c.finish()
            }
        }
    }
}
#endif

#if DEBUG
/// Every showcase window says that nothing on it was measured on this Mac.
struct ShowcaseBanner: View {
    var body: some View {
        Label(Loc.code == "tr" ? "Örnek veri: bu ekrandaki hiçbir değer bu Mac'te ölçülmedi." : "Sample data: nothing on this screen was measured on this Mac.",
              systemImage: "theatermasks")
            .font(.system(size: 11, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7)
            .foregroundStyle(DS.Palette.demo)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(DS.Palette.demo.opacity(0.06))
    }
}
#endif
