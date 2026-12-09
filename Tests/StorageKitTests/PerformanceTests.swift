import Darwin
import Foundation
import SRMCore
@testable import StorageKit
import XCTest

/// Opt-in fixture benchmark (set `SRM_STORAGE_PERF=1`). Scans only a test-owned temporary tree;
/// never touches real Xcode or CoreSimulator storage. Prints one `SRM_PERF` line per run.
final class StoragePerformanceTests: XCTestCase {
    func testFixtureScanThroughput() throws {
        guard ProcessInfo.processInfo.environment["SRM_STORAGE_PERF"] == "1" else {
            throw XCTSkip("opt-in benchmark: set SRM_STORAGE_PERF=1")
        }
        let tree = try FixtureTree("perf")
        defer { tree.cleanup() }
        // 20 groups × 50 directories × 20 files = 20 000 files, 1 000 directories, 4 KiB each.
        for g in 0..<20 {
            for d in 0..<50 {
                for f in 0..<20 { try tree.file("g\(g)/d\(d)/f\(f)", bytes: 4096) }
            }
        }
        for measurePrivate in [false, true] {
            var budget = ScanBudget()
            budget.measurePrivateSize = measurePrivate
            let start = DispatchTime.now().uptimeNanoseconds
            let r = FileTreeScanner().scan(rootID: "perf", rootPath: tree.root, groupDepth: 1, budget: budget,
                                           startNanoseconds: start,
                                           monotonicNanoseconds: { DispatchTime.now().uptimeNanoseconds },
                                           shouldStop: { nil })
            let seconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
            var usageAfter = rusage(); getrusage(RUSAGE_SELF, &usageAfter)
            XCTAssertTrue(r.isComplete)
            XCTAssertEqual(r.total.logicalBytes, 20_000 * 4096)
            let entries = r.total.stats.files + r.total.stats.directories + r.total.stats.symlinks + r.total.stats.otherEntries
            print(String(format: "SRM_PERF private=%@ entries=%d seconds=%.3f entries_per_s=%.0f peak_open_dirs=%d maxrss_mb=%.1f",
                         measurePrivate ? "on" : "off", entries, seconds, Double(entries) / max(seconds, 1e-9),
                         r.peakOpenDirectories, Double(usageAfter.ru_maxrss) / 1_048_576))
        }
    }
}
