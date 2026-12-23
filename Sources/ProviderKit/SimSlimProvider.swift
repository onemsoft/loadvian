import Foundation
import SRMCore

/// Read-only integration with SimSlim (MobAI-App/simslim, MIT). SimSlim is NOT bundled and NOT
/// installed by loadvian. The version follows from the file's verified digest (M9-R1, D-220); a file that is not a
/// verified release is never executed. Only `profiles --json` and `doctor --list --json` are run here: they print
/// static catalogs and do not contact simulators (verified in upstream v0.16.0 source).
public struct SimSlimProvider: OptimizationProvider {
    public let providerID = "simslim"
    public let displayName = "SimSlim"
    public static let testedMajorMinor = (major: 0, minor: 16)
    public static let testedRange = "0.16.0"
    public static let disabledMutationReason = "mutation_disabled_phase_02"
    public static let approvalRequiredReason = "user_approval_required"
    public static let disabledDeviceReadReason = "device_read_pending_validation"

    private let runner: any CommandRunner
    private let candidates: [String]
    private let isExecutable: @Sendable (String) -> Bool
    private let homeDirectory: String
    let trust: any SimSlimVerifying

    /// - Parameters:
    ///   - configuredPath: optional absolute path chosen by the user; relative paths are rejected.
    ///   - candidates: explicit absolute locations; PATH is never searched.
    public init(runner: any CommandRunner = ProcessCommandRunner(), configuredPath: String? = nil,
                candidates: [String]? = nil, homeDirectory: String = NSHomeDirectory(), trust: any SimSlimVerifying = SimSlimTrust(),
                isExecutable: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) {
        self.runner = runner
        self.trust = trust
        self.homeDirectory = homeDirectory
        self.isExecutable = isExecutable
        var list: [String] = []
        if let configuredPath { list.append(configuredPath) }
        list += candidates ?? ["/opt/homebrew/bin/simslim", "/usr/local/bin/simslim",
                               (homeDirectory as NSString).appendingPathComponent("go/bin/simslim")]
        self.candidates = list
    }

    // MARK: - Executable resolution

    enum Resolution: Equatable {
        case found(String)
        case notFound
        case rejected(String)
    }

    func resolveExecutable() -> Resolution {
        for c in candidates {
            guard c.hasPrefix("/"), !c.contains("/../"), !c.hasSuffix("/..") else { return .rejected("executable path must be absolute") }
            guard (c as NSString).lastPathComponent == "simslim" else { return .rejected("executable must be named simslim") }
            if isExecutable(c) { return .found(c) }
        }
        return .notFound
    }

    func sanitized(_ path: String) -> String {
        path.hasPrefix(homeDirectory + "/") ? "~" + path.dropFirst(homeDirectory.count) : path
    }

    // MARK: - Commands (fixed argv, no user input)

    enum Command: CaseIterable {
        case profiles, featureList

        var arguments: [String] {
            switch self {
            case .profiles: ["profiles", "--json"]
            case .featureList: ["doctor", "--list", "--json"]
            }
        }

        var label: String {
            switch self {
            case .profiles: "simslim profiles --json"
            case .featureList: "simslim doctor --list --json"
            }
        }

        func spec(executable: String) -> CommandSpec {
            CommandSpec(executablePath: executable, arguments: arguments, label: label, timeout: .seconds(10),
                        maxStdoutBytes: 2 * 1024 * 1024, maxStderrBytes: 16 * 1024)
        }
    }

    // MARK: - Status

