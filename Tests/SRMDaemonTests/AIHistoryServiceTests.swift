import Darwin
import Foundation
import IPCKit
import LeaseKit
@testable import SRMDaemon
import SRMCore
@testable import StateStore
@testable import StorageKit
import XCTest

/// M8-F.2A (D-204–D-206): AI history and the project registry through the service. Isolated test-namespace
/// stores in a temporary directory only; nothing here opens the production store.
final class AIHistoryServiceTests: XCTestCase {
    var root = ""
    var store: StateStore!
    var authority: LeaseAuthority!
    let clock = ManualClock(wallClockSeconds: 1_800_000_000)
    let peer = PeerCredentials(uid: getuid(), gid: getgid(), pid: getpid(), pidStartMicroseconds: nil)

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("srm-aih-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let r = realpath(base.path, nil)!
        root = String(cString: r)
        free(r)
        guard case .ready(let s) = StateStore.open(path: root + "/authority.sqlite3", namespaceKind: .test,
                                                   now: clock.now().wallClock) else { throw XCTSkip("store") }
        store = s
        let restart = try s.registerInstance(id: "ins_t", pid: getpid(), bootSession: nil, now: clock.now().wallClock)
        authority = LeaseAuthority(store: s, recovery: nil, clock: clock, timing: .standard, namespaceKind: .test,
                                   probe: FixtureWorkloadProbe(), instanceId: "ins_t", restart: restart)
    }

    override func tearDown() {
        store?.close()
        try? FileManager.default.removeItem(atPath: root)
    }

    func router(_ policy: TrustedSurfacePolicy = TrustedSurfacePolicy(check: { _ in .refused("x") },
                                                                        history: { _ in .trusted(.app) })) -> RequestRouter {
        let c = WorkloadCoordinator(authority: authority, clock: clock, observe: { ObservationBox.signals() })
        return RequestRouter(authority: authority, snapshots: SnapshotCache(sources: .none, clock: clock),
                             limits: .standard, coordinator: c, trustedSurface: policy,
                             status: { DaemonServer.placeholderStatus() })
    }

    // MARK: Helpers

    var now: Date { clock.now().wallClock }
    var amt: AIAttributionAmount {
        var a = AIAttributionAmount()
        a.allocatedBytes = 1; a.logicalBytes = 1; a.files = 1; a.entries = 1
        return a
    }

    func snap(_ scan: String = "scan_1", at: Date? = nil, allocated: UInt64 = 1_000, complete: Bool = true,
              family: AIProviderFamily = .claude, edit: (inout AIFamilySnapshot) -> Void = { _ in }) -> AIFamilySnapshot {
        let end = at ?? now.addingTimeInterval(-60)
        let rootID = AIRootCatalog.all.first { $0.family == family }!.id
        let category = AISnapshotValidation.knownCategoryIDs(family).sorted().first!
        var s = AIFamilySnapshot(
            scanID: scan, family: family, startedAt: end.addingTimeInterval(-10), completedAt: end,
            methodologyVersion: AIHistoryMethodology.version, catalogRevision: AIRootCatalog.revision,
            catalogFingerprint: AIRootCatalog.fingerprint(family), privateMeasured: false, variants: [],
            roots: [AIRootObservation(id: rootID, resolution: .resolved, shared: false, completeness: complete ? .complete : .partial)],
            completeness: ScanCompleteness(status: complete ? .complete : .partial, reasons: complete ? [] : ["pressure_unsafe"]),
            measurementValidity: complete ? "valid" : "partial",
            measurement: AIFamilyMeasurement(logicalBytes: allocated, allocatedBytes: allocated, privateBytes: nil,
                                             protectedAllocatedBytes: allocated, unknownAllocatedBytes: 0,
                                             sharedRootAllocatedBytes: 0, files: 1, directories: 1),
            categories: [AICategorySnapshot(id: category, artifactClass: .p1, allocatedBytes: allocated, logicalBytes: allocated,
                                            files: 1, age: nil)],
            age: nil, attribution: nil, uncertainty: [])
        edit(&s)
        return s
    }

    func payload(_ s: AIFamilySnapshot) -> String {
        String(decoding: try! RequestRouter.payloadEncoder().encode(s), as: UTF8.self)
    }

    struct Req<P: Encodable>: Encodable { let v: Int; let id: String; let method: String; let params: P }

    func request<P: Encodable>(_ method: IPCMethod, _ params: P, v: Int = 6) -> Data {
        try! JSONEncoder().encode(Req(v: v, id: "r", method: method.rawValue, params: params))
    }

