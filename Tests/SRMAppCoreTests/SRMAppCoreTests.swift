import Darwin
import AdvisorKit
import Foundation
import IPCKit
import LeaseKit
import PolicyKit
import SRMCore
@testable import SRMAppCore
@testable import SRMDaemon
import XCTest

final class ConnectionLogicTests: XCTestCase {
    func testProtocolNegotiationPicksHighestCommonVersion() {
        XCTAssertEqual(ProtocolNegotiation.version(daemonMinimum: 2, daemonMaximum: 3), 3)
        XCTAssertEqual(ProtocolNegotiation.version(daemonMinimum: 2, daemonMaximum: 2), 2)
        XCTAssertEqual(ProtocolNegotiation.version(daemonMinimum: 2, daemonMaximum: 9), IPCProtocol.maximumSupportedVersion)
        XCTAssertEqual(ProtocolNegotiation.version(daemonMinimum: 2, daemonMaximum: 4), 4)
        XCTAssertEqual(ProtocolNegotiation.version(daemonMinimum: 2, daemonMaximum: 5), 5)
        XCTAssertEqual(ProtocolNegotiation.version(daemonMinimum: 2, daemonMaximum: 6), 6)
        XCTAssertEqual(ProtocolNegotiation.version(daemonMinimum: 2, daemonMaximum: 7), 7)
        XCTAssertEqual(ProtocolNegotiation.version(daemonMinimum: 2, daemonMaximum: 8), 8)
        XCTAssertNil(ProtocolNegotiation.version(daemonMinimum: 9, daemonMaximum: 10))
        XCTAssertNil(ProtocolNegotiation.version(daemonMinimum: 1, daemonMaximum: 1))
    }

    func testBackoffIsBoundedAndResets() {
        var b = ReconnectBackoff(initialSeconds: 1, maximumSeconds: 30)
        XCTAssertEqual((0..<7).map { _ in b.recordFailure() }, [1, 2, 4, 8, 16, 30, 30])
        for _ in 0..<100 { XCTAssertLessThanOrEqual(b.recordFailure(), 30) }
        b.reset()
        XCTAssertEqual(b.recordFailure(), 1)
    }

    func testFreshnessNeverCallsOldDataLive() {
        let now = Date()
        XCTAssertEqual(DataFreshness.evaluate(observedAt: nil, now: now, staleAfterSeconds: 5), .unavailable)
        XCTAssertEqual(DataFreshness.evaluate(observedAt: now.addingTimeInterval(-2), now: now, staleAfterSeconds: 5), .live)
        XCTAssertEqual(DataFreshness.evaluate(observedAt: now.addingTimeInterval(-9), now: now, staleAfterSeconds: 5),
                       .stale(ageSeconds: 9))
        XCTAssertEqual(DataFreshness.from(.disabled, ageSeconds: nil), .unavailable)
    }

    func testBackgroundCadenceSlowsDownAndStopsAttribution() {
        let fg = RefreshCadence.make(interval: 2, active: true)
        let bg = RefreshCadence.make(interval: 2, active: false)
        XCTAssertEqual(fg.hostSampleSeconds, 2)
        XCTAssertGreaterThanOrEqual(bg.hostSampleSeconds, 15)
        XCTAssertGreaterThan(bg.daemonPollSeconds, fg.daemonPollSeconds)
        XCTAssertEqual(bg.attributionSeconds, .infinity)
        // User input is clamped.
        XCTAssertEqual(RefreshCadence.make(interval: 0.01, active: true).hostSampleSeconds, 1)
    }

    func testLanguageResolutionFollowsSystemWithEnglishFallback() {
        XCTAssertEqual(AppLanguage.system.resolved(preferredLanguages: ["tr-TR", "en-US"]), "tr")
        XCTAssertEqual(AppLanguage.system.resolved(preferredLanguages: ["de-DE", "en-GB"]), "en")
        XCTAssertEqual(AppLanguage.system.resolved(preferredLanguages: ["de-DE", "tr"]), "tr")
        XCTAssertEqual(AppLanguage.system.resolved(preferredLanguages: ["fr"]), "en")
        XCTAssertEqual(AppLanguage.system.resolved(preferredLanguages: []), "en")
        XCTAssertEqual(AppLanguage.turkish.resolved(preferredLanguages: ["en"]), "tr")
        XCTAssertEqual(AppLanguage.english.resolved(preferredLanguages: ["tr"]), "en")
    }

