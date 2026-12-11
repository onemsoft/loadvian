import Darwin
import Foundation
import SRMCore
@testable import StorageKit
import XCTest

extension ScanAdmission {
    /// Unit tests use an in-process admission so parallel test workers never contend for the real per-user
    /// lock. Cross-process behaviour is tested explicitly below with isolated lock directories.
    static func isolateForUnitTests() {
        if shared.lockDirectory != nil { shared = ScanAdmission(lockDirectory: nil) }
    }
}

/// M8-E (D-190, TD-M8B-01): cross-process detailed-scan admission through a per-user `flock`.
final class ScanAdmissionTests: XCTestCase {
    private var dir = ""

    override func setUpWithError() throws {
        ScanAdmission.isolateForUnitTests()
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("srm-admission-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let r = realpath(base.path, nil)!
        dir = String(cString: r) + "/lock"
        free(r)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: (dir as NSString).deletingLastPathComponent) }

    private func reason(_ body: () throws -> Void) -> String? {
        do { try body(); return nil } catch { return (error as? DiagnosticError)?.context["reason"] ?? "other" }
    }

    func testDefaultLockDirectoryIsFixedPerUserAndNotFromTMPDIR() throws {
        let d = try XCTUnwrap(ScanAdmission.defaultLockDirectory())
        XCTAssertTrue(d.hasPrefix("/"))
        XCTAssertTrue(d.hasSuffix("/loadvian-admission"))
        setenv("TMPDIR", "/tmp/attacker-controlled/", 1)
        defer { unsetenv("TMPDIR") }
        XCTAssertEqual(ScanAdmission.defaultLockDirectory(), d, "confstr, not TMPDIR")
    }