    func call(_ r: RequestRouter, _ method: IPCMethod, _ params: some Encodable, v: Int = 6) -> [String: Any] {
        var ctx = ConnectionContext(id: 1, peer: peer)
        let out = r.handle(request(method, params, v: v), context: &ctx).payload
        return (try? JSONSerialization.jsonObject(with: out) as? [String: Any]) ?? [:]
    }

    func code(_ o: [String: Any]) -> String? { (o["error"] as? [String: Any])?["code"] as? String }
    func reason(_ o: [String: Any]) -> String? { ((o["error"] as? [String: Any])?["args"] as? [String: String])?["reason"] }
    func result(_ o: [String: Any]) -> [String: Any] { o["result"] as? [String: Any] ?? [:] }

    func save(_ r: RequestRouter, _ snaps: [AIFamilySnapshot], scan: String = "scan_1") -> [String: Any] {
        call(r, .aiHistorySave, AIHistorySaveParams(scanId: scan, snapshots: snaps.map(payload)))
    }

    // MARK: Save, list, provenance

    func testSaveListAndProvenance() throws {
        let r = router()
        let saved = save(r, [snap(), snap(family: .codex)])
        XCTAssertNil(code(saved), "\(saved)")
        XCTAssertEqual((result(saved)["snapshotIds"] as? [String])?.count, 2)
        XCTAssertEqual(result(saved)["provenance"] as? String, "client_reported_validated")
        let list = call(r, .aiHistoryList, AIHistoryListParams(family: "claude"))
        let rows = try XCTUnwrap(result(list)["rows"] as? [[String: Any]])
        XCTAssertEqual(rows.count, 1)
        let decoded = try RequestRouter.payloadDecoder().decode(AIFamilySnapshot.self, from: Data((rows[0]["payload"] as! String).utf8))
        XCTAssertEqual(decoded, snap(), "stored canonically, read back unchanged")
        XCTAssertEqual(result(list)["provenance"] as? String, "client_reported_validated")
        XCTAssertEqual(try store.aiSnapshots(limit: 1_000).count, 2)
    }

    func testListPagesWithKeysetCursorAndBoundedLimit() throws {
        let r = router()
        for i in 0..<5 {
            XCTAssertNil(code(save(r, [snap("scan_\(i)", at: now.addingTimeInterval(Double(-600 + i * 60)))], scan: "scan_\(i)")))
        }
        var seen: [String] = []
        var cursor: AIHistoryCursor?
        for _ in 0..<5 {
            let page = result(call(r, .aiHistoryList, AIHistoryListParams(family: "claude", limit: 2, before: cursor)))
            seen += (page["rows"] as? [[String: Any]] ?? []).map { $0["scanId"] as! String }
            guard let n = page["next"] as? [String: Any] else { break }
            cursor = AIHistoryCursor(completedAtMs: (n["completedAtMs"] as! NSNumber).int64Value, id: n["id"] as! String)
        }
        XCTAssertEqual(seen, ["scan_4", "scan_3", "scan_2", "scan_1", "scan_0"], "newest first, no duplicates, no gaps")
        XCTAssertEqual(reason(call(r, .aiHistoryList, AIHistoryListParams(family: "../etc"))), "family")
    }

    func testRetentionIsAppliedOnServiceWrites() throws {
        let r = router()
        for i in 0..<(AIHistoryRetention.standard.completePerFamily + 3) {
            let s = "scan_\(i)"
            XCTAssertNil(code(save(r, [snap(s, at: now.addingTimeInterval(Double(-20_000 + i)))], scan: s)))
        }
        XCTAssertEqual(try store.aiSnapshots(limit: 1_000).count, AIHistoryRetention.standard.completePerFamily, "90 complete per family")
    }

    // MARK: Validation