    public func status(includeCatalog: Bool) async -> ProviderStatus {
        var errors: [DiagnosticError] = []
        var notes = [
            "SimSlim is an optional, separately installed tool; loadvian never installs, bundles or updates it.",
            "Phase 02 integration is read-only: optimize/restore/watch/disk-clean/clone are disabled.",
        ]
        let executable: String
        switch resolveExecutable() {
        case .found(let path): executable = path
        case .notFound:
            return makeStatus(.notInstalled, executable: nil, version: nil, compatibility: .unknown, errors: [
                DiagnosticError(code: .providerUnavailable, message: "simslim not found in the known install locations")
            ], notes: notes)
        case .rejected(let why):
            return makeStatus(.error, executable: nil, version: nil, compatibility: .unknown,
                              errors: [DiagnosticError(code: .usage, message: why)], notes: notes)
        }

        guard let identity = trust.identify(executable) else {
            errors.append(DiagnosticError(code: .providerIncompatible,
                                          message: "the installed simslim is not the verified release \(Self.testedRange)"))
            notes.append("A file that is not a verified release is never executed, not even to ask for its version.")
            return makeStatus(.incompatible, executable: executable, version: nil, compatibility: .unknown, errors: errors, notes: notes)
        }

        var categories: [ProviderCategory]?
        var features: [ProviderFeature]?
        if includeCatalog, let verified = trust.verifiedCopy(identity, source: executable) {
            switch await run(.profiles, verified) {
            case .success(let data) where SimSlimTrust.sha256(data) != identity.catalogSHA256:
                errors.append(DiagnosticError(code: .invalidOutput, message: "SimSlim profiles are not the verified catalog"))
            case .success(let data):
                switch Self.parseCategories(data) {
                case .success(let c): categories = c
                case .failure(let e): errors.append(e)
                }
            case .failure(let e): errors.append(e)
            }
            switch await run(.featureList, verified) {
            case .success(let data):
                switch Self.parseFeatures(data) {
                case .success(let f): features = f
                case .failure(let e): errors.append(e)
                }
            case .failure(let e): errors.append(e)
            }
        } else if includeCatalog {
            errors.append(DiagnosticError(code: .providerUnavailable, message: "no verified private copy of simslim could be made"))
        }
        var s = makeStatus(.available, executable: executable, version: identity.version, compatibility: .tested,
                           errors: errors, notes: notes)
        s.categories = categories
        s.features = features
        return s
    }

    private func makeStatus(_ availability: ProviderAvailability, executable: String?, version: String?,
                            compatibility: VersionCompatibility, errors: [DiagnosticError], notes: [String]) -> ProviderStatus {
        ProviderStatus(providerID: providerID, displayName: displayName, availability: availability,
                       executable: executable.map(sanitized), version: version, testedVersionRange: Self.testedRange,
                       compatibility: compatibility, readOnly: true,
                       capabilities: Self.capabilities(available: availability == .available),
                       categories: nil, features: nil, errors: errors, notes: notes)
    }

    public static func capabilities(available: Bool) -> [OperationCapability] {
        ProviderOperation.allCases.map { op in
            // M9: only through `loadvian optimize` or the app, after the user's approval; never through this status.
            if op == .optimize || op == .restore {
                return OperationCapability(operation: op, enabled: false, disabledReason: approvalRequiredReason)
            }
            if op.mutates { return OperationCapability(operation: op, enabled: false, disabledReason: disabledMutationReason) }
            switch op {
            case .version, .listProfiles, .listFeatures:
                return OperationCapability(operation: op, enabled: available, disabledReason: "provider_unavailable")
            default:
                // Per-device reads talk to CoreSimulator; deferred until validated on a booted device.
                return OperationCapability(operation: op, enabled: false, disabledReason: disabledDeviceReadReason)
            }
        }
    }

    private func run(_ command: Command, _ executable: String) async -> Result<Data, DiagnosticError> {
        do {
            let r = try await runner.run(command.spec(executable: executable))
            guard r.succeeded else {
                return .failure(DiagnosticError(code: .commandFailed, message: "\(command.label) failed",
                                                context: ["termination": "\(r.termination)"]))
            }
            if r.stdoutTruncated {
                return .failure(DiagnosticError(code: .outputTruncated, message: "\(command.label) output too large"))
            }
            guard !r.stdout.isEmpty else {
                return .failure(DiagnosticError(code: .emptyOutput, message: "\(command.label) printed nothing"))
            }
            return .success(r.stdout)
        } catch let e as CommandError {
            return .failure(e.diagnostic())
        } catch {
            return .failure(DiagnosticError(code: .internalError, message: "\(command.label) failed unexpectedly"))
        }
    }

