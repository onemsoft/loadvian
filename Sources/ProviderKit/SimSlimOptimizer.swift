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
/// shell, no user text. Changing a simulator needs the tested 0.16.x; restoring is also allowed with the
/// source-reviewed 0.17 and 0.18, so that a tool update never strands an optimized simulator.
public struct SimSlimOptimizer: SimulatorOptimizationTool {
    public static let restoreReviewedMinors = 16...18
    /// Above the tool's own 10-minute limit, so it normally ends (and cleans up) by itself.
    static let mutationTimeout = Duration.seconds(12 * 60)
    static let maxStoreBytes = 1024 * 1024

    private let provider: SimSlimProvider
    private let runner: any CommandRunner
    private let storeRoot: String

    /// - Parameter storeRoot: where CoreSimulator keeps each simulator's launchd overrides (tests redirect it).
    public init(runner: any CommandRunner = ProcessCommandRunner(), provider: SimSlimProvider? = nil,
                storeRoot: String = "/private/var/tmp") {
        self.runner = runner
        self.provider = provider ?? SimSlimProvider(runner: runner)
        self.storeRoot = storeRoot
    }

    public static func canOptimize(version: String) -> Bool { SimSlimProvider.compatibility(of: version) == .tested }

    public static func canRestore(version: String) -> Bool {
        guard let v = SimSlimProvider.numericVersion(version) else { return false }
        return v.0 == 0 && restoreReviewedMinors.contains(v.1)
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
        guard case .found(let exe) = provider.resolveExecutable() else { return .failure(.notInstalled) }
        guard case .success(let v) = await read(exe, ["--version"], "simslim --version"),
              let version = SimSlimProvider.parseVersion(String(decoding: v, as: UTF8.self)) else { return .failure(.failed) }
        guard Self.canRestore(version: version) else { return .failure(.incompatible) }
        guard case .success(let data) = await read(exe, ["profiles", "--json"], "simslim profiles --json") else {
            return .failure(.failed)
        }
        guard let catalog = Self.parseCatalog(data, version: version) else { return .failure(.incompatible) }
        return .success(catalog)
    }

    static func parseCatalog(_ data: Data, version: String) -> OptimizationCatalog? {
        guard let raw = try? JSONDecoder().decode([UpstreamCategory].self, from: data), !raw.isEmpty,
              raw.allSatisfy({ SimSlimProvider.isValidCatalogID($0.id) && !$0.labels.isEmpty && $0.labels.allSatisfy(isValidLabel) })
        else { return nil }
        let always = Set(raw.flatMap { ($0.alwaysEnabled ?? []).map(\.label) })
        guard always.allSatisfy(isValidLabel) else { return nil }
        return OptimizationCatalog(providerVersion: version, categories: raw.map {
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
        let stored: Set<String>
        switch Self.readStore(root: storeRoot, udid: udid) {
        case .some(let s): stored = s
        case nil: return .failure(.unreadableState)
        }
        let always = Set(catalog.alwaysEnabled)
        let fromStore = stored.intersection(catalog.labels)
        guard booted else {
            return .success(OptimizationObservation(disabled: fromStore, disabledAlwaysEnabled: stored.intersection(always), booted: false))
        }
        // Booted: launchd itself is asked (through the tool); the stored overrides must tell the same story.
        guard case .found(let exe) = provider.resolveExecutable() else { return .failure(.notInstalled) }
        guard case .success(let data) = await read(exe, ["status", "--json", "--dropped", udid], "simslim status", timeout: .seconds(45)),
              let status = try? JSONDecoder().decode(UpstreamStatus.self, from: data), status.booted else {
            return .failure(.unreadableState)
        }
        if status.auto == true { return .failure(.managedByAuto) }
        let live = Set((status.dropped ?? []).flatMap(\.labels)).subtracting(always)
        guard live == fromStore else { return .failure(.contradictoryState) }
        return .success(OptimizationObservation(disabled: live, disabledAlwaysEnabled: stored.intersection(always), booted: true))
    }

    /// Disabled labels in the simulator's launchd override store; empty when it has none, nil when it cannot be
    /// trusted or read. `/private/var/tmp` is world-writable, so links and foreign owners are refused.
    static func readStore(root: String, udid: String) -> Set<String>? {
        let dir = open(root + "/com.apple.CoreSimulator.SimDevice." + udid, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { return errno == ENOENT ? [] : nil }
        defer { close(dir) }
        var st = stat()
        guard fstat(dir, &st) == 0, st.st_uid == geteuid() else { return nil }
        let fd = openat(dir, "disabled.plist", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return errno == ENOENT ? [] : nil }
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
        return Set(plist.compactMap { ($0.value as? Bool) == true ? $0.key : nil })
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
        guard case .found(let exe) = provider.resolveExecutable(),
              let argv = Self.arguments(udid: udid, target: target, catalog: catalog),
              // The binary may have been updated since the preview: the approved catalog must still apply.
              case .success(let v) = await read(exe, ["--version"], "simslim --version"),
              SimSlimProvider.parseVersion(String(decoding: v, as: UTF8.self)) == catalog.providerVersion else { return .notStarted }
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