    func testInvalidSnapshotsAreRejectedWithoutWriting() throws {
        let r = router()
        let cases: [(AIFamilySnapshot, String)] = [
            (snap { $0.payloadVersion = 2 }, "payload_version"),
            (snap { $0.methodologyVersion = 99 }, "methodology_version"),
            (snap { $0.catalogFingerprint = "forged" }, "catalog_revision"),
            (snap(at: now.addingTimeInterval(3_600)), "timestamps"),
            (snap { $0.categories[0].id = "made.up" }, "categories"),
            (snap { $0.roots[0].id = "codex-home" }, "roots"),
            (snap { $0.measurement.sharedRootAllocatedBytes = 10_000 }, "shared_accounting"),
            (snap { $0.measurement.allocatedBytes = UInt64.max }, "measurement"),
            (snap { $0.measurementValidity = "partial" }, "measurement_validity"),
            (snap { $0.attribution = AIAttributionSnapshot(evaluated: true, registryFingerprint: "f", states: [],
                                                           projects: [AIProjectSnapshot(projectID: "prj_unknown", state: .probable,
                                                                                        amount: amt, newestModification: nil)]) },
             "attribution"),
        ]
        for (s, expected) in cases {
            let o = save(r, [s])
            XCTAssertEqual(code(o), "invalid_params", expected)
            XCTAssertEqual(reason(o), expected)
        }
        XCTAssertEqual(reason(save(r, [snap()], scan: "other")), "scan_id")
        XCTAssertEqual(reason(save(r, [snap(), snap()])), "duplicate_family")
        XCTAssertEqual(reason(call(r, .aiHistorySave, AIHistorySaveParams(scanId: "scan_1", snapshots: []))), "snapshot_count")
        XCTAssertEqual(reason(call(r, .aiHistorySave, AIHistorySaveParams(scanId: "scan_1", snapshots: ["{not json"]))),
                       "payload_malformed")
        let big = String(repeating: " ", count: AIHistoryLimits.maxPayloadBytes + 1)
        XCTAssertEqual(reason(call(r, .aiHistorySave, AIHistorySaveParams(scanId: "scan_1", snapshots: [big]))), "payload_too_large")
        XCTAssertEqual(try store.aiSnapshots(limit: 1_000).count, 0, "nothing was written by any rejected save")
    }

    func testVerifiedAttributionIsNeverAccepted() throws {
        let r = router()
        let o = save(r, [snap { $0.attribution = AIAttributionSnapshot(evaluated: true, registryFingerprint: "f",
                                                                        states: [AIStateAmount(state: .verified, amount: amt, roots: 0, reasons: [])],
                                                                        projects: []) }])
        XCTAssertEqual(reason(o), "attribution", "history can never promote attribution to verified")
    }

    // MARK: Reset, authorization, protocol

    func testResetNeedsExplicitConfirmation() throws {
        let r = router()
        XCTAssertNil(code(save(r, [snap()])))
        XCTAssertEqual(reason(call(r, .aiHistoryReset, AIHistoryResetParams(confirm: false))), "confirmation_required")
        XCTAssertEqual(try store.aiSnapshots(limit: 1_000).count, 1)
        let o = result(call(r, .aiHistoryReset, AIHistoryResetParams(confirm: true)))
        XCTAssertEqual(o["deletedSnapshots"] as? Int, 1)
        XCTAssertEqual(o["providerDataTouched"] as? Bool, false)
        XCTAssertEqual(try store.aiSnapshots(limit: 1_000).count, 0)
    }

    func testUntrustedPeersAndOlderProtocolsAreRefusedBeforeAnything() throws {
        for policy in [TrustedSurfacePolicy.refuseAll,
                       TrustedSurfacePolicy(check: { _ in .trusted(.cli) }, history: { _ in .refused("cli_command_not_an_approval_surface") })] {
            let r = router(policy)
            XCTAssertEqual(code(save(r, [snap()])), "untrusted_approval_surface")
            XCTAssertEqual(code(call(r, .aiProjectsList, EmptyParams())), "untrusted_approval_surface")
            XCTAssertEqual(code(call(r, .aiHistoryReset, AIHistoryResetParams(confirm: true))), "untrusted_approval_surface")
        }
        let r = router()
        XCTAssertEqual(code(call(r, .aiHistorySave, AIHistorySaveParams(scanId: "scan_1", snapshots: [payload(snap())]), v: 5)),
                       "method_requires_newer_protocol", "a v5 request never reaches the handler")
        XCTAssertEqual(code(call(r, .aiHistorySave, AIHistorySaveParams(scanId: "scan_1", snapshots: [payload(snap())]), v: 9)),
                       "unsupported_protocol_version")
        XCTAssertEqual(try store.aiSnapshots(limit: 1_000).count, 0)
        // Approval policy is separate: an app trusted for history is not thereby an approval surface.
        let historyOnly = TrustedSurfacePolicy(check: { _ in .refused("x") }, history: { _ in .trusted(.app) })
        XCTAssertEqual(historyOnly.verify(peer), .refused("x"))
    }

