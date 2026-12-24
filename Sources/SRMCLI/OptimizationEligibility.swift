import AdvisorKit
import Foundation
import PolicyKit
import ProviderKit
import SRMCore

// M12 (D-270): `loadvian optimize eligibility`, also behind the MCP tool. It answers from the simulator list, the verified
// system builds and one read of the service. It runs nothing inside a simulator, takes no hold and
// is no approval: whether one simulator can really be optimized is decided by the preview that the user reviews.

struct OptimizationEligibility: Codable, Sendable, Hashable {
    struct Tool: Codable, Sendable, Hashable {
        var name: String
        var version: String?
        var availability: ProviderAvailability
        var compatibility: VersionCompatibility
    }

    struct Simulator: Codable, Sendable, Hashable {
        var udid: String
        var name: String
        var runtime: String
        var state: String
        /// Nothing known speaks against a preview.
        var previewPossible: Bool
        /// Codes of `OptimizationRefusal`.
        var blockers: [String]
    }

    var observedAt: Date
    var verifiedFor: [OptimizationCompatibility.Entry]
    /// An installed SimSlim, for information: Loadvian has its own service list and does not need it (D-299).
    var tool: Tool?
    var serviceObserved: Bool
    /// The simulator list is incomplete.
    var partial: Bool
    var simulators: [Simulator]
    var limitations: [String]

    static let limitations = [
        "lasts_until_next_simulator_start", "stops_simulator_features", "memory_gain_not_predictable",
        "state_inside_simulator_not_checked", "user_approval_required",
    ]

    static func make(now: Date, simulators s: SimulatorFacts, tool: ProviderStatus?, coordination c: AdvisorCoordination?,
                     pressure: MemoryPressureState) -> OptimizationEligibility {
        typealias Code = OptimizationRefusal.Code
        var common: [Code] = []
        if pressure != .normal, pressure != .warning { common.append(.memoryPressure) }
        if c == nil || c?.recovery == true { common.append(.serviceUnavailable) } else if c?.useIsKnown != true { common.append(.activityUnknown) }
        return OptimizationEligibility(
            observedAt: now, verifiedFor: OptimizationCompatibility.entries,
            tool: tool.map { Tool(name: $0.displayName, version: $0.version, availability: $0.availability, compatibility: $0.compatibility) },
            serviceObserved: c != nil, partial: s.partial,
            simulators: s.devices.map { d in
                var codes: [Code] = []
                if d.available != true { codes.append(.deviceNotAvailable) }
                if !d.optimizationVerified { codes.append(.runtimeUnsupported) }
                if d.state != .booted { codes.append(.notRunning) }
                if c?.leasedDevices?.contains(d.udid) == true { codes.append(.activeLease) }
                if d.optimization?.needsRecovery == true { codes.append(.recoveryNeeded) }
                codes += common
                return Simulator(udid: d.udid, name: d.name, runtime: d.runtimeName, state: d.state.rawValue, previewPossible: codes.isEmpty,
                                 blockers: codes.map(\.rawValue))
            }, limitations: limitations)
    }

    static func collect(_ deps: CLIDependencies, socket: String) async throws(DiagnosticError) -> OptimizationEligibility {
        let inventory = try await deps.inventory()
        return make(now: deps.clock.now().wallClock, simulators: SimulatorFacts.make(inventory, unfinished: deps.unfinishedOptimizations()),
                    tool: await deps.providers().first?.status(includeCatalog: false),
                    coordination: RecommendationsCLI.observe(socket, deps), pressure: deps.snapshot().memory.pressure.state)
    }

    static func text(_ e: OptimizationEligibility) -> String {
        var s = "Verified for: \(OptimizationCompatibility.scope)\n"
        s += "Service list: built in (\(BuiltInServiceCatalog.catalog.providerVersion)); no other tool is needed\n"
        s += "Service: \(e.serviceObserved ? "connected" : "not connected")\n\n"
        s += Render.table(["SIMULATOR", "RUNTIME", "STATE", "PREVIEW", "WHY NOT"], e.simulators.map {
            ["\(DiagnosticSanitizer(maxCharacters: 60).sanitize($0.name)) (\($0.udid))", $0.runtime, $0.state, $0.previewPossible ? "possible" : "no",
             $0.blockers.joined(separator: ", ")]
        })
        if e.partial { s += "The list of simulators is incomplete.\n" }
        return s + "\nNothing was checked inside a simulator. 'optimize preview' does that, and only you can approve a change.\n"
    }
}
