import Foundation
import IPCKit
import LeaseKit
import PolicyKit
import SRMAppCore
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
        for v in ["verified", "not_verified"] { XCTAssertNotNil(c["integrations.verification.\(v)"], v) }
        for a in ["unsupported", "notDetermined", "denied", "authorized"] {
            XCTAssertNotNil(c["settings.notifications.permission.\(a)"], a)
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
        let insights = try String(contentsOf: Self.root.appendingPathComponent("Sources/SRMAppCore/Insights.swift"), encoding: .utf8)
        let ins = try NSRegularExpression(pattern: #""(insight\.[A-Za-z.]+)""#)
        for m in ins.matches(in: insights, range: NSRange(insights.startIndex..., in: insights)) {
            let k = (insights as NSString).substring(with: m.range(at: 1))
            used.insert(k)
            used.insert(k + ".body")
        }
        XCTAssertGreaterThan(used.count, 300)
        XCTAssertEqual(used.subtracting(c.keys).sorted(), [])
    }
}
