import Darwin
import Foundation

// M8-C (D-180, Q-055 restricted): conservative, metadata-only project attribution.
//
// Evidence is limited to directory *names* of per-project containers that providers key by a lossy
// encoding of the working directory. Names are compared in memory only and are never reported or
// persisted. No transcript, database, `workspace.json` or rollout is read, so no mapping can be
// `verified`: a unique encoded-name match is at most `probable`.

public enum AIAttributionState: String, Sendable, Hashable, Codable, CaseIterable {
    /// Not produced in M8-C: no permitted evidence source proves ownership (Q-055 stays open).
    case verified
    /// Encoded directory name matches exactly one registered project.
    case probable
    /// Provider-global data that serves several projects by location (databases, caches, extensions, binaries).
    case shared
    /// Per-project or per-session data whose project cannot be determined without reading content, or
    /// whose encoded name matches no registered project or several of them.
    case unattributed
    /// Roots that could not be measured (bytes unknown).
    case inaccessible
}

/// How a container identifies its project.
public enum AIAttributionContainerKind: Sendable, Hashable, Codable {
    /// Child directory names are the working directory with non-alphanumerics replaced (lossy).
    case encodedProjectNames
    /// Per-project or per-session data keyed by opaque identifiers or only resolvable from content.
    case opaque(reason: String)
}

public struct AIAttributionContainer: Sendable, Hashable, Codable {
    public var rootID: String
    /// Group key of the container (`""` is the root itself).
    public var groupKey: String
    public var kind: AIAttributionContainerKind
}

public enum AIAttributionCatalog {
    public static let containers: [AIAttributionContainer] = [
        .init(rootID: "claude-home", groupKey: "projects", kind: .encodedProjectNames),
        .init(rootID: "claude-cli-cache", groupKey: "", kind: .encodedProjectNames),
        .init(rootID: "cursor-home", groupKey: "projects", kind: .encodedProjectNames),
        .init(rootID: "claude-home", groupKey: "file-history", kind: .opaque(reason: "session_identifier")),
        .init(rootID: "claude-home", groupKey: "todos", kind: .opaque(reason: "session_identifier")),
        .init(rootID: "claude-home", groupKey: "tasks", kind: .opaque(reason: "session_identifier")),
        .init(rootID: "claude-home", groupKey: "plans", kind: .opaque(reason: "session_identifier")),
        .init(rootID: "claude-home", groupKey: "sessions", kind: .opaque(reason: "session_identifier")),
        .init(rootID: "claude-home", groupKey: "shell-snapshots", kind: .opaque(reason: "session_identifier")),
        .init(rootID: "claude-home", groupKey: "history.jsonl", kind: .opaque(reason: "content_read_required")),
        .init(rootID: "claude-desktop-support", groupKey: "claude-code-sessions", kind: .opaque(reason: "session_identifier")),
        .init(rootID: "claude-desktop-support", groupKey: "local-agent-mode-sessions", kind: .opaque(reason: "session_identifier")),
        .init(rootID: "cursor-support", groupKey: "User/workspaceStorage", kind: .opaque(reason: "workspace_hash")),
        .init(rootID: "cursor-support", groupKey: "snapshots", kind: .opaque(reason: "workspace_hash")),
        .init(rootID: "cursor-support", groupKey: "User/History", kind: .opaque(reason: "content_read_required")),
        .init(rootID: "cursor-home", groupKey: "plans", kind: .opaque(reason: "content_read_required")),
        .init(rootID: "codex-home", groupKey: "sessions", kind: .opaque(reason: "content_read_required")),
        .init(rootID: "codex-home", groupKey: "archived_sessions", kind: .opaque(reason: "content_read_required")),
        .init(rootID: "codex-home", groupKey: "worktrees", kind: .opaque(reason: "content_read_required")),
        .init(rootID: "codex-home", groupKey: "history.jsonl", kind: .opaque(reason: "content_read_required")),
    ]

    /// Group keys the traversal must split one level deeper (per-project containers) for a root.
    public static func expandedGroupKeys(rootID: String) -> Set<String> {
        Set(containers.filter { $0.rootID == rootID && $0.kind == .encodedProjectNames }.map(\.groupKey))
    }