    /// M12 (D-269): the totals are readable where the history itself stays refused, and they carry no path or version.
    func testSummaryHasItsOwnReadOnlyTrustAndNoPaths() throws {
        let owner = router()
        XCTAssertNil(code(save(owner, [snap("scan_1", at: now.addingTimeInterval(-3_600))])))
        XCTAssertNil(code(save(owner, [snap("scan_2", at: now.addingTimeInterval(-1_800), allocated: 1_500)], scan: "scan_2")))
        XCTAssertNil(code(call(owner, .aiProjectRegister, AIProjectRegisterParams(displayName: "Shop", root: root, provider: nil))))

        let agent = router(TrustedSurfacePolicy(check: { _ in .refused("x") }, history: { _ in .refused("x") }, historySummary: { _ in .trusted(.cli) }))
        for (m, p) in [(IPCMethod.aiHistoryList, AnyParams(AIHistoryListParams(family: "claude"))), (.aiProjectsList, AnyParams(EmptyParams())),
                       (.aiHistoryReset, AnyParams(AIHistoryResetParams(confirm: true)))] {
            XCTAssertEqual(code(call(agent, m, p)), "untrusted_approval_surface", m.rawValue)
        }
        let answer = result(call(agent, .aiHistorySummary, EmptyParams(), v: 8))
        let text = try XCTUnwrap(answer["summary"] as? String)
        XCTAssertFalse(text.contains(root), "no project folder")
        let s = try RequestRouter.payloadDecoder().decode(AIHistorySummary.self, from: Data(text.utf8))
        XCTAssertEqual(s.snapshotCount, 2)
        let claude = try XCTUnwrap(s.families.first { $0.family == .claude })
        XCTAssertEqual(claude.allocatedBytes, 1_500)
        XCTAssertEqual(claude.growth.first?.deltaBytes, 500)
        XCTAssertNil(s.families.first { $0.family == .codex }?.allocatedBytes, "not measured is not zero")
        XCTAssertEqual(s.projects.map(\.name), ["Shop"])
        XCTAssertNil(s.projects.first?.allocatedBytes)
        XCTAssertEqual(try store.aiSnapshots(limit: 1_000).count, 2, "reading deletes nothing")

        XCTAssertEqual(code(call(agent, .aiHistorySummary, EmptyParams(), v: 7)), "method_requires_newer_protocol")
        XCTAssertEqual(code(call(router(.refuseAll), .aiHistorySummary, EmptyParams(), v: 8)), "untrusted_approval_surface")
        // `mcp` is in this set only.
        XCTAssertEqual(TrustedSurfacePolicy.cliHistorySummaryCommands, ["storage", "recommendations", "mcp"])
        for set in [TrustedSurfacePolicy.cliHistoryCommands, TrustedSurfacePolicy.cliApprovalCommands, TrustedSurfacePolicy.cliOptimizationCommands,
                    TrustedSurfacePolicy.cliCleanupCommands] { XCTAssertFalse(set.contains("mcp")) }
    }

    /// An incomplete newest measurement is shown as unknown, not as its lower bound.
    func testSummaryOfAPartialMeasurementHasNoTotal() {
        let s = AIHistorySummary.make(snapshots: [snap("a", at: now.addingTimeInterval(-7_200)), snap("b", complete: false)], projects: [], undecodable: 3)
        let claude = s.families.first { $0.family == .claude }
        XCTAssertEqual(claude?.complete, false)
        XCTAssertNil(claude?.allocatedBytes)
        XCTAssertEqual(s.snapshotCount, 5, "unreadable ones are deleted by a reset too")
    }

    struct AnyParams: Encodable {
        let body: @Sendable (Encoder) throws -> Void
        init(_ p: some Encodable & Sendable) { body = { try p.encode(to: $0) } }
        func encode(to e: Encoder) throws { try body(e) }
    }

    func testRecoveryModeRefusesWrites() throws {
        let r = router()
        authority.enterRecovery(.persistenceFailure, detail: "test")
        XCTAssertEqual(code(save(r, [snap()])), "recovery_mode")
        XCTAssertEqual(try store.aiSnapshots(limit: 1_000).count, 0)
    }

    // MARK: Projects