    func testDaemonExitMapping() {
        XCTAssertEqual(DaemonExit.from(status: 0, reason: .exit), .stopped)
        XCTAssertEqual(DaemonExit.from(status: 75, reason: .exit), .alreadyRunning)
        XCTAssertEqual(DaemonExit.from(status: 64, reason: .exit), .configurationRejected)
        XCTAssertEqual(DaemonExit.from(status: SIGTERM, reason: .uncaughtSignal), .stopped)
        XCTAssertEqual(DaemonExit.from(status: SIGKILL, reason: .uncaughtSignal), .signalled(SIGKILL))
    }

    func testDaemonLocatorPrefersBundledHelper() {
        let app = URL(fileURLWithPath: "/Applications/X.app")
        let c = DaemonLocator.candidates(bundleURL: app, executableURL: app.appendingPathComponent("Contents/MacOS/SRMApp"))
        XCTAssertEqual(c.map(\.path), ["/Applications/X.app/Contents/Helpers/loadviand", "/Applications/X.app/Contents/MacOS/loadviand"])
        let dev = URL(fileURLWithPath: "/repo/.build/debug")
        XCTAssertEqual(DaemonLocator.candidates(bundleURL: dev, executableURL: dev.appendingPathComponent("SRMApp")).map(\.path),
                       ["/repo/.build/debug/loadviand"])
        XCTAssertEqual(DaemonLauncher.arguments(for: .standard, demo: DemoPaths(root: "/x")), ["run"])
        XCTAssertTrue(DaemonLauncher.arguments(for: .demo, demo: DemoPaths(root: "/x")).contains("--test-namespace"))
    }
}

final class ObservationTests: XCTestCase {
    func testMemoryCompositionUsesActivityMonitorSemantics() {
        let c = VMCounters(pageSizeBytes: 16_384, freePages: 100, activePages: 0, inactivePages: 0, speculativePages: 20,
                           wiredPages: 300, purgeablePages: 50, compressorPages: 200, internalPages: 1_050,
                           externalPages: 400, cumulativeSwapins: 0, cumulativeSwapouts: 0, cumulativeCompressions: 0,
                           cumulativeDecompressions: 0, cumulativePageins: 0, cumulativePageouts: 0)
        let m = MemoryComposition.from(c, physicalBytes: 16 << 30)
        XCTAssertEqual(m.appBytes, 1_000 * 16_384)
        XCTAssertEqual(m.wiredBytes, 300 * 16_384)
        XCTAssertEqual(m.compressedBytes, 200 * 16_384)
        XCTAssertEqual(m.cachedFilesBytes, 450 * 16_384)
        XCTAssertEqual(m.freeBytes, 120 * 16_384)
        XCTAssertEqual(m.usedBytes, 1_500 * 16_384)
    }

