import Darwin
import Foundation
import IPCKit
import LeaseKit
@testable import SRMCLI
import SRMCore
import XCTest

/// Phase 04-A (F-07): private credential file for detached CLI sessions, and token-free output.
final class SessionCredentialTests: XCTestCase {
    var root = ""

    override func setUp() {
        var template = Array("/tmp/srmc.XXXXXX".utf8CString)
        let p = template.withUnsafeMutableBufferPointer { mkdtemp($0.baseAddress!) }
        root = p.map { String(cString: $0) } ?? "/tmp/srmc.fallback.\(getpid())"
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: root) }

    func testCreateReadAndPermissions() throws {
        let path = root + "/s.json"
        let contents = SessionCredentialFile.Contents(sessionId: "ses_x", token: "secret-token")
        XCTAssertNoThrow(try SessionCredentialFile.create(path: path, contents).get())
        var st = stat()
        XCTAssertEqual(lstat(path, &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o600)
        XCTAssertEqual(try SessionCredentialFile.read(path: path).get(), contents)
        // Never overwritten.
        XCTAssertEqual(SessionCredentialFile.create(path: path, contents).failureValue, .unsafe("session file already exists"))
    }

    func testUnsafeFilesAreRefused() throws {
        let path = root + "/s.json"
        XCTAssertNoThrow(try SessionCredentialFile.create(path: path, .init(sessionId: "ses_x", token: "t")).get())
        XCTAssertEqual(chmod(path, 0o640), 0)
        guard case .unsafe = SessionCredentialFile.read(path: path).failureValue else { return XCTFail("group-readable") }
        XCTAssertEqual(chmod(path, 0o600), 0)
        let link = root + "/link.json"
        XCTAssertEqual(symlink(path, link), 0)
        guard case .unsafe = SessionCredentialFile.read(path: link).failureValue else { return XCTFail("symlink") }
        guard case .unsafe = SessionCredentialFile.create(path: root + "/new-link/../x", .init(sessionId: "s", token: "t"))
            .failureValue else { return XCTFail("missing parent") }
        XCTAssertEqual(SessionCredentialFile.read(path: root + "/absent.json").failureValue, .missing)
        guard case .unsafe = SessionCredentialFile.read(path: "relative.json").failureValue else { return XCTFail("relative") }
        // A shared (group-writable) directory is refused for creation.
        let shared = root + "/shared"
        XCTAssertEqual(mkdir(shared, 0o700), 0)
        XCTAssertEqual(chmod(shared, 0o770), 0)
        guard case .unsafe = SessionCredentialFile.create(path: shared + "/s.json", .init(sessionId: "s", token: "t"))
            .failureValue else { return XCTFail("shared directory") }
    }

    func testFenceStringRoundTripAndRejectsGarbage() {
        let t = FencingToken(namespaceId: "ns_a", authorityInstanceId: "ins_b", epoch: 3, deviceId: "synthetic-0",
                             generation: 7)
        let s = Phase04CLI.fenceString(t)
        XCTAssertEqual(s, "ns_a:ins_b:3:7:synthetic-0")
        XCTAssertEqual(Phase04CLI.parseFence(s), t)
        for bad in ["", "ns_a:3:7:synthetic-0", "ns_a:ins_b:x:7:synthetic-0", "ns_a:ins_b:3:7:", "ns a:ins_b:3:7:d"] {
            XCTAssertNil(Phase04CLI.parseFence(bad), bad)
        }
    }

    func testMutationsRequireASessionFileAndNoTokenOption() {
        guard case .success(let p) = Phase04CLI.parse(["leases", "acquire", "--project", "p", "--pool", "p",
                                                        "--session-file", "/tmp/x.json"]) else { return XCTFail() }
        XCTAssertEqual(p.sessionFile, "/tmp/x.json")
        XCTAssertNotNil(Phase04CLI.parse(["leases", "renew", "l", "--session-file", "rel.json"]).failureValue)
        XCTAssertNotNil(Phase04CLI.parse(["leases", "renew", "l", "--token", "abc"]).failureValue)
    }

    func testAcquireTextOutputHasNoToken() {
        let lease = LeaseRecord(id: "lea_1", deviceId: "synthetic-0", sessionId: "ses_1", project: "p", epoch: 1, fence: 1,
                                state: .active, endReason: nil, createdAt: Date(), expiresAt: Date(), renewedAt: nil,
                                endedAt: nil, ttlMilliseconds: 1_000, renewCount: 0, authorityInstanceId: "ins_1")
        let out = Phase04CLI.AcquireOutput(
            result: LeaseGrantResult(status: .granted, lease: lease, fence: nil, queue: nil, replayed: false),
            sessionId: "ses_1", sessionFile: "/tmp/s.json", fenceToken: "ns:ins:1:1:synthetic-0")
        let text = Phase04CLI.Text.acquire(out)
        XCTAssertFalse(text.lowercased().contains("token"))
        let json = String(decoding: (try? JSONEncoder().encode(out)) ?? Data(), as: UTF8.self)
        XCTAssertFalse(json.contains("sessionToken"))
    }
}

private extension Result {
    var failureValue: Failure? {
        if case .failure(let f) = self { return f }
        return nil
    }
}
