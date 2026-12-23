@testable import SRMAppCore
import XCTest

/// M10-R1: the order in which the app runs cleanups and recoveries (`AppModel` uses exactly this object).
@MainActor
final class CleanupSequenceTests: XCTestCase {
    /// Lets a job wait until the test opens it.
    @MainActor final class Gate {
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private var isOpen = false
        func wait() async { if !isOpen { await withCheckedContinuation { waiting.append($0) } } }
        func open() { isOpen = true; waiting.forEach { $0.resume() }; waiting = [] }
    }

    var log: [String] = []

    func settle() async { for _ in 0..<50 { await Task.yield() } }

    func testACleanupWaitsForARunningRecovery() async {
        let s = CleanupSequence()
        let gate = Gate()
        let ended = expectation(description: "ended")
        XCTAssertTrue(s.recover { self.log.append("recover"); await gate.wait(); self.log.append("recovered") })
        XCTAssertTrue(s.recover { self.log.append("acknowledge") })
        XCTAssertTrue(s.clean({ self.log.append("clean") }, then: { ended.fulfill() }))
        await settle()
        XCTAssertEqual(log, ["recover"], "nothing overlaps a recovery that waits for the service")
        XCTAssertTrue(s.isCleaning)
        gate.open()
        await fulfillment(of: [ended], timeout: 5)
        XCTAssertEqual(log, ["recover", "recovered", "acknowledge", "clean"])
    }

    func testNothingIsRecoveredDuringACleanupAndRecoveryFollowsIt() async {
        let s = CleanupSequence()
        let gate = Gate()
        let ended = expectation(description: "ended")
        s.clean({ self.log.append("clean"); await gate.wait(); self.log.append("cleaned") }, then: {
            XCTAssertFalse(s.isCleaning)
            XCTAssertTrue(s.recover { self.log.append("recover"); ended.fulfill() })
        })
        await settle()
        XCTAssertFalse(s.recover { self.log.append("overlap") })
        XCTAssertFalse(s.clean({ self.log.append("second") }, then: {}))
        gate.open()
        await fulfillment(of: [ended], timeout: 5)
        XCTAssertEqual(log, ["clean", "cleaned", "recover"])
    }

    func testCancellingStopsAWaitingCleanupButNotTheRecovery() async {
        let s = CleanupSequence()
        let gate = Gate()
        let ended = expectation(description: "ended")
        s.recover { await gate.wait(); self.log.append(Task.isCancelled ? "recovery cancelled" : "recovered") }
        s.clean({ self.log.append(Task.isCancelled ? "cancelled" : "clean") }, then: { ended.fulfill() })
        s.cancelCleaning()
        await settle()
        XCTAssertEqual(log, [])
        gate.open()
        await fulfillment(of: [ended], timeout: 5)
        XCTAssertEqual(log, ["recovered", "cancelled"])
    }
}
