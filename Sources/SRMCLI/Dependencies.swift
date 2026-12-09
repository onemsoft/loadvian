import Foundation
import ResourceKit
import SimulatorKit
import SRMCore

/// Everything the CLI reads from the outside world. Injected so tests never touch the host.
public struct CLIDependencies: Sendable {
    public var inventory: @Sendable () async throws(DiagnosticError) -> SimulatorInventory
    public var xcode: @Sendable () async -> XcodeEnvironment
    public var host: @Sendable () -> HostEnvironment
    public var snapshot: @Sendable () -> ResourceSnapshot
    public var clock: any SRMClock

    public init(inventory: @escaping @Sendable () async throws(DiagnosticError) -> SimulatorInventory,
                xcode: @escaping @Sendable () async -> XcodeEnvironment,
                host: @escaping @Sendable () -> HostEnvironment,
                snapshot: @escaping @Sendable () -> ResourceSnapshot,
                clock: any SRMClock) {
        self.inventory = inventory
        self.xcode = xcode
        self.host = host
        self.snapshot = snapshot
        self.clock = clock
    }

    public static func live() -> CLIDependencies {
        let runner = ProcessCommandRunner()
        let clock = SystemClock()
        let discovery = SimulatorDiscovery(runner: runner, clock: clock)
        let locator = XcodeLocator(runner: runner, clock: clock)
        let collector = HostCollector(clock: clock)
        return CLIDependencies(
            inventory: { () async throws(DiagnosticError) -> SimulatorInventory in try await discovery.inventory() },
            xcode: { await locator.environment() },
            host: { collector.hostEnvironment() },
            snapshot: { collector.resourceSnapshot() },
            clock: clock
        )
    }
}
