import Foundation
import HostIntelKit
import IPCKit
import ProviderKit
import ResourceKit
import SimulatorKit
import SRMCore
import StorageKit

/// Everything the CLI reads from the outside world. Injected so tests never touch the host.
public struct CLIDependencies: Sendable {
    public var inventory: @Sendable () async throws(DiagnosticError) -> SimulatorInventory
    public var xcode: @Sendable () async -> XcodeEnvironment
    public var host: @Sendable () -> HostEnvironment
    public var snapshot: @Sendable () -> ResourceSnapshot
    public var clock: any SRMClock
    // Phase 02 (optional so Phase 01 call sites keep compiling; nil reports the feature unavailable).
    /// One host sample for rates (`resources watch`).
    public var sample: (@Sendable (UInt64) -> HostSample)?
    /// Creates a fresh process attribution scanner (`host top`, `devices resources`).
    public var makeScanner: (@Sendable () -> AttributionScanner)?
    /// Optional optimization providers (`providers ...`).
    public var providers: @Sendable () -> [any OptimizationProvider]
    /// Suspends between samples; injected for deterministic tests.
    public var sleeper: any SamplingSleeper
    /// Writes streamed output (one line per `resources watch` tick) immediately.
    public var write: @Sendable (String) -> Void
    /// Phase 03 storage observation; nil reports the storage commands unavailable.
    public var storage: StorageEnvironment?
    /// Phase 04: default `loadviand` socket path (overridden by `--socket`).
    public var socketPath: @Sendable () -> String
    /// Environment lookup. Since Phase 04-A no session credential is read from the environment
    /// (F-07: session tokens live in a private credential file); kept empty by the live build.
    public var environment: @Sendable () -> [String: String]
    /// Phase 05: runs the fixed fixture commands of `workloads run` (argv only, bounded).
    public var commandRunner: any CommandRunner
    /// Simulators whose last optimization did not end (S-3007). Reads Loadvian's own records only; empty in tests.
    public var unfinishedOptimizations: @Sendable () -> Set<String> = { [] }

    public init(inventory: @escaping @Sendable () async throws(DiagnosticError) -> SimulatorInventory,
                xcode: @escaping @Sendable () async -> XcodeEnvironment,
                host: @escaping @Sendable () -> HostEnvironment,
                snapshot: @escaping @Sendable () -> ResourceSnapshot,
                clock: any SRMClock,
                sample: (@Sendable (UInt64) -> HostSample)? = nil,
                makeScanner: (@Sendable () -> AttributionScanner)? = nil,
                providers: @escaping @Sendable () -> [any OptimizationProvider] = { [] },
                sleeper: any SamplingSleeper = TaskSleeper(),
                write: @escaping @Sendable (String) -> Void = { _ in },
                storage: StorageEnvironment? = nil,
                socketPath: @escaping @Sendable () -> String = { SRMPaths.defaultSocketPath() },
                environment: @escaping @Sendable () -> [String: String] = { [:] },
                commandRunner: any CommandRunner = ProcessCommandRunner()) {
        self.commandRunner = commandRunner
        self.inventory = inventory
        self.xcode = xcode
        self.host = host
        self.snapshot = snapshot
        self.clock = clock
        self.sample = sample
        self.makeScanner = makeScanner
        self.providers = providers
        self.sleeper = sleeper
        self.write = write
        self.storage = storage
        self.socketPath = socketPath
        self.environment = environment
    }

    public static func live() -> CLIDependencies {
        let runner = ProcessCommandRunner()
        let clock = SystemClock()
        let discovery = SimulatorDiscovery(runner: runner, clock: clock)
        let locator = XcodeLocator(runner: runner, clock: clock)
        let collector = HostCollector(clock: clock)
        var deps = CLIDependencies(
            inventory: { () async throws(DiagnosticError) -> SimulatorInventory in try await discovery.inventory() },
            xcode: { await locator.environment() },
            host: { collector.hostEnvironment() },
            snapshot: { collector.resourceSnapshot() },
            clock: clock,
            sample: { collector.sample(sequence: $0) },
            makeScanner: { AttributionScanner(probe: DarwinProcessProbe(), clock: clock) },
            providers: { [SimSlimProvider(runner: runner)] },
            sleeper: TaskSleeper(),
            write: { line in FileHandle.standardOutput.write(Data(line.utf8)) },
            storage: .live(runner: runner),
            socketPath: { SRMPaths.defaultSocketPath() },
            environment: { [:] }
        )
        deps.unfinishedOptimizations = { FileOptimizationJournal.live().unfinished() }
        return deps
    }
}