    func testLiveSamplerProducesRatesOnlyFromTheSecondSample() {
        let s = LocalHostSampler()
        let first = s.read()
        XCTAssertNil(first.swapOutBytesPerSecond)
        XCTAssertNil(first.cpuUserPercent)
        usleep(600_000)
        let second = s.read()
        XCTAssertNotNil(second.cpuUserPercent, "second sample after ≥ 0.5 s must yield a CPU rate")
        XCTAssertNotNil(second.memory)
    }
    /// M11: the advisor replaced the earlier insight list; the same readings still lead to the same statements.
    func testAdvisorLeadsWithPressureNotFreeMemory() {
        let now = Date(), t = PolicyConfiguration.standard
        func report(_ p: MemoryPressureState, swapOut: Double = 0, swapUsed: UInt64 = 0, cpu: Double = 15,
                    _ edit: (inout AdvisorInput) -> Void = { _ in }) -> AdvisorReport {
            var i = AdvisorInput(now: now)
            i.host = HostFacts(observedAt: now, pressure: p, swapUsedBytes: swapUsed, windowSeconds: 20,
                               swapOutBytesPerSecond: [swapOut, swapOut, swapOut], cpuBusyPercent: [cpu, cpu, cpu])
            edit(&i)
            return AdvisorEngine.evaluate(i)
        }
        XCTAssertEqual(report(.normal).state, .healthy)
        XCTAssertEqual(report(.normal, swapUsed: 1 << 30).recommendations, [], "swap occupancy alone is no problem")
        let warning = report(.warning, swapOut: t.swapOutWarnBytesPerSecond)
        XCTAssertEqual(warning.recommendations.map(\.rule), [.memoryPressure])
        XCTAssertTrue(warning.recommendations[0].evidence.contains { $0.key == .swapOutRate })
        XCTAssertEqual(report(.unknown(rawLevel: nil)).state, .insufficient)
        XCTAssertTrue(report(.unknown(rawLevel: nil)).gaps.contains { $0.code == .pressureUnknown })
        let r = report(.critical, swapOut: t.swapOutCriticalBytesPerSecond, cpu: 100) { i in
            i.volume = .make(at: now, important: 1 << 30, available: 1 << 40)
            i.simulators = SimulatorFacts(observedAt: now, devices: (1...3).map {
                SimulatorFact(udid: "\($0)", name: "S\($0)", state: .booted, available: true) })
        }
        XCTAssertEqual(r.recommendations.first?.priority, .critical)
        XCTAssertEqual(r.recommendations.map(\.rule), [.memoryPressure, .diskLow, .cpuSaturated])
        XCTAssertTrue(r.recommendations[0].evidence.contains(.init(.bootedSimulators, .measured, .count(3))))
        XCTAssertTrue(r.recommendations[1].evidence.contains(.init(.freeDisk, .measured, .bytes(1 << 30))))
        XCTAssertTrue(r.gaps.contains { $0.code == .serviceNotObserved && $0.action?.kind == .startService })
        XCTAssertEqual(r.recommendations.map(\.priority), r.recommendations.map(\.priority).sorted(), "most urgent first")
        XCTAssertTrue(AdvisorEngine.evaluate(AdvisorInput(now: now)).recommendations.isEmpty, "unknown inputs make no claim")
    }

    func testEveryAdvisorDestinationOpensAnExistingPage() {
        for d in AdvisorDestination.allCases {
            let route = AdvisorRoute.make(RecommendedAction(.reviewResources, d))
            XCTAssertTrue((Destination.monitor + Destination.coordinate + Destination.app).contains(route.page), d.rawValue)
            XCTAssertEqual(route.aiTab != nil, route.page == .aiWorkspace, d.rawValue)
            XCTAssertFalse(route.opensCleanupReview)
        }
        XCTAssertTrue(AdvisorRoute.make(RecommendedAction(.reviewCleanupPlan, .storage)).opensCleanupReview)
        XCTAssertTrue(AdvisorRoute.make(RecommendedAction(.reviewRecoveryPlan, .storage)).opensMap)
        XCTAssertTrue(AdvisorRoute.make(RecommendedAction(.searchProjects, .storage)).opensProjects)
        XCTAssertFalse(AdvisorRoute.make(RecommendedAction(.runFreshScan, .storage)).opensCleanupReview)
        XCTAssertEqual(AdvisorRoute.make(RecommendedAction(.reviewSimulator, .simulators), subjects: [.init(id: "U", name: "n")]).simulator, "U")
        XCTAssertEqual(Destination.allCases.last, .recommendations, "existing shortcuts keep their order")
        XCTAssertEqual(Set(Destination.monitor + Destination.coordinate + Destination.app).count, Destination.allCases.count)
    }
}

final class DemoAndTransportTests: XCTestCase {
    var root: String!

    override func setUp() {
        var template = Array("/tmp/srmapp.XXXXXX".utf8CString)
        root = template.withUnsafeMutableBufferPointer { mkdtemp($0.baseAddress!) }.map { String(cString: $0) }
    }

    override func tearDown() {
        if let root { try? FileManager.default.removeItem(atPath: root) }
    }