    func testProjectLifecycleIsIdentityOnly() throws {
        let r = router()
        let dir = root + "/proj"
        try FileManager.default.createDirectory(atPath: dir + "/inner", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: dir + "/inner/file.txt", contents: Data("x".utf8))
        let reg = call(r, .aiProjectRegister, AIProjectRegisterParams(displayName: "Demo", root: dir + "/inner/..", provider: "claude"))
        XCTAssertNil(code(reg), "\(reg)")
        let id = try XCTUnwrap(result(reg)["id"] as? String)
        XCTAssertEqual(result(reg)["filesTouched"] as? Bool, false)
        XCTAssertEqual(reason(call(r, .aiProjectRegister, AIProjectRegisterParams(displayName: "Again", root: dir))),
                       "root_already_registered")
        XCTAssertEqual(reason(call(r, .aiProjectRegister, AIProjectRegisterParams(displayName: "Home", root: NSHomeDirectory()))),
                       "root_too_broad")
        XCTAssertEqual(reason(call(r, .aiProjectRegister, AIProjectRegisterParams(displayName: "X", root: "relative"))),
                       "root_not_absolute")
        XCTAssertEqual(reason(call(r, .aiProjectRegister, AIProjectRegisterParams(displayName: "X", root: dir + "/inner/file.txt"))),
                       "root_not_a_directory")
        XCTAssertEqual(reason(call(r, .aiProjectRegister, AIProjectRegisterParams(displayName: "X", root: root + "/a", provider: "bad"))),
                       "provider")
        let list = try XCTUnwrap(result(call(r, .aiProjectsList, EmptyParams()))["projects"] as? [[String: Any]])
        XCTAssertEqual(list.map { $0["id"] as? String }, [id])
        XCTAssertEqual(list.first?["rootPath"] as? String, dir, "canonical root")
        // Attribution may name a known project.
        XCTAssertNil(code(save(r, [snap { $0.attribution = AIAttributionSnapshot(
            evaluated: true, registryFingerprint: "f", states: [AIStateAmount(state: .probable, amount: amt, roots: 0, reasons: [])],
            projects: [AIProjectSnapshot(projectID: id, state: .probable, amount: amt, newestModification: nil)]) }])))
        let un = call(r, .aiProjectUnregister, AIProjectUnregisterParams(projectId: id))
        XCTAssertEqual(result(un)["state"] as? String, "unregistered")
        XCTAssertEqual(reason(call(r, .aiProjectUnregister, AIProjectUnregisterParams(projectId: id))), "project_already_unregistered")
        XCTAssertEqual(code(call(r, .aiProjectUnregister, AIProjectUnregisterParams(projectId: "../x"))), "invalid_identifier")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir + "/inner/file.txt"), "unregistering deletes no files")
        XCTAssertEqual((result(call(r, .aiProjectsList, EmptyParams()))["projects"] as? [Any])?.count, 0)
    }

    /// M8-F.2B: a page is budgeted by its encoded size, so worst-case payloads (every byte escaped) still fit
    /// the 1 MiB response frame; paging returns every record exactly once and complete.
    func testWorstCaseEscapedPagesFitTheResponseFrame() throws {
        let quoted = String(repeating: "\"", count: AIHistoryLimits.maxPayloadBytes - 2)
        let base = now.addingTimeInterval(-10_000)
        let records = (0..<30).map { i in
            AIStorageSnapshotRecord(id: String(format: "ais_%04d", i), scanId: "scan_\(i)", family: "claude", complete: true,
                                    startedAt: base, completedAt: base.addingTimeInterval(Double(i / 3)),
                                    methodologyVersion: 1, catalogRevision: "r", comparabilityKey: "k", payload: quoted)
        }
        for chunk in stride(from: 0, to: records.count, by: 10) {
            _ = try store.saveAISnapshots(Array(records[chunk..<chunk + 10]),
                                          retention: AIHistoryRetention(completePerFamily: 90, partialPerFamily: 10), now: now)
        }
        let kept = try store.aiSnapshots(family: "claude", limit: 1_000).count
        XCTAssertEqual(kept, 30)
        let r = router()
        var seen: [String] = []
        var cursor: AIHistoryCursor?
        var ctx = ConnectionContext(id: 1, peer: peer)
        for _ in 0..<20 {
            let out = r.handle(request(.aiHistoryList, AIHistoryListParams(family: "claude", limit: 100, before: cursor)), context: &ctx).payload
            XCTAssertLessThanOrEqual(out.count, IPCProtocol.defaultMaxResponseFrameBytes)
            let o = try XCTUnwrap(JSONSerialization.jsonObject(with: out) as? [String: Any])
            XCTAssertNil(code(o), "\(o["error"] ?? "")")
            let rows = result(o)["rows"] as? [[String: Any]] ?? []
            XCTAssertFalse(rows.isEmpty)
            XCTAssertTrue(rows.allSatisfy { ($0["payload"] as? String) == quoted }, "records are complete")
            seen += rows.map { $0["id"] as! String }
            guard let n = result(o)["next"] as? [String: Any] else { break }
            cursor = AIHistoryCursor(completedAtMs: (n["completedAtMs"] as! NSNumber).int64Value, id: n["id"] as! String)
        }
        XCTAssertEqual(seen.count, kept)
        XCTAssertEqual(Set(seen).count, kept, "no duplicates, no omissions")
    }
}