    /// The container a group key belongs to, and the child name for encoded containers.
    static func locate(rootID: String, key: String) -> (container: AIAttributionContainer, child: String?)? {
        for c in containers where c.rootID == rootID {
            switch c.kind {
            case .encodedProjectNames:
                if c.groupKey.isEmpty {
                    return key.isEmpty ? (c, nil) : (c, key.split(separator: "/").first.map(String.init))
                }
                if key == c.groupKey { return (c, nil) }
                if key.hasPrefix(c.groupKey + "/") {
                    let rest = key.dropFirst(c.groupKey.count + 1)
                    return (c, rest.split(separator: "/").first.map(String.init))
                }
            case .opaque:
                if AIRootPolicy.isSameOrDescendant(key, of: c.groupKey) { return (c, nil) }
            }
        }
        return nil
    }
}

/// Lossy comparison key shared by the observed provider encodings: every character that is not an
/// ASCII letter or digit becomes `-`. It is coarser than (or equal to) each provider's own encoding,
/// so it can only find *more* collisions, never fewer.
public enum AIProjectNameEncoding {
    public static func comparisonKey(_ s: String) -> String {
        String(s.unicodeScalars.map { c -> Character in
            (c.isASCII && (CharacterSet.alphanumerics.contains(c))) ? Character(c) : "-"
        })
    }
}

/// A registered project as attribution sees it. `rootPath` is used in memory only and never encoded.
public struct AIRegisteredProject: Sendable, Hashable, Codable {
    public var id: String
    public var displayName: String
    public var provider: AIProviderFamily?
    public var registeredAt: Date
    public var rootPath: String
    /// Result of an `lstat` of the root at observation time (metadata only; never traversed).
    public var rootAvailability: AIProjectRootAvailability

    enum CodingKeys: String, CodingKey { case id, displayName, provider, registeredAt, rootAvailability }

    public init(id: String, displayName: String, provider: AIProviderFamily?, registeredAt: Date, rootPath: String,
                rootAvailability: AIProjectRootAvailability) {
        self.id = id
        self.displayName = displayName
        self.provider = provider
        self.registeredAt = registeredAt
        self.rootPath = rootPath
        self.rootAvailability = rootAvailability
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        displayName = try c.decode(String.self, forKey: .displayName)
        provider = try c.decodeIfPresent(AIProviderFamily.self, forKey: .provider)
        registeredAt = try c.decode(Date.self, forKey: .registeredAt)
        rootAvailability = try c.decode(AIProjectRootAvailability.self, forKey: .rootAvailability)
        rootPath = ""
    }

    var comparisonKey: String { AIProjectNameEncoding.comparisonKey(rootPath) }
}

public enum AIProjectRootAvailability: String, Sendable, Hashable, Codable {
    case available
    /// Not present now: possibly moved, renamed, deleted or on an unmounted volume.
    case unavailable
    case inaccessible
    case notDirectory = "not_directory"

    /// `lstat` only: the directory is never opened or listed.
    public static func observe(_ path: String) -> AIProjectRootAvailability {
        var st = stat()
        guard lstat(path, &st) == 0 else {
            return errno == ENOENT || errno == ENOTDIR ? .unavailable : .inaccessible
        }
        return (st.st_mode & S_IFMT) == S_IFDIR ? .available : .notDirectory
    }
}

/// Descriptive evidence about a registered project's provider data (D-180 §14). Never a cleanup signal.
public enum AIWorkspaceObservation: String, Sendable, Hashable, Codable {
    case recentlyModified = "recently_modified"
    case notModifiedWithinRange = "not_modified_within_range"
    case rootUnavailable = "registered_root_unavailable"
    case possibleHistoricalWorkspace = "possible_historical_workspace"
    case ambiguousOwnership = "ambiguous_ownership"
    case unknownActivity = "unknown_activity"
}

public struct AIAttributionAmount: Sendable, Hashable, Codable {
    public var allocatedBytes: UInt64 = 0
    public var logicalBytes: UInt64 = 0
    public var files = 0
    /// Aggregated provider groups (names are never reported).
    public var entries = 0

    public init() {}

    mutating func add(_ t: GroupTally) {
        allocatedBytes = allocatedBytes.addingReportingOverflow(t.allocatedBytes).overflow ? .max : allocatedBytes + t.allocatedBytes
        logicalBytes = logicalBytes.addingReportingOverflow(t.logicalBytes).overflow ? .max : logicalBytes + t.logicalBytes
        files += t.stats.files
        entries += 1
    }

