import Foundation
import SRMCore
@testable import StorageKit
import XCTest

final class ScannerBehaviourTests: XCTestCase {
    var tree: FixtureTree!

    override func setUpWithError() throws {
        ScanAdmission.isolateForUnitTests()
        tree = try FixtureTree()
        for i in 0..<40 { try tree.file("Devices/D\(i % 4)/f\(i).bin", bytes: 100) }
    }

    override func tearDown() { tree.cleanup() }

    private func request() -> ScanRequest {
        ScanRequest(root: .simulatorDevices, path: tree.path("Devices"))
    }

    func testNormalPressureScans() async throws {
        let scanner = StorageScanner(pressure: { .normal })
        let results = try await scanner.scan([request()], budget: ScanBudget())
        XCTAssertEqual(results.count, 1)
        XCTAssertTrue(results[0].isComplete)
        XCTAssertEqual(results[0].total.stats.files, 40)
        XCTAssertEqual(results[0].groups.keys.filter { $0.hasPrefix("D") }.count, 4)
    }

    func testWarningCriticalAndUnknownPressureRefuseDetailedScan() async {
        for state in [MemoryPressureState.warning, .critical, .unknown(rawLevel: nil), .unknown(rawLevel: 7)] {
            let scanner = StorageScanner(pressure: { state })
            do throws(DiagnosticError) {
                _ = try await scanner.scan([request()], budget: ScanBudget())
                XCTFail("\(state.label) must refuse")
            } catch {
                XCTAssertEqual(error.code, .unsafeConditions)
            }
        }
        XCTAssertEqual(ScanPolicy.level(for: .normal), .detailed)
        XCTAssertEqual(ScanPolicy.level(for: .warning), .lightweight)
        XCTAssertEqual(ScanPolicy.level(for: .critical), .minimal)
        XCTAssertEqual(ScanPolicy.level(for: .unknown(rawLevel: nil)), .minimal, "unknown is never treated as normal")
    }

    func testPressureChangeDuringScanStopsSafely() async throws {
        let calls = Box(0)
        let scanner = StorageScanner(pressure: {
            calls.update { $0 += 1 }
            return calls.value <= 2 ? .normal : .warning
        })
        let r = try await scanner.scan([request()], budget: ScanBudget(checkInterval: 2))
        XCTAssertEqual(r[0].stopReason, .pressureUnsafe)
        XCTAssertFalse(r[0].isComplete)
        let checks = await scanner.pressureChecks
        XCTAssertGreaterThanOrEqual(checks, 2)
    }

    func testDurationBudget() async throws {
        let t = Box<UInt64>(0)
        let scanner = StorageScanner(pressure: { .normal }, monotonicNanoseconds: {
            t.update { $0 += 1_000_000_000 }
            return t.value
        })
        let r = try await scanner.scan([request()], budget: ScanBudget(maxDurationSeconds: 2, checkInterval: 1))
        XCTAssertEqual(r[0].stopReason, .durationBudget)
    }

    func testEntryBudgetIsSharedAcrossRootsAndLaterRootsAreMarkedNotStarted() async throws {
        try tree.file("Logs/a.log", bytes: 10)
        let scanner = StorageScanner(pressure: { .normal })
        let r = try await scanner.scan([request(), ScanRequest(root: .simulatorLogs, path: tree.path("Logs"))],
                                       budget: ScanBudget(maxEntries: 5))
        XCTAssertEqual(r[0].stopReason, .entryBudget)
        XCTAssertEqual(r[1].stopReason, .entryBudget)
        XCTAssertEqual(r[1].incompleteReasons, ["not_started"])
    }

    func testCancellationStopsWithPartialResult() async throws {
        let scanner = StorageScanner(pressure: { .normal })
        let (gate, open) = AsyncStream<Void>.makeStream()
        let req = request()
        let task = Task { () async throws -> [TreeScanResult] in
            for await _ in gate { break }
            return try await scanner.scan([req], budget: ScanBudget(checkInterval: 1))
        }
        task.cancel()
        open.yield()
        open.finish()
        let r = try await task.value
        XCTAssertEqual(r.first?.stopReason, .cancelled)
    }

    func testProgressIsReportedAndBounded() async throws {
        let count = Box(0)
        let scanner = StorageScanner(pressure: { .normal })
        _ = try await scanner.scan([request()], budget: ScanBudget(checkInterval: 10)) { p in
            XCTAssertEqual(p.rootID, "devices")
            count.update { $0 += 1 }
        }
        XCTAssertGreaterThanOrEqual(count.value, 3)
        XCTAssertLessThanOrEqual(count.value, 6)
    }

    func testConcurrentRequestsAreSerializedAndMemoryStaysBounded() async throws {
        let scanner = StorageScanner(pressure: { .normal })
        let req = request()
        async let a = scanner.scan([req], budget: ScanBudget(maxDepth: 4))
        async let b = scanner.scan([req], budget: ScanBudget(maxDepth: 4))
        let (ra, rb) = try await (a, b)
        XCTAssertEqual(ra[0].total, rb[0].total)
        XCTAssertLessThanOrEqual(ra[0].peakOpenDirectories, 4)
        XCTAssertLessThanOrEqual(ra[0].groups.count, ScanBudget().maxGroups + 1)
    }

    func testBudgetIsClamped() {
        let b = ScanBudget(maxDurationSeconds: .infinity, maxEntries: -5, maxDepth: 1_000, checkInterval: 0)
        XCTAssertLessThanOrEqual(b.maxDurationSeconds, 600)
        XCTAssertEqual(b.maxEntries, 1)
        XCTAssertEqual(b.maxDepth, 64)
        XCTAssertEqual(b.checkInterval, 1)
    }
}