    func testDemoFixturesAreValidSyntheticAndIsolated() throws {
        let demo = DemoPaths(root: root + "/demo")
        try DaemonLauncher.prepareDemo(demo, condition: .warning)
        let pool = try PoolFixture.load(path: demo.poolFixture)
        XCTAssertFalse(pool.devices.isEmpty)
        XCTAssertTrue(pool.devices.allSatisfy { $0.id.hasPrefix("synthetic-") })
        let signals = try JSONDecoder().decode(HostSignals.self, from: Data(contentsOf: URL(fileURLWithPath: demo.signalsFixture)))
        XCTAssertEqual(signals.pressure, .warning)
        XCTAssertNoThrow(try NamespaceIsolation.validateTest(stateDirectory: demo.stateDirectory,
                                                             runtimeDirectory: demo.runtimeDirectory, production: .system))
        XCTAssertNoThrow(try NamespaceIsolation.validateTest(stateDirectory: DemoPaths.standard().stateDirectory,
                                                             runtimeDirectory: DemoPaths.standard().runtimeDirectory,
                                                             production: .system))
        XCTAssertLessThan(DemoPaths.standard().socketPath.utf8.count, UnixSocket.maxPathBytes)
    }

    /// Regression: on a fresh host the product folder above `authority` is missing and `loadviand`
    /// only creates the leaf, so the launcher creates exactly that one private folder.
    func testStandardLaunchCreatesOnlyThePrivateProductFolder() throws {
        let state = root + "/AppSupport/Loadvian/authority"
        try FileManager.default.createDirectory(atPath: root + "/AppSupport", withIntermediateDirectories: false)
        try DaemonLauncher.prepareStandardParent(stateDirectory: state)
        var st = stat()
        XCTAssertEqual(lstat(root + "/AppSupport/Loadvian", &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o700)
        XCTAssertFalse(FileManager.default.fileExists(atPath: state), "the daemon owns the leaf directory")
        XCTAssertNoThrow(try DaemonLauncher.prepareStandardParent(stateDirectory: state), "idempotent")
        chmod(root + "/AppSupport/Loadvian", 0o755)
        XCTAssertThrowsError(try DaemonLauncher.prepareStandardParent(stateDirectory: state), "insecure folder is refused")
    }

    func testTransportReportsNotRunningWithoutADaemon() async {
        let t = DaemonTransport(socketPath: root + "/missing.sock", timeoutMilliseconds: 500)
        let r = await t.call(.daemonStatus, EmptyParams(), as: DaemonStatusResult.self)
        XCTAssertEqual(r.failure, .notRunning)
    }

    /// S-3008: writing to a connection the service has closed is a closed connection, which is tried once more.
    func testABrokenPipeIsAClosedConnection() {
        XCTAssertEqual(DaemonTransport.map(.frame(.io(errno: EPIPE))), .transport("connection_closed"))
        XCTAssertNotEqual(DaemonTransport.map(.frame(.io(errno: EIO))), .transport("connection_closed"))
    }

    private func startServer(_ kind: AuthorityNamespaceKind) throws -> (DaemonServer, String) {
        let state = root + "/\(kind.rawValue)-state", run = root + "/\(kind.rawValue)-run"
        let policy = PolicyConfiguration(heavyAdmissionCooldownMilliseconds: 0, startupWarmupMilliseconds: 0)
        let fixture = kind == .test ? PoolFixture(devices: [.init(id: "synthetic-a", name: "A", pool: "demo", workload: .idle)]) : nil
        let config = DaemonConfiguration(stateDirectory: state, runtimeDirectory: run, namespaceKind: kind, fixture: fixture,
                                         tickIntervalMilliseconds: 20, policy: policy)
        var sources = SnapshotSources()
        let signals = HostSignals(pressure: .normal, swapOutBytesPerSecond: 0, cpuBusyPercent: 10,
                                  diskAvailableBytes: 100_000_000_000, swapUsedBytes: 0)
        sources.hostSignals = { @Sendable in signals }
        let server = DaemonServer(configuration: config, snapshots: sources)
        try server.start()
        return (server, run + "/" + SRMPaths.socketFileName)
    }

    func testTransportNegotiatesCurrentVersionAndDetectsLoss() async throws {
        let (server, socket) = try startServer(.default)
        let t = DaemonTransport(socketPath: socket)
        guard case .success(let n) = await t.connect() else { return XCTFail("connect failed") }
        XCTAssertEqual(n.requestVersion, IPCProtocol.version)
        XCTAssertTrue(n.supportsCoordination)
        guard case .success(let s) = await t.call(.daemonStatus, EmptyParams(), as: DaemonStatusResult.self) else {
            return XCTFail("status failed")
        }
        XCTAssertEqual(s.namespaceKind, .default)
        guard case .success(let p) = await t.call(.policyStatus, EmptyParams(), as: PolicyStatusResult.self) else {
            return XCTFail("policy failed")
        }
        XCTAssertFalse(p.mutationsEnabled, "production namespace never enables workload mutations")
        server.stop()
        let after = await t.call(.daemonStatus, EmptyParams(), as: DaemonStatusResult.self)
        XCTAssertTrue(after.failure?.isConnectionLoss ?? false, "\(String(describing: after.failure))")
    }

    func testDemoScenarioRefusesProductionAndDrivesTestNamespace() async throws {
        let (prod, prodSocket) = try startServer(.default)
        let refused = await DemoScenario(socketPath: prodSocket).begin()
        XCTAssertEqual(refused.failure, .notTestNamespace)
        prod.stop()

        let (server, socket) = try startServer(.test)
        defer { server.stop() }
        let scenario = DemoScenario(socketPath: socket)
        let begun = await scenario.begin()
        guard case .success = begun else { return XCTFail("begin failed: \(begun)") }
        await scenario.tick()
        let observer = DaemonTransport(socketPath: socket)
        guard case .success(let list) = await observer.call(.workloadsList, WorkloadsListParams(limit: 50),
                                                            as: WorkloadsListResult.self) else { return XCTFail("list") }
        XCTAssertEqual(list.workloads.count, 4)
        XCTAssertTrue(list.workloads.contains { $0.state == .admitted || $0.state == .running })
        await scenario.end()
        // Ending the bound session ends its workloads.
        var ended = false
        for _ in 0..<50 {
            if case .success(let l) = await observer.call(.workloadsList, WorkloadsListParams(limit: 50), as: WorkloadsListResult.self),
               l.workloads.allSatisfy(\.state.isTerminal) {
                ended = true
                break
            }
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertTrue(ended)
    }
}

extension Result {
    var failure: Failure? {
        if case .failure(let f) = self { return f }
        return nil
    }
}

/// M12: what a connection problem allows, and which client checks are claimed.
final class ProductCompletionTests: XCTestCase {
    func testStartIsOfferedOnlyWhenNoServiceRuns() {
        XCTAssertTrue(DaemonConnectionState.notRunning(retryInSeconds: 1).canStartService)
        for s in [DaemonConnectionState.idle, .connecting, .incompatible(daemonMinimum: 9, daemonMaximum: 9), .unreachable(reason: "timeout", retryInSeconds: 1)] {
            XCTAssertFalse(s.canStartService, "\(s)")
        }
    }

    func testClientMatrixClaimsOnlyWhatWasTested() {
        XCTAssertEqual(IntegrationCatalog.clients.map(\.id), ["claude-code", "codex", "cursor"])
        for c in IntegrationCatalog.clients {
            XCTAssertFalse(c.observedVersion.isEmpty)
            XCTAssertEqual(c.setupCommand, "loadvian mcp --print-config \(c.id)")
            switch c.verification {
            case .verified: XCTAssertEqual(Set(c.capabilities), Set(ClientCapability.allCases), c.id); XCTAssertNotNil(c.testedOn)
            case .partial: XCTAssertTrue(c.capabilities.contains(.readOnlyCalls) && !c.capabilities.contains(.agentSession), c.id); XCTAssertNotNil(c.testedOn)
            case .unverified: XCTAssertTrue(c.capabilities.isEmpty && c.testedOn == nil, c.id)
            }
        }
    }
}