    mutating func add(_ o: AIAttributionAmount) {
        allocatedBytes = allocatedBytes.addingReportingOverflow(o.allocatedBytes).overflow ? .max : allocatedBytes + o.allocatedBytes
        logicalBytes = logicalBytes.addingReportingOverflow(o.logicalBytes).overflow ? .max : logicalBytes + o.logicalBytes
        files += o.files
        entries += o.entries
    }
}

public struct AIStateAmount: Sendable, Hashable, Codable {
    public var state: AIAttributionState
    public var amount: AIAttributionAmount
    /// Measured roots that could not be scanned (bytes unknown); only for `inaccessible`.
    public var roots: Int
    public var reasons: [String]
}

public struct AIProjectAttribution: Sendable, Hashable, Codable {
    public var projectID: String
    public var displayName: String
    public var state: AIAttributionState
    public var amount: AIAttributionAmount
    public var families: [AIProviderFamily]
    /// Machine-readable reasons (for example `lossy_encoded_name_match`).
    public var reasons: [String]
    public var confidenceLimitation: String?
    public var rootAvailability: AIProjectRootAvailability
    /// Age bucket of the newest modification seen in the attributed provider data (not last use).
    public var newestModification: ModificationAgeBucket?
    public var observations: [AIWorkspaceObservation]
}

public struct AIFamilyAttribution: Sendable, Hashable, Codable {
    public var family: AIProviderFamily
    public var complete: Bool
    public var states: [AIStateAmount]
}

public struct AIAttributionReport: Sendable, Hashable, Codable {
    /// False when no project registry was loaded (scan without a state directory).
    public var evaluated: Bool
    public var registeredProjects: Int
    /// Fingerprint of the registrations attribution used (project-level growth needs it unchanged).
    public var registryFingerprint: String
    public var families: [AIFamilyAttribution]
    public var projects: [AIProjectAttribution]
    /// Encoded names matched by more than one registered project (kept out of every project total).
    public var collisions: Int
    /// Days without modification after which `not_modified_within_range` is reported.
    public var inactivityRangeDays: Int
    public var limitations: [String]

    public static let standardLimitations = [
        "verified_attribution_unsupported_q055",
        "encoded_names_are_lossy",
        "modification_age_is_not_last_use",
        "shared_bytes_never_assigned_to_projects",
    ]
}

public enum AIAttributionEngine {
    public static let defaultInactivityRangeDays = 90
    static let probableLimitation = "lossy directory-name encoding; another (unregistered) directory can produce the same name"

    public static func registryFingerprint(_ projects: [AIRegisteredProject]) -> String {
        AIStableHash.hex(projects.sorted { $0.id < $1.id }.map { "\($0.id)=\($0.comparisonKey)" }.joined(separator: "\n"))
    }

