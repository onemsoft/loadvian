@testable import HostIntelKit
import SRMCore
import XCTest

/// M19: which app may be offered to quit. Everything that could be work stays.
final class QuitPolicyTests: XCTestCase {
    func record(_ pid: Int32, _ parent: Int32, _ path: String?, uid: UInt32 = 501, bytes: UInt64? = 100) -> ProcessRecord {
        let none = Measured<UInt64>.missing(unit: "bytes", source: "t", validity: .unavailable)
        return ProcessRecord(identity: .init(pid: pid, startMicroseconds: 7), parentPID: parent, uid: uid, executablePath: path, name: "x",
                             footprintBytes: bytes.map { .valid($0, unit: "bytes", source: "t") } ?? none, residentBytes: none, virtualBytes: none, cpuTimeNanoseconds: none)
    }

    func assess(_ id: String?, category: String? = "public.app-category.productivity", name: String = "Notes.app", _ extra: [ProcessRecord] = [], uid: UInt32 = 501) -> QuitAssessment {
        let bundle = "/Applications/" + name
        let all = [record(10, 1, bundle + "/Contents/MacOS/A", uid: uid)] + extra
        return QuitPolicy.assess(OpenApp(pid: 10, bundleIdentifier: id, bundlePath: bundle, category: category),
                                 processes: Dictionary(uniqueKeysWithValues: all.map { ($0.identity.pid, $0) }), currentUID: 501)
    }

    func testAnOrdinaryAppWithItsOwnHelpers() {
        let r = assess("com.example.notes", [record(11, 10, "/Applications/Notes.app/Contents/Helpers/H"), record(12, 11, "/System/Library/x"), record(20, 1, "/bin/zsh")])
        XCTAssertNil(r.refusal)
        XCTAssertEqual(r.memoryBytes, 300)
        XCTAssertEqual(r.identity, .init(pid: 10, startMicroseconds: 7))
        XCTAssertNil(assess("com.google.Chrome", name: "Google Chrome.app").refusal)
    }

    func testToolsAndTheirWorkStay() {
        for id in ["com.apple.dt.Xcode", "com.apple.Terminal", "com.googlecode.iterm2", "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.jetbrains.intellij", "com.docker.docker", "com.apple.iphonesimulator"] {
            XCTAssertEqual(assess(id).refusal, .developerTool, id)
        }
        for id in ["com.anthropic.claudefordesktop", "com.openai.chat", "com.todesktop.230313mzl4w4u92"] { XCTAssertEqual(assess(id).refusal, .aiTool, id) }
        XCTAssertEqual(assess("com.example.new", category: "public.app-category.developer-tools").refusal, .developerTool)
        XCTAssertEqual(assess("com.apple.finder").refusal, .system)
        XCTAssertEqual(assess("com.example.x", [record(11, 10, "/Applications/Notes.app/h"), record(12, 11, "/bin/zsh")]).refusal, .workBelow)
        XCTAssertEqual(assess("com.example.x", [record(11, 10, nil)]).refusal, .workBelow, "unknown is not harmless")
    }

    func testAnUnknownKindOfAppIsNotOffered() {
        for c in [nil, "public.app-category.utilities", "x"] { XCTAssertEqual(assess("com.example.newterminal", category: c).refusal, .unknownKind) }
        XCTAssertNil(assess("com.example.game", category: "public.app-category.puzzle-games").refusal)
        XCTAssertNil(assess("com.apple.Safari", category: nil, name: "Safari.app").refusal)
    }

    func testAHelperStartedByMacOSBelongsToTheApp() {
        let helper = record(30, 1, "/Applications/Notes.app/Contents/XPCServices/H.xpc/H")
        XCTAssertEqual(assess("com.example.x", [helper]).memoryBytes, 200)
        XCTAssertEqual(assess("com.example.x", [helper, record(31, 30, "/bin/zsh")]).refusal, .workBelow)
    }

