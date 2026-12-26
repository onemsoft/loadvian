import AdvisorKit
import Foundation
import HostIntelKit
import IPCKit
import LeaseKit
import PolicyKit
import ProviderKit
import SRMAppCore
import SRMCLI
import StorageKit
import XCTest

/// D-045 completeness: every catalog key has English and Turkish text with matching placeholders,
/// every structured reason code has text, and every literal key the app uses exists.
final class LocalizationCatalogTests: XCTestCase {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    func catalog() throws -> [String: [String: String]] {
        let url = Self.root.appendingPathComponent("Sources/SRMApp/Resources/Localizable.xcstrings")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual(json["sourceLanguage"] as? String, "en")
        let strings = try XCTUnwrap(json["strings"] as? [String: [String: Any]])
        var out: [String: [String: String]] = [:]
        for (key, entry) in strings {
            let locs = entry["localizations"] as? [String: [String: [String: String]]] ?? [:]
            out[key] = locs.compactMapValues { $0["stringUnit"]?["value"] }
        }
        return out
    }

    func placeholders(_ s: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: "%(\\d+\\$)?@")
        return regex.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { (s as NSString).substring(with: $0.range) }
    }

    func testEveryKeyHasEnglishAndTurkishWithMatchingPlaceholders() throws {
        let c = try catalog()
        XCTAssertGreaterThan(c.count, 400)
        for (key, values) in c {
            let en = try XCTUnwrap(values["en"], key)
            let tr = try XCTUnwrap(values["tr"], key)
            XCTAssertFalse(en.isEmpty, key)
            XCTAssertFalse(tr.isEmpty, key)
            XCTAssertEqual(Set(placeholders(en)), Set(placeholders(tr)), "placeholders differ for \(key)")
        }
    }

    func testEveryReasonCodeIsLocalized() throws {
        let c = try catalog()
        for code in PolicyReasonCode.allCases { XCTAssertNotNil(c["policy.reason.\(code.rawValue)"], code.rawValue) }
        for code in LeaseReasonCode.allCases { XCTAssertNotNil(c["lease.reason.\(code.rawValue)"], code.rawValue) }
        for d in PolicyDecision.allCases { XCTAssertNotNil(c["policy.decision.\(d.rawValue)"], d.rawValue) }
        for a in DeviceAvailability.allCases { XCTAssertNotNil(c["device.availability.\(a.rawValue)"], a.rawValue) }
        for s in SessionState.allCases { XCTAssertNotNil(c["session.state.\(s.rawValue)"], s.rawValue) }
        for w in WorkloadCategory.allCases { XCTAssertNotNil(c["workload.category.\(w.rawValue)"], w.rawValue) }
    }

    /// M21: every code the storage map, the recovery plan, the runtime card and the open apps can show.
    func testStorageIntelligenceCodesAreLocalized() throws {
        let c = try catalog()
        var keys = StorageMapGroup.allCases.map { "map.group.\($0.rawValue)" }
        keys += ["partial", "reported", "no_access", "not_read", "not_reached"].map { "map.state.\($0)" }
        keys += RecoveryKind.allCases.flatMap { ["recovery.kind.\($0.rawValue)", "recovery.kind.\($0.rawValue).help"] }
        keys += RecoveryRoute.allCases.map { "recovery.route.\($0.rawValue)" } + RecoveryLimit.allCases.map { "recovery.limit.\($0.rawValue)" }
        keys += RecoveryPlan.Status.allCases.map { "recovery.status.\($0.rawValue)" }
        keys += RuntimeUse.allCases.map { "sim.runtimes.use.\($0.rawValue)" } + RuntimeBlocker.allCases.map { "sim.runtimes.why.\($0.rawValue)" }
        keys += QuitRefusal.allCases.map { "quit.refusal.\($0.rawValue)" } + BrowserIntegration.allCases.map { "quit.ai.\($0.rawValue)" }
        // The one question of M21: every reason against it has a sentence of its own.
        keys += (MaintenanceBlocker.allCases.map(\.rawValue) + ArtifactBlocker.allCases.map(\.rawValue) + ["not_released", "approval_invalid", "content_changed", "git_index_changed", "memory_pressure", "next_running"]).map { "approve.reason.\($0)" }
        keys += ["reset", "runtime", "artifact", "modules", "shutdown", "leftover"].flatMap { k in ["title", "loss", "button"].map { "approve.\(k).\($0)" } }
        keys += ["simulator_state_unknown", "simulator_operation_unknown", "operation_running", "identity_missing", "artifact_operation_open"].map { "cleanup.reconcile.\($0)" }
        keys += WorktreeReview.Reason.allCases.map { "worktrees.reason.\($0.rawValue)" }
        for k in keys { XCTAssertNotNil(c[k], k) }
    }

    /// D-441: every result and kind the merged history can show, in both languages, and one Turkish name for Smart Optimize.
    func testTheHistoryIsLocalized() throws {
        let c = try catalog()
        let outcomes: [CleanupOutcome] = [.movedToTrash, .deleted, .refused, .failed, .cancelled, .uncertain, .preserved, .partiallyDeleted]
        var keys = (outcomes.map(\.rawValue) + ["nothing_removed", "reset", "shut_down", "removed", "no_result", "result_not_recorded"]).map { "cleanup.outcome.\($0)" }
        keys += [CleanupReservationOperation.deleteDeveloperArtifact, .resetSimulator, .deleteSimulatorRuntime, .shutDownSimulator].map { "cleanup.history.kind.\($0.rawValue)" }
        keys += ["journal_failed", "state_changed", "command_not_started", "command_failed", "simulator_changed", "other_simulator_missing", "something_else_missing", "size_grew", "still_listed", "still_running"].map { "approve.reason.\($0)" }
        for k in keys { XCTAssertNotNil(c[k]?["en"], k); XCTAssertNotNil(c[k]?["tr"], k) }
        XCTAssertNotEqual(c["cleanup.outcome.no_result"]?["tr"], c["cleanup.outcome.uncertain"]?["tr"])
        let name = try XCTUnwrap(c["smart.title"]?["tr"])
        for (k, v) in c where v["en"]?.contains("Smart Optimize") == true { XCTAssertTrue(v["tr"]?.contains(name) == true, k) }
    }

    /// M11: the app shows the advisor's English texts, translated; codes of other modules have their own keys.
    func testAdvisorTextsAreTheCatalogTexts() throws {
        let c = try catalog()
        for (key, english) in AdvisorText.table {
            XCTAssertEqual(c[key]?["en"], english, key)
            XCTAssertNotNil(c[key]?["tr"], key)
        }
        for d in Destination.allCases { XCTAssertNotNil(c[d.titleKey], d.rawValue) }
        for s in StorageCategory.allCases { XCTAssertNotNil(c["storage.category.\(s.rawValue)"], s.rawValue) }
    }

    /// M4-C dynamic keys: notification texts and settings, approval operations, menu bar states.
    func testMenuBarAndNotificationKeysAreLocalized() throws {
        let c = try catalog()
        for n in NotificationCategory.allCases {
            for suffix in ["title", "body", "setting"] { XCTAssertNotNil(c["notify.\(n.rawValue).\(suffix)"], n.rawValue) }
        }
        for o in ApprovalOperation.allCases { XCTAssertNotNil(c["approval.operation.\(o.rawValue)"], o.rawValue) }
        for l in MenuBarLevel.allCases { XCTAssertNotNil(c["menubar.level.\(l.rawValue)"], l.rawValue) }
        for h in HostCondition.allCases {
            for k in ["overview.condition.\(h.rawValue)", "overview.condition.\(h.rawValue).detail"] { XCTAssertNotNil(c[k], k) }
        }
        for d in MenuBarDisplay.allCases { XCTAssertNotNil(c["settings.menuBar.display.\(d.rawValue)"], d.rawValue) }
        for v in ClientVerification.allCases { XCTAssertNotNil(c["integrations.verification.\(v.rawValue)"], v.rawValue) }
        for v in ClientCapability.allCases { XCTAssertNotNil(c["integrations.capability.\(v.rawValue)"], v.rawValue) }
        for a in ["unsupported", "notDetermined", "denied", "authorized"] {
            XCTAssertNotNil(c["settings.notifications.permission.\(a)"], a)
        }
    }

    /// S-2220: the confirmation shows the number and says what goes, what stays and that it is final.
    func testHistoryResetTextsNameTheScope() throws {
        let c = try catalog(), m = try XCTUnwrap(c["ai.history.reset.message"])
        for (lang, parts) in [("en", ["%@", "Only size measurements", "cannot be undone", "chats", "projects", "not deleted"]),
                              ("tr", ["%@", "Yalnızca", "geri alınamaz", "Sohbetleriniz", "projeleriniz", "silinmez"])] {
            for p in parts { XCTAssertTrue(m[lang]?.contains(p) == true, "\(lang): \(p)") }
        }
        for k in ["ai.history.reset", "ai.history.reset.action", "ai.history.reset.confirm"] { XCTAssertNotNil(c[k], k) }
    }

    /// M8-E: every dynamic AI Workspace key, and every M8-D review code the page can show.
    func testAIWorkspaceKeysAreLocalized() throws {
        let c = try catalog()
        var keys: [String] = []
        keys += ["overview", "providers", "growth", "projects", "cleanup", "compatibility"].map { "ai.tab.\($0)" }
        keys += AIScanPhase.allCases.map { "ai.phase.\($0.rawValue)" }
        keys += AIReviewDisposition.allCases.map { "ai.disposition.\($0.rawValue)" }
        keys += ["verified", "partiallyVerified", "untestedVersion", "unsupported", "notInstalled", "inaccessible"].map { "ai.compat.\($0)" }
        keys += ModificationAgeBucket.allCases.map { "ai.age.\($0.rawValue)" }
        keys += AIArtifactClass.allCases.map { "ai.class.\($0.rawValue)" }
        keys += AIAttributionState.allCases.map { "ai.attribution.\($0.rawValue)" }
        keys += AICapability.allCases.map { "ai.capability.\($0.rawValue)" }
        keys += ["installed", "installed_version_unknown", "not_installed"].map { "ai.install.\($0)" }
        keys += ["comparable", "insufficient_history", "not_comparable"].map { "ai.growth.\($0)" }
        keys += ["available", "unavailable", "inaccessible", "not_directory"].map { "ai.root.\($0)" }
        keys += ["complete", "partial", "not_scanned"].map { "ai.completeness.\($0)" }
        keys += ["not_evaluated", "unsupported", "partial", "evaluated"].map { "ai.code.estimate_\($0)" }
        for k in keys { XCTAssertNotNil(c[k], k) }
        // Review codes emitted by the M8-D engine (quoted snake_case literals in its source).
        let src = try String(contentsOf: Self.root.appendingPathComponent("Sources/StorageKit/AIWorkspace/AICleanupReview.swift"),
                             encoding: .utf8)
        let regex = try NSRegularExpression(pattern: #"(?:findings|reasons)\.append\("([a-z_]+)"\)"#)
        let codes = Set(regex.matches(in: src, range: NSRange(src.startIndex..., in: src)).map {
            (src as NSString).substring(with: $0.range(at: 1))
        })
        XCTAssertGreaterThan(codes.count, 20)
        for code in codes { XCTAssertNotNil(c["ai.code.\(code)"], code) }
    }

    /// M20: the process table shows words, not identifiers.
    func testProcessGroupsAreLocalized() throws {
        let c = try catalog()
        for k in ApplicationKind.allCases { XCTAssertNotNil(c["group.kind.\(k.rawValue)"], k.rawValue) }
        for k in ["high", "partial", "ambiguous", "unknown"] { XCTAssertNotNil(c["group.confidence.\(k)"], k) }
    }

    /// M9: every state, refusal, phase, outcome, caveat, profile and service group the optimization UI can show.
    func testOptimizationKeysAreLocalized() throws {
        let c = try catalog()
        var keys = OptimizationDeviceState.allCases.flatMap { ["opt.state.\($0.rawValue)", "opt.state.\($0.rawValue).detail"] }
        keys += OptimizationRefusal.Code.allCases.map { "opt.refusal.\($0.rawValue)" }
        keys += OptimizationPhase.allCases.map { "opt.phase.\($0.rawValue)" }
        keys += OptimizationReport.Outcome.allCases.filter { $0 != .verified }.map { "opt.result.\($0.rawValue).detail" }
        keys += ["not_applied", "partial", "uncertain", "verified.optimize", "verified.restore",
                 "verified.optimize.detail", "verified.restore.detail"].map { "opt.result.\($0)" }
        keys += OptimizationReport.Problem.allCases.map { "opt.problem.\($0.rawValue)" } + ["opt.result.not_applied.restore.detail", "opt.compat", "opt.compat.verified", "opt.compat.readOnly"]
        keys += FootprintComparison.Caveat.allCases.map { "opt.caveat.\($0.rawValue)" }
        keys += FootprintComparison.Obstacle.allCases.map { "opt.obstacle.\($0.rawValue)" }
        keys += ["optimize", "restore"].flatMap { ["opt.warn.\($0)", "opt.warn.\($0).title"] }
        keys += ["noComparison", "foreignChanges", "unrestored"].map { "opt.result.\($0)" }
        keys += ["comparable", "indicative"].map { "opt.quality.\($0)" }
        keys += OptimizationProfile.allCases.flatMap { ["opt.profile.\($0.rawValue)", "opt.profile.\($0.rawValue).detail"] }
        keys += OptimizationProfile.reviewedCategories.flatMap { ["opt.category.\($0)", "opt.effect.\($0)"] }
        for k in keys { XCTAssertNotNil(c[k], k) }
    }

    /// TD-M8F2C-02 (D-212): no EN/TR text names a stale product release.
    func testNoLocalizedTextNamesAStaleRelease() throws {
        let raw = try String(contentsOf: Self.root.appendingPathComponent("Sources/SRMApp/Resources/Localizable.xcstrings"), encoding: .utf8)
        for stale in ["Loadvian 1.0", "Loadvian 1.1"] { XCTAssertFalse(raw.contains(stale), stale) }
    }

    /// M8-F.1 (D-199): every compatibility evidence description of the built-in registry, and every
    /// resource-denial reason, has EN/TR text; dynamic version differences carry their versions.
    func testCompatibilityEvidenceAndResourceDenialsAreLocalized() throws {
        let c = try catalog()
        var texts: [String] = ["discovery", "no registry entry", "installed version unavailable",
                               "installed version differs from validated 1.0", "embedded runtime builds differ from validated 2.0"]
        for e in AICompatibilityRegistry.entries {
            texts += e.knownLimitations
            for ev in e.capabilities { texts.append(ev.method); if let l = ev.limitation { texts.append(l) } }
        }
        for t in Set(texts) { XCTAssertNotNil(c[AIEvidenceText.make(t).key], t) }
        XCTAssertEqual(AIEvidenceText.make("installed version differs from validated 2.1.337").argument, "2.1.337")
        // M8-F.2D (TD-M8F2C-01): production evidence and the known-roots limitation have stable keys.
        XCTAssertTrue(AICompatibilityRegistry.entries.flatMap(\.capabilities)
            .contains { AIEvidenceText.make($0.method).key == "ai.evidence.production_inventory_complete" })
        XCTAssertFalse(AICompatibilityRegistry.entries.flatMap(\.capabilities)
            .contains { AIEvidenceText.make($0.method).key == "ai.evidence.native_engine_fixtures" })
        XCTAssertEqual(AIEvidenceText.slug("Official documentation + local observation"), "official_documentation_local_observation")
        for d in AIResourceDenial.allCases {
            XCTAssertNotNil(c["ai.phase.pressure_denied.\(d.rawValue)"], d.rawValue)
            XCTAssertNotNil(c["ai.phase.pressure_denied.\(d.rawValue).detail"], d.rawValue)
        }
        // Protected storage is "excluded from cleanup", never "physically unreclaimable".
        for k in ["ai.metric.protected.detail", "ai.limit.protected"] {
            XCTAssertFalse(c[k]?["en"]?.lowercased().contains("never reclaimable") ?? true, k)
        }
    }

    func testEveryLiteralKeyUsedByTheAppExists() throws {
        let c = try catalog()
        let dir = Self.root.appendingPathComponent("Sources/SRMApp")
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty)
        let regex = try NSRegularExpression(pattern: #"L\("([A-Za-z0-9_.]+)""#)
        var used = Set<String>()
        for f in files {
            let s = try String(contentsOf: f, encoding: .utf8)
            for m in regex.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
                used.insert((s as NSString).substring(with: m.range(at: 1)))
            }
        }
        XCTAssertGreaterThan(used.count, 300)
        XCTAssertEqual(used.subtracting(c.keys).sorted(), [])
    }
}
