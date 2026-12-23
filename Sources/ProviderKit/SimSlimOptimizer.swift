import Darwin
import Foundation
import SRMCore

/// What the optimization service needs from the external tool. Implemented by `SimSlimOptimizer`; faked in tests.
public protocol SimulatorOptimizationTool: Sendable {
    func catalog() async -> Result<OptimizationCatalog, OptimizationToolProblem>
    /// Reads the current overrides without booting, stopping or changing the simulator.
    func observe(udid: String, booted: Bool, catalog: OptimizationCatalog) async -> Result<OptimizationObservation, OptimizationToolProblem>
    /// Makes exactly `target` disabled among the managed services. Restarts a booted simulator; a shut-down one is
    /// booted for verification and shut down again.
    func apply(udid: String, target: Set<String>, catalog: OptimizationCatalog) async -> OptimizationToolRun
}

/// Stable codes; the presentation layers render them.
public enum OptimizationToolProblem: String, Error, Sendable, Hashable, Codable {
    case notInstalled = "provider_not_installed"
    case incompatible = "provider_incompatible"
    case failed = "provider_failed"
    case unreadableState = "state_unreadable"
    /// The two sources of a booted simulator's state disagree.
    case contradictoryState = "state_contradictory"
    /// `simslim auto` (0.17+) manages this simulator: Loadvian does not interfere.
    case managedByAuto = "provider_auto_active"
}

public enum OptimizationToolRun: Sendable, Hashable {
    /// The tool finished and reported success. The caller still reads the state back.
    case finished
    /// The tool ended with an error; the state must be read back.
    case failed
    /// Timeout, cancellation or a lost process: a command it started may still be running.
    case interrupted
    /// Nothing was started.
    case notStarted
}

/// Mutating SimSlim adapter (M9, D-215). Fixed argv vectors built only from a canonical UDID and catalog labels; no
/// shell, no user text. Only an exact verified release runs, always from Loadvian's private copy (M9-R1, D-220). When
/// the installed tool was updated or removed since, that copy still restores, but it no longer optimizes.
public struct SimSlimOptimizer: SimulatorOptimizationTool {
    /// Above the tool's own 10-minute limit, so it normally ends (and cleans up) by itself.
    static let mutationTimeout = Duration.seconds(12 * 60)
    static let maxStoreBytes = 1024 * 1024

    private let provider: SimSlimProvider
    private let runner: any CommandRunner
    private var trust: any SimSlimVerifying { provider.trust }
    private let storeRoot: String

    /// - Parameter storeRoot: where CoreSimulator keeps each simulator's launchd overrides (tests redirect it).
    public init(runner: any CommandRunner = ProcessCommandRunner(), provider: SimSlimProvider? = nil,
                storeRoot: String = "/private/var/tmp") {
        self.runner = runner
        self.provider = provider ?? SimSlimProvider(runner: runner)
        self.storeRoot = storeRoot
    }

    // MARK: - Catalog

    private struct UpstreamCategory: Decodable {
        struct Service: Decodable { let label: String }
        let id: String
        let name: String
        let downside: String?
        let approxMemoryMB: Int?
        let labels: [String]
        let alwaysEnabled: [Service]?
    }

    public func catalog() async -> Result<OptimizationCatalog, OptimizationToolProblem> {
        let installed: String?
        if case .found(let path) = provider.resolveExecutable() { installed = path } else { installed = nil }
        let identity: OptimizationToolIdentity
        let current = installed.flatMap(trust.identify)
        if let current { identity = current } else if let kept = trust.retained() { identity = kept } else {
            return .failure(installed == nil ? .notInstalled : .incompatible)
        }
        guard let exe = trust.verifiedCopy(identity, source: installed),
              case .success(let data) = await read(exe, ["profiles", "--json"], "simslim profiles --json") else { return .failure(.failed) }
        guard SimSlimTrust.sha256(data) == identity.catalogSHA256,
              let catalog = Self.parseCatalog(data, tool: identity, restoreOnly: current == nil) else { return .failure(.incompatible) }
        return .success(catalog)
    }

    static func parseCatalog(_ data: Data, tool: OptimizationToolIdentity, restoreOnly: Bool) -> OptimizationCatalog? {
        guard let raw = try? JSONDecoder().decode([UpstreamCategory].self, from: data), !raw.isEmpty,
              raw.allSatisfy({ SimSlimProvider.isValidCatalogID($0.id) && !$0.labels.isEmpty && $0.labels.allSatisfy(isValidLabel) })
        else { return nil }
        let always = Set(raw.flatMap { ($0.alwaysEnabled ?? []).map(\.label) })
        guard always.allSatisfy(isValidLabel) else { return nil }
        return OptimizationCatalog(tool: tool, restoreOnly: restoreOnly, categories: raw.map {
            OptimizationCategory(id: $0.id, name: $0.name, downside: $0.downside ?? "", approxMemoryMB: $0.approxMemoryMB,
                                 labels: $0.labels.filter { !always.contains($0) })
        }, alwaysEnabled: always.sorted())
    }

    /// launchd labels are reverse-DNS ASCII. A comma or a leading dash could change the meaning of an argument.
    static func isValidLabel(_ s: String) -> Bool {
        guard s.count <= 128, s.contains("."), let first = s.utf8.first, first != UInt8(ascii: "-") else { return false }
        return s.utf8.allSatisfy {
            ($0 >= 97 && $0 <= 122) || ($0 >= 65 && $0 <= 90) || ($0 >= 48 && $0 <= 57) || $0 == 46 || $0 == 45 || $0 == 95
        }
    }