    // MARK: - Parsing

    /// Parses `simslim <version>` (upstream prints `simslim %s`; dev builds print `simslim dev`).
    public static func parseVersion(_ text: String) -> String? {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let parts = line.split(separator: " ")
        guard parts.count == 2, parts[0] == "simslim" else { return nil }
        var v = String(parts[1])
        if v.hasPrefix("v") { v.removeFirst() }
        guard v.count <= 32, v.allSatisfy({ $0.isNumber || $0 == "." || $0 == "-" || $0.isLetter }) else { return nil }
        return v
    }

    static func numericVersion(_ v: String) -> (Int, Int, Int)? {
        let core = v.split(separator: "-").first ?? ""
        let n = core.split(separator: ".").map { Int($0) }
        guard n.count == 3, let a = n[0], let b = n[1], let c = n[2] else { return nil }
        return (a, b, c)
    }

    public static func compatibility(of version: String?) -> VersionCompatibility {
        guard let version, let n = numericVersion(version) else { return .unknown }
        let (major, minor) = (n.0, n.1)
        let tested = testedMajorMinor
        if (major, minor) == (tested.major, tested.minor) { return .tested }
        return (major, minor) > (tested.major, tested.minor) ? .untestedNewer : .untestedOlder
    }

    private struct UpstreamCategory: Decodable {
        let id: String
        let name: String
        let description: String?
        let downside: String?
        let approxMemoryMB: Int?
        let labels: [String]?
    }

    private struct UpstreamFeature: Decodable {
        let id: String
        let name: String
        let labels: [String]?
    }

    public static func parseCategories(_ data: Data) -> Result<[ProviderCategory], DiagnosticError> {
        do {
            let raw = try JSONDecoder().decode([UpstreamCategory].self, from: data)
            guard !raw.isEmpty else { return .failure(DiagnosticError(code: .emptyOutput, message: "no SimSlim categories")) }
            let valid = raw.filter { isValidCatalogID($0.id) }
            guard valid.count == raw.count else {
                return .failure(DiagnosticError(code: .invalidOutput, message: "unexpected SimSlim category identifier"))
            }
            return .success(valid.map {
                ProviderCategory(id: $0.id, name: $0.name, description: $0.description ?? "", downside: $0.downside ?? "",
                                 approxMemoryMB: $0.approxMemoryMB, labelCount: $0.labels?.count ?? 0)
            })
        } catch {
            return .failure(DiagnosticError(code: .invalidOutput, message: "SimSlim profiles JSON did not match the expected shape"))
        }
    }

    public static func parseFeatures(_ data: Data) -> Result<[ProviderFeature], DiagnosticError> {
        do {
            let raw = try JSONDecoder().decode([UpstreamFeature].self, from: data)
            guard raw.allSatisfy({ isValidCatalogID($0.id) }) else {
                return .failure(DiagnosticError(code: .invalidOutput, message: "unexpected SimSlim feature identifier"))
            }
            return .success(raw.map { ProviderFeature(id: $0.id, name: $0.name, labels: $0.labels ?? []) })
        } catch {
            return .failure(DiagnosticError(code: .invalidOutput, message: "SimSlim doctor --list JSON did not match the expected shape"))
        }
    }

    /// Catalog ids are short lower-case ASCII words with dashes (for example `icloud`, `app-store`).
    public static func isValidCatalogID(_ id: String) -> Bool {
        guard let first = id.utf8.first, first >= 97, first <= 122 else { return false }
        return id.count <= 32 && id.utf8.allSatisfy { ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 45 }
    }

    // MARK: - Runtime gate

