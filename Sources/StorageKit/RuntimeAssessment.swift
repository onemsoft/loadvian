import SRMCore

// M21-A/E3: what Loadvian knows about one installed simulator runtime, and what speaks against removing it. The card in the
// app and the guarded removal use the same answer, so they can never disagree. Pure: nothing here removes anything.

public enum RuntimeUse: String, Sendable, Hashable, Codable, CaseIterable {
    /// A simulator refers to it.
    case inUse = "in_use"
    /// No simulator refers to it and nothing protects it.
    case unused
    /// No simulator refers to it, but it has to stay.
    case protected
    /// Installed, and `simctl` cannot use it.
    case unavailable
    /// The lists are incomplete or contradict each other.
    case unknown
}

public enum RuntimeBlocker: String, Sendable, Hashable, Codable, CaseIterable {
    case deviceReference = "device_reference"
    case simulatorBooted = "simulator_booted"
    case lastOfPlatform = "last_of_platform"
    /// A verified function of Loadvian works only with this build.
    case requiredByLoadvian = "required_by_loadvian"
    case discoveryIncomplete = "discovery_incomplete"
    case contradictory
    /// Not exactly one image with identity and build.
    case imageUnclear = "image_unclear"
    /// `simctl` does not offer to delete it.
    case notDeletable = "not_deletable"
}

/// The exact image an approval is bound to.
public struct RuntimeImageIdentity: Sendable, Hashable, Codable {
    public var imageID: String
    public var runtimeIdentifier: String
    public var build: String

    public init(imageID: String, runtimeIdentifier: String, build: String) {
        self.imageID = imageID
        self.runtimeIdentifier = runtimeIdentifier
        self.build = build
    }
}

public struct RuntimeAssessment: Sendable, Hashable, Codable, Identifiable {
    public var id: String { runtimeIdentifier }
    public var runtimeIdentifier: String
    public var image: RuntimeImageIdentity?
    public var use: RuntimeUse
    /// Everything that speaks against a removal, sorted. Empty: nothing found; still not an approval.
    public var blockers: [RuntimeBlocker]
    /// Simulators that refer to it.
    public var devices: [String]
    public var reportedBytes: UInt64?
}

public enum RuntimeAssessor {
    /// `iOS` of `com.apple.CoreSimulator.SimRuntime.iOS-27-2`.
    static func platform(_ id: String) -> String? {
        id.split(separator: ".").last?.split(separator: "-").first.map(String.init)
    }

    /// - Parameter requiredBuilds: builds that an enabled, verified function of Loadvian needs.
    public static func assess(inventory: SimulatorInventory?, images: [RuntimeImage]?, requiredBuilds: Set<String>) -> [RuntimeAssessment] {
        let model = RuntimeDependencyResolver.resolve(inventory: inventory, images: images)
        let devicesKnown = inventory.map { !$0.isPartial } ?? false
        let known = devicesKnown && images != nil
        let anyBooted = inventory?.devices.contains { $0.state != .shutdown } ?? false
        let contradictory = known && !(model.unmatchedImages.isEmpty && model.unknownRuntimeReferences.isEmpty)
        let usable = model.runtimes.filter { $0.dependency != .unavailable }
        return model.runtimes.map { r in
            let devices = (inventory?.devices ?? []).filter { $0.runtimeIdentifier == r.runtimeIdentifier }.map(\.name).sorted()
            var b = Set<RuntimeBlocker>()
            if !known { b.insert(.discoveryIncomplete) }
            if contradictory { b.insert(.contradictory) }
            if r.deviceCount > 0 { b.insert(.deviceReference) }
            if anyBooted { b.insert(.simulatorBooted) }
            let same = usable.filter { platform($0.runtimeIdentifier) == platform(r.runtimeIdentifier) }
            if r.dependency != .unavailable, same.count <= 1 || platform(r.runtimeIdentifier) == nil { b.insert(.lastOfPlatform) }
            if let build = r.build, requiredBuilds.contains(build) { b.insert(.requiredByLoadvian) }
            var identity: RuntimeImageIdentity?
            if r.images.count == 1, let i = r.images.first, let build = i.build, !build.isEmpty, r.build == nil || r.build == build {
                identity = RuntimeImageIdentity(imageID: i.imageID, runtimeIdentifier: r.runtimeIdentifier, build: build)
                if i.deletable != true { b.insert(.notDeletable) }
            } else {
                b.insert(.imageUnclear)
            }
            // A simulator that refers to it is enough to say that it is used; everything else needs both lists.
            let use: RuntimeUse = if !devicesKnown { .unknown }
                else if r.dependency == .unavailable { .unavailable }
                else if r.deviceCount > 0 { .inUse }
                else if !known || contradictory || b.contains(.imageUnclear) { .unknown }
                else if !b.isDisjoint(with: [.lastOfPlatform, .requiredByLoadvian, .notDeletable]) { .protected }
                else { .unused }
            return RuntimeAssessment(runtimeIdentifier: r.runtimeIdentifier, image: identity, use: use, blockers: b.sorted { $0.rawValue < $1.rawValue },
                                     devices: devices, reportedBytes: r.reportedBytes.value)
        }
    }
}