    // MARK: - State

    private struct UpstreamStatus: Decodable {
        struct Dropped: Decodable { let labels: [String] }
        let managedDisabled: Int
        let booted: Bool
        let auto: Bool?
        let dropped: [Dropped]?
    }

    public func observe(udid: String, booted: Bool, catalog: OptimizationCatalog) async
        -> Result<OptimizationObservation, OptimizationToolProblem> {
        guard SimSlimProvider.canonicalUDID(udid) == udid else { return .failure(.unreadableState) }
        let stored: StoredOverrides
        switch Self.readStore(root: storeRoot, udid: udid) {
        case .some(let s): stored = s
        case nil: return .failure(.unreadableState)
        }
        let always = Set(catalog.alwaysEnabled)
        let fromStore = stored.off.intersection(catalog.labels)
        let observation = OptimizationObservation(
            disabled: fromStore, disabledAlwaysEnabled: stored.off.intersection(always),
            disabledOther: stored.off.subtracting(catalog.labels).subtracting(always),
            explicitlyEnabled: stored.on.intersection(catalog.labels.union(always)),
            enabledOther: stored.on.subtracting(catalog.labels).subtracting(always), booted: booted)
        guard booted else { return .success(observation) }
        // Booted: launchd itself is asked (through the tool); the stored overrides must tell the same story.
        guard let exe = trust.verifiedCopy(catalog.tool, source: nil) else { return .failure(.incompatible) }
        guard case .success(let data) = await read(exe, ["status", "--json", "--dropped", udid], "simslim status", timeout: .seconds(45)),
              let status = try? JSONDecoder().decode(UpstreamStatus.self, from: data), status.booted else {
            return .failure(.unreadableState)
        }
        if status.auto == true { return .failure(.managedByAuto) }
        let live = Set((status.dropped ?? []).flatMap(\.labels)).subtracting(always)
        guard live == fromStore else { return .failure(.contradictoryState) }
        return .success(observation)
    }

    struct StoredOverrides: Equatable {
        var off: Set<String> = []
        /// Overrides that say "enabled": the tool writes one for every service it turns on again.
        var on: Set<String> = []
    }

    /// The simulator's launchd override store; empty when it has none, nil when it cannot be
    /// trusted or read. `/private/var/tmp` is world-writable, so links and foreign owners are refused.
    static func readStore(root: String, udid: String) -> StoredOverrides? {
        let dir = open(root + "/com.apple.CoreSimulator.SimDevice." + udid, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { return errno == ENOENT ? StoredOverrides() : nil }
        defer { close(dir) }
        var st = stat()
        guard fstat(dir, &st) == 0, st.st_uid == geteuid() else { return nil }
        let fd = openat(dir, "disabled.plist", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return errno == ENOENT ? StoredOverrides() : nil }
        defer { close(fd) }
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == geteuid(), st.st_size <= maxStoreBytes else { return nil }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while data.count <= maxStoreBytes {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n < 0 { if errno == EINTR { continue } else { return nil } }
            if n == 0 { break }
            data.append(contentsOf: buffer[0..<n])
        }
        guard data.count <= maxStoreBytes,
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        var out = StoredOverrides()
        for (label, value) in plist {
            // An override of another shape cannot be recorded or compared, so nothing is decided from this store.
            guard let off = value as? Bool else { return nil }
            if off { out.off.insert(label) } else { out.on.insert(label) }
        }
        return out
    }

    // MARK: - Change

    /// Fixed argv for a wanted state. Always an explicit `--keep` list (never a category), so that the result does
    /// not depend on how the tool groups services. An empty target is `off`.
    static func arguments(udid: String, target: Set<String>, catalog: OptimizationCatalog) -> [String]? {
        guard SimSlimProvider.canonicalUDID(udid) == udid, target.isSubset(of: catalog.labels) else { return nil }
        if target.isEmpty { return ["off", "--preserve-boot-state", udid] }
        let keep = catalog.labels.subtracting(target).sorted()
        return ["on", "--preserve-boot-state"] + (keep.isEmpty ? [] : ["--keep", keep.joined(separator: ",")]) + [udid]
    }

    public func apply(udid: String, target: Set<String>, catalog: OptimizationCatalog) async -> OptimizationToolRun {
        // The private copy is hashed again here: the last step before the tool starts.
        guard let argv = Self.arguments(udid: udid, target: target, catalog: catalog),
              let exe = trust.verifiedCopy(catalog.tool, source: nil) else { return .notStarted }
        let label = "simslim " + argv[0]
        do {
            let r = try await runner.run(CommandSpec(executablePath: exe, arguments: argv, label: label, timeout: Self.mutationTimeout,
                                                     maxStdoutBytes: 256 * 1024, maxStderrBytes: 64 * 1024))
            if r.succeeded { return .finished }
            if case .exited = r.termination { return .failed }
            return .interrupted
        } catch let e as CommandError {
            if case .spawnFailed = e { return .notStarted }
            return .interrupted
        } catch {
            return .interrupted
        }
    }

    private func read(_ exe: String, _ argv: [String], _ label: String, timeout: Duration = .seconds(10)) async -> Result<Data, OptimizationToolProblem> {
        guard let r = try? await runner.run(CommandSpec(executablePath: exe, arguments: argv, label: label, timeout: timeout,
                                                        maxStdoutBytes: 2 * 1024 * 1024, maxStderrBytes: 16 * 1024)),
              r.succeeded, !r.stdoutTruncated, !r.stdout.isEmpty else { return .failure(.failed) }
        return .success(r.stdout)
    }
}