    func testAcquireCreatesPrivateLockAndReleaseAllowsReacquire() throws {
        let a = ScanAdmission(lockDirectory: dir)
        try a.acquire()
        XCTAssertTrue(a.isHeld)
        var st = stat()
        XCTAssertEqual(lstat(dir, &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o700)
        XCTAssertEqual(lstat(dir + "/" + ScanAdmission.lockFileName, &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o600)
        XCTAssertEqual(reason { try a.acquire() }, ScanAdmission.Reason.busyInProcess.rawValue)
        a.release()
        XCTAssertFalse(a.isHeld)
        try a.acquire()
        a.release()
    }

    /// Two admissions on the same lock are two open file descriptions, exactly like two processes.
    func testSecondHolderIsRefusedAtomicallyAndExplicitly() throws {
        let app = ScanAdmission(lockDirectory: dir)
        let cli = ScanAdmission(lockDirectory: dir)
        try app.acquire()
        XCTAssertTrue(cli.otherProcessHolds())
        XCTAssertEqual(reason { try cli.acquire() }, ScanAdmission.Reason.busyOtherProcess.rawValue)
        XCTAssertFalse(cli.isHeld, "a refused admission holds nothing")
        app.release()
        XCTAssertFalse(cli.otherProcessHolds())
        try cli.acquire()
        XCTAssertEqual(reason { try app.acquire() }, ScanAdmission.Reason.busyOtherProcess.rawValue)
        cli.release()
    }

    /// A real second process (`/usr/bin/lockf`, BSD `flock`) holds the lock; when it is terminated the kernel
    /// releases the lock and no stale state remains.
    func testRealOtherProcessBlocksAndItsTerminationReleasesTheLock() throws {
        let a = ScanAdmission(lockDirectory: dir)
        try a.acquire()   // creates the private lock file (0600) first
        a.release()
        let holder = Process()
        holder.executableURL = URL(fileURLWithPath: "/usr/bin/lockf")
        holder.arguments = ["-k", "-s", dir + "/" + ScanAdmission.lockFileName, "/bin/sleep", "30"]
        try holder.run()
        defer { if holder.isRunning { holder.terminate(); holder.waitUntilExit() } }
        let deadline = Date().addingTimeInterval(5)
        while !a.otherProcessHolds() && Date() < deadline { usleep(20_000) }
        XCTAssertTrue(a.otherProcessHolds(), "helper process holds the lock")
        XCTAssertEqual(reason { try a.acquire() }, ScanAdmission.Reason.busyOtherProcess.rawValue)
        holder.terminate()
        holder.waitUntilExit()
        try a.acquire()
        XCTAssertTrue(a.isHeld, "owner termination leaves no stale lock")
        a.release()
    }

    func testUnsafeLocationsFailClosed() throws {
        XCTAssertEqual(reason { try ScanAdmission(lockDirectory: "").acquire() }, ScanAdmission.Reason.lockUnavailable.rawValue)
        XCTAssertEqual(reason { try ScanAdmission(lockDirectory: "relative").acquire() }, ScanAdmission.Reason.lockUnavailable.rawValue)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        XCTAssertEqual(reason { try ScanAdmission(lockDirectory: dir).acquire() }, ScanAdmission.Reason.lockUnavailable.rawValue,
                       "group/other-accessible directory is refused, never re-permissioned")
        chmod(dir, 0o700)
        let target = (dir as NSString).deletingLastPathComponent + "/elsewhere"
        FileManager.default.createFile(atPath: target, contents: nil, attributes: [.posixPermissions: 0o600])
        symlink(target, dir + "/" + ScanAdmission.lockFileName)
        XCTAssertEqual(reason { try ScanAdmission(lockDirectory: dir).acquire() }, ScanAdmission.Reason.lockUnavailable.rawValue,
                       "a symlinked lock file is refused")
    }

    func testBothScannersShareTheAdmissionAndCancellationReleasesIt() async throws {
        let holder = ScanAdmission(lockDirectory: dir)
        let mine = ScanAdmission(lockDirectory: dir)
        try holder.acquire()
        do {
            _ = try await StorageScanner(pressure: { .normal }, admission: mine).scan([], budget: ScanBudget())
            XCTFail("developer storage scan must be refused")
        } catch {
            XCTAssertEqual(error.context["reason"], ScanAdmission.Reason.busyOtherProcess.rawValue)
        }
        do {
            _ = try await AIStorageInventoryScanner(pressure: { .normal }, admission: mine).scan([], budget: ScanBudget())
            XCTFail("AI inventory must be refused")
        } catch {
            XCTAssertEqual(error.context["reason"], ScanAdmission.Reason.busyOtherProcess.rawValue)
        }
        holder.release()
        // Cancellation: the scan returns (cancelled), and the admission is released for the next scan.
        let root = (dir as NSString).deletingLastPathComponent + "/home"
        for i in 0..<20 {
            try FileManager.default.createDirectory(atPath: root + "/.codex/d", withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: root + "/.codex/d/f\(i)", contents: Data([1]))
        }
        let roots = AIRootPolicy.resolve([AIRootCatalog.codexHome], homeDirectory: root)
        let task = Task { () -> [AIRootScan] in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await AIStorageInventoryScanner(pressure: { .normal }, admission: mine)
                .scan(roots, budget: ScanBudget(checkInterval: 1))
        }
        let scans = try await task.value
        XCTAssertEqual(scans.first?.result.stopReason, .cancelled)
        XCTAssertFalse(mine.isHeld)
        XCTAssertFalse(holder.otherProcessHolds())
    }

    func testPressureIsCheckedBeforeAdmissionAndNeverTakesTheLock() async throws {
        let a = ScanAdmission(lockDirectory: dir)
        do {
            _ = try await AIStorageInventoryScanner(pressure: { .warning }, admission: a).scan([], budget: ScanBudget())
            XCTFail("pressure refusal expected")
        } catch {
            XCTAssertEqual(error.code, .unsafeConditions)
            XCTAssertNil(error.context["reason"])
        }
        XCTAssertFalse(a.isHeld)
    }
    // MARK: M8-F.1 hardening (D-198)

    func testSymlinkedLockDirectoryIsRefused() throws {
        let real = (dir as NSString).deletingLastPathComponent + "/real"
        try FileManager.default.createDirectory(atPath: real, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        XCTAssertEqual(symlink(real, dir), 0)
        XCTAssertEqual(reason { try ScanAdmission(lockDirectory: dir).acquire() }, ScanAdmission.Reason.lockUnavailable.rawValue,
                       "a symlinked admission directory is refused (O_DIRECTORY | O_NOFOLLOW)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: real + "/" + ScanAdmission.lockFileName),
                       "nothing is created through the symlink")
    }

    func testHardLinkedLockFileIsRefusedAndLockFileIsNeverRemoved() throws {
        let a = ScanAdmission(lockDirectory: dir)
        try a.acquire()
        a.release()
        let path = dir + "/" + ScanAdmission.lockFileName
        XCTAssertTrue(FileManager.default.fileExists(atPath: path), "release never unlinks the lock file")
        let other = (dir as NSString).deletingLastPathComponent + "/hardlink"
        XCTAssertEqual(link(path, other), 0)
        XCTAssertEqual(reason { try a.acquire() }, ScanAdmission.Reason.lockUnavailable.rawValue, "nlink must be 1")
        unlink(other)
        try a.acquire()
        a.release()
    }

    /// The descriptor is close-on-exec: a child process started while the lock is held does not keep it.
    func testChildProcessesDoNotInheritTheLock() throws {
        let a = ScanAdmission(lockDirectory: dir)
        try a.acquire()
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer { if child.isRunning { child.terminate(); child.waitUntilExit() } }
        a.release()
        let b = ScanAdmission(lockDirectory: dir)
        XCTAssertNoThrow(try b.acquire(), "a running child must not hold the released lock")
        b.release()
    }

    func testPressureIsRecheckedAfterAdmissionAndTheLockIsReleased() async throws {
        let a = ScanAdmission(lockDirectory: dir)
        let calls = Box(0)
        do {
            _ = try await StorageScanner(pressure: {
                calls.update { $0 += 1 }
                return calls.value == 1 ? .normal : .warning
            }, admission: a).scan([], budget: ScanBudget())
            XCTFail("pressure change after admission must refuse the scan")
        } catch {
            XCTAssertEqual(error.code, .unsafeConditions)
        }
        XCTAssertFalse(a.isHeld)
        XCTAssertFalse(ScanAdmission(lockDirectory: dir).otherProcessHolds())
        let ai = Box(0)
        do {
            _ = try await AIStorageInventoryScanner(pressure: {
                ai.update { $0 += 1 }
                return ai.value == 1 ? .normal : .warning
            }, admission: a).scan([], budget: ScanBudget())
            XCTFail("AI inventory must also re-check after admission")
        } catch {
            XCTAssertEqual(error.code, .unsafeConditions)
        }
        XCTAssertFalse(a.isHeld)
    }
}