    /// Upstream v0.16.0 gate: persistent overrides need iOS/tvOS 18.5+, watchOS 11.5+, visionOS 2.5+.
    /// Older runtimes can only be slimmed for the current boot session (`--no-reboot`).
    public static func persistence(platform: String?, version: String?) -> RuntimePersistence {
        guard let platform, let version else { return .unknown }
        let minimum: (Int, Int)
        switch platform {
        case "iOS", "tvOS": minimum = (18, 5)
        case "watchOS": minimum = (11, 5)
        case "visionOS", "xrOS": minimum = (2, 5)
        default: return .unsupported
        }
        let parts = version.split(separator: ".").map { Int($0) }
        guard parts.count >= 2, let major = parts[0], let minor = parts[1] else { return .unknown }
        return (major, minor) >= minimum ? .persistent : .sessionOnly
    }

    // MARK: - Plans (data only)

    public func optimizationPlan(udid: String, keepCategories: [String], runtimePlatform: String?,
                                 runtimeVersion: String?, catalog: [ProviderCategory]) -> Result<OptimizationPlan, DiagnosticError> {
        guard let canonical = Self.canonicalUDID(udid) else {
            return .failure(DiagnosticError(code: .invalidIdentifier, message: "not a simulator UDID"))
        }
        guard !catalog.isEmpty else {
            return .failure(DiagnosticError(code: .providerUnavailable, message: "SimSlim category catalog unavailable"))
        }
        let known = Set(catalog.map(\.id))
        let keep = Array(Set(keepCategories)).sorted()
        if let bad = keep.first(where: { !known.contains($0) || !Self.isValidCatalogID($0) }) {
            return .failure(DiagnosticError(code: .usage, message: "unknown SimSlim category '\(DiagnosticSanitizer(maxCharacters: 32).sanitize(bad))'"))
        }
        let disable = catalog.map(\.id).filter { !keep.contains($0) }
        let persistence = Self.persistence(platform: runtimePlatform, version: runtimeVersion)
        var preview = ["simslim", "on"]
        if !keep.isEmpty { preview += ["--except", keep.joined(separator: ",")] }
        if persistence == .sessionOnly { preview.append("--no-reboot") }
        preview.append(canonical)
        var warnings = ["Not executable in Phase 02: requires separate Product Owner authorization.",
                        "Reboots the simulator unless --no-reboot is used; never applied to user-owned devices without authorization."]
        if persistence == .sessionOnly { warnings.append("Runtime cannot persist overrides: slimming is lost at the next reboot.") }
        if persistence == .unknown || persistence == .unsupported { warnings.append("Runtime persistence could not be determined.") }
        return .success(OptimizationPlan(
            providerID: providerID, udid: canonical, disableCategories: disable, keepCategories: keep,
            persistence: persistence,
            upstreamEstimateNote: "Upstream approxMemoryMB values are iOS 26.5 clean-boot medians; not additive.",
            upstreamCommandPreview: preview, requiresAuthorization: true, executable: false, warnings: warnings))
    }

    public func restorationPlan(udid: String) -> Result<RestorationPlan, DiagnosticError> {
        guard let canonical = Self.canonicalUDID(udid) else {
            return .failure(DiagnosticError(code: .invalidIdentifier, message: "not a simulator UDID"))
        }
        return .success(RestorationPlan(
            providerID: providerID, udid: canonical, upstreamCommandPreview: ["simslim", "off", canonical],
            requiresAuthorization: true, executable: false,
            warnings: ["Not executable in Phase 02.", "Restoration reboots a booted simulator."]))
    }

    /// Strict UDID validation: 8-4-4-4-12 ASCII hex, returned upper-case.
    public static func canonicalUDID(_ s: String) -> String? {
        guard s.utf8.count == 36 else { return nil }
        let found = UDIDLike.uuids(in: s)
        return found.count == 1 && found[0] == s.uppercased() ? found[0] : nil
    }
}

/// Minimal UUID scanner (kept local so ProviderKit does not depend on HostIntelKit).
enum UDIDLike {
    static func uuids(in text: String) -> [String] {
        let b = Array(text.utf8)
        guard b.count == 36 else { return [] }
        for (i, c) in b.enumerated() {
            if [8, 13, 18, 23].contains(i) {
                if c != UInt8(ascii: "-") { return [] }
            } else if !((c >= 48 && c <= 57) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102)) {
                return []
            }
        }
        return [text.uppercased()]
    }
}