    /// Assigns every scanned group to exactly one state; bytes are never counted twice.
    /// - projects: nil when no registry is loaded (everything per-project is then unattributed).
    public static func attribute(roots: [AIResolvedRoot], scans: [String: TreeScanResult],
                                 families: [AIProviderFamily], familyComplete: [AIProviderFamily: Bool],
                                 projects: [AIRegisteredProject]?, reference: Date,
                                 inactivityRangeDays: Int = defaultInactivityRangeDays) -> AIAttributionReport {
        let registered = projects ?? []
        var byKey: [String: [AIRegisteredProject]] = [:]
        for p in registered { byKey[p.comparisonKey, default: []].append(p) }

        var stateAmounts: [AIProviderFamily: [AIAttributionState: AIAttributionAmount]] = [:]
        var stateReasons: [AIProviderFamily: [AIAttributionState: Set<String>]] = [:]
        var inaccessibleRoots: [AIProviderFamily: Int] = [:]
        var perProject: [String: (amount: AIAttributionAmount, families: Set<AIProviderFamily>, newest: Double?)] = [:]
        var collidingProjects: Set<String> = []
        var collisions = 0

        for root in roots where families.contains(root.spec.family) {
            let fam = root.spec.family
            switch root.resolution {
            case .resolved:
                guard let r = scans[root.spec.id] else { continue }
                for (key, tally) in r.groups {
                    var state = AIAttributionState.shared
                    var reason = "provider_global_location"
                    if let (container, child) = AIAttributionCatalog.locate(rootID: root.spec.id, key: key) {
                        switch container.kind {
                        case .opaque(let why):
                            state = .unattributed
                            reason = why
                        case .encodedProjectNames:
                            state = .unattributed
                            if let child, key != TreeScanResult.otherGroupKey() {
                                let matches = byKey[AIProjectNameEncoding.comparisonKey(child)] ?? []
                                if matches.count == 1, let p = matches.first {
                                    state = .probable
                                    reason = "lossy_encoded_name_match"
                                    var acc = perProject[p.id] ?? (AIAttributionAmount(), [], nil)
                                    acc.amount.add(tally)
                                    acc.families.insert(fam)
                                    if let m = tally.newestModification { acc.newest = max(acc.newest ?? m, m) }
                                    perProject[p.id] = acc
                                } else if matches.count > 1 {
                                    reason = "encoding_collision"
                                    collisions += 1
                                    collidingProjects.formUnion(matches.map(\.id))
                                } else {
                                    reason = projects == nil ? "registry_not_loaded" : "no_registered_project"
                                }
                            } else {
                                reason = "container_level_data"
                            }
                        }
                    }
                    stateAmounts[fam, default: [:]][state, default: AIAttributionAmount()].add(tally)
                    stateReasons[fam, default: [:]][state, default: []].insert(reason)
                }
            case .symbolicLink, .notCanonical, .unexpectedType, .inaccessible:
                inaccessibleRoots[fam, default: 0] += 1
                stateReasons[fam, default: [:]][.inaccessible, default: []].insert("root_" + root.resolution.rawValue)
            case .missing, .duplicate:
                continue
            }
        }

        let familyReports = families.sorted().map { fam in
            AIFamilyAttribution(family: fam, complete: familyComplete[fam] ?? false, states: AIAttributionState.allCases.map { s in
                AIStateAmount(state: s, amount: stateAmounts[fam]?[s] ?? AIAttributionAmount(),
                              roots: s == .inaccessible ? inaccessibleRoots[fam] ?? 0 : 0,
                              reasons: (stateReasons[fam]?[s] ?? []).sorted())
            })
        }

        let ref = reference.timeIntervalSince1970
        let projectReports = registered.sorted { ($0.displayName, $0.id) < ($1.displayName, $1.id) }.map { p in
            let acc = perProject[p.id]
            var obs: [AIWorkspaceObservation] = []
            var reasons: [String] = []
            let newest = acc?.newest.map { ModificationAgeBucket.bucket(modification: $0, reference: ref) }
            if collidingProjects.contains(p.id) {
                obs.append(.ambiguousOwnership)
                reasons.append("encoding_collision_excluded")
            }
            if p.rootAvailability != .available { obs.append(.rootUnavailable) }
            if let m = acc?.newest, m.isFinite, m <= ref {
                let days = Int(((ref - m) / 86_400).rounded(.down))
                if days <= 30 { obs.append(.recentlyModified) }
                if days > inactivityRangeDays {
                    obs.append(.notModifiedWithinRange)
                    if p.rootAvailability != .available { obs.append(.possibleHistoricalWorkspace) }
                }
            } else {
                obs.append(.unknownActivity)
            }
            if acc != nil { reasons.insert("lossy_encoded_name_match", at: 0) }
            return AIProjectAttribution(
                projectID: p.id, displayName: p.displayName, state: acc == nil ? .unattributed : .probable,
                amount: acc?.amount ?? AIAttributionAmount(), families: (acc?.families ?? []).sorted(),
                reasons: acc == nil && reasons.isEmpty ? ["no_matching_provider_data"] : reasons,
                confidenceLimitation: acc == nil ? nil : probableLimitation, rootAvailability: p.rootAvailability,
                newestModification: newest, observations: obs)
        }

        return AIAttributionReport(evaluated: projects != nil, registeredProjects: registered.count,
                                   registryFingerprint: registryFingerprint(registered), families: familyReports,
                                   projects: projectReports, collisions: collisions,
                                   inactivityRangeDays: inactivityRangeDays,
                                   limitations: AIAttributionReport.standardLimitations)
    }
}

/// Stable, non-cryptographic 64-bit FNV-1a (fingerprints of catalog and registry; not a security boundary).
public enum AIStableHash {
    public static func hex(_ s: String) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in s.utf8 {
            h ^= UInt64(b)
            h = h &* 0x0000_0100_0000_01b3
        }
        return String(h, radix: 16).leftPadded(16)
    }
}

private extension String {
    func leftPadded(_ n: Int) -> String { count >= n ? self : String(repeating: "0", count: n - count) + self }
}