    /// M21-D: a known helper is named, and still nothing is offered.
    func testKnownBrowserHelpersAreNamedButNeverTakenAsIdle() {
        let chrome = CodeSigner(team: "EQHXZ8M8AV", identifier: "com.google.Chrome")
        let claude = record(11, 10, "/Applications/Claude.app/Contents/Helpers/chrome-native-host"), gpt = record(12, 10, "/x/ChatGPT for Chrome")
        let signed: [Int32: CodeSigner] = [10: chrome, 11: .init(team: "Q6L2SF6YDW", identifier: "chrome-native-host"), 12: .init(team: "2DC432GLL2", identifier: "extension-host")]
        func look(_ extra: [ProcessRecord], _ signers: [Int32: CodeSigner], id: String = "com.google.Chrome") -> QuitAssessment {
            let bundle = "/Applications/Google Chrome.app"
            let all = [record(10, 1, bundle + "/Contents/MacOS/Google Chrome")] + extra
            return QuitPolicy.assess(OpenApp(pid: 10, bundleIdentifier: id, bundlePath: bundle, category: "public.app-category.productivity"),
                                     processes: Dictionary(uniqueKeysWithValues: all.map { ($0.identity.pid, $0) }), currentUID: 501, signer: { signers[$0.identity.pid] })
        }
        let r = look([claude, gpt], signed)
        XCTAssertEqual(r.refusal, .aiIntegration)
        XCTAssertEqual(r.state, .aiIntegration)
        XCTAssertEqual(r.integrations, [.chatGPT, .claude])
        XCTAssertEqual(look([], signed).state, .safeToAsk)
        // The path alone, another signature, an unsigned one or one more foreign program: work, as before.
        XCTAssertEqual(look([claude], [10: chrome]).refusal, .workBelow)
        XCTAssertEqual(look([claude], [10: chrome, 11: .init(team: "OTHER", identifier: "chrome-native-host")]).refusal, .workBelow)
        XCTAssertEqual(look([claude, record(13, 10, "/bin/zsh")], signed).refusal, .workBelow)
        XCTAssertEqual(look([claude, record(13, 11, "/System/Library/x")], signed).refusal, .workBelow, "the helper runs something")
        XCTAssertEqual(look([claude, record(13, 10, "/x/claude")], signed.merging([13: .init(team: "Q6L2SF6YDW", identifier: "com.anthropic.claude-code")]) { a, _ in a }).refusal, .workBelow)
        XCTAssertEqual(look([claude], [11: signed[11]!]).refusal, .workBelow, "the browser itself could not be checked")
        // Another program under the name of the browser.
        XCTAssertEqual(look([], [10: .init(team: "X", identifier: "com.google.Chrome")]).refusal, .unidentified)
        XCTAssertEqual(look([claude], signed, id: "com.example.app").refusal, .workBelow, "only browsers have such helpers")
    }

    func testLargeRefusalsAreShown() {
        XCTAssertTrue(QuitAssessment(refusal: .workBelow, memoryBytes: 2_000_000_000).isSignificantRefusal)
        for a in [QuitAssessment(refusal: .workBelow, memoryBytes: 10), QuitAssessment(refusal: .system, memoryBytes: 2_000_000_000),
                  QuitAssessment(refusal: .aiTool), QuitAssessment(memoryBytes: 2_000_000_000)] { XCTAssertFalse(a.isSignificantRefusal) }
    }

    /// The real call on a real process: this one is not signed by a team, so it is nobody.
    func testAProcessWithoutATeamHasNoSigner() { XCTAssertNil(RunningCodeSigner.read(getpid())) }

    func testAnythingUnclearIsRefused() {
        XCTAssertEqual(assess(nil).refusal, .unidentified)
        XCTAssertEqual(assess("com.example.x", uid: 0).refusal, .unidentified)
        let other = QuitPolicy.assess(OpenApp(pid: 10, bundleIdentifier: "a.b", bundlePath: "/Applications/B.app", category: nil),
                                      processes: [10: record(10, 1, "/Applications/A.app/Contents/MacOS/A")], currentUID: 501)
        XCTAssertEqual(other.refusal, .unidentified, "the process number belongs to another program now")
        XCTAssertNil(assess("com.example.x", [record(11, 10, "/Applications/Notes.app/h", bytes: nil)]).memoryBytes, "a partial sum is no size")
    }
}
