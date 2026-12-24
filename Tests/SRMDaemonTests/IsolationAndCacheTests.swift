import Darwin
import Foundation
import IPCKit
import LeaseKit
import PolicyKit
import SRMCore
@testable import SRMDaemon
import XCTest

/// Phase 04-A: namespace path isolation (F-05) and the observation cache bounds (F-13).
final class NamespaceIsolationTests: XCTestCase {
    let prod = NamespaceIsolation.ProductionPaths(stateDirectory: "/Users/u/Library/Application Support/SimulatorResourceManager/authority",
                                                  runtimeDirectory: "/var/folders/xx/T/srm")

    func reject(_ state: String, _ runtime: String?) -> NamespaceIsolation.Rejection? {
        do throws(NamespaceIsolation.Rejection) {
            try NamespaceIsolation.validateTest(stateDirectory: state, runtimeDirectory: runtime, production: prod)
            return nil
        } catch {
            return error
        }
    }

    /// D-115: the pre-rename state, product and runtime folders stay production territory.
    func testLegacyProductionLocationsAreRejected() throws {
        let system = NamespaceIsolation.ProductionPaths.system
        let legacyState = LegacyPaths.stateDirectory()
        for (state, runtime, which) in [(legacyState, "/tmp/r", "state"),
                                        ((legacyState as NSString).deletingLastPathComponent + "/test", "/tmp/r", "state"),
                                        ("/tmp/s", LegacyPaths.runtimeDirectory(), "runtime")] {
            do throws(NamespaceIsolation.Rejection) {
                try NamespaceIsolation.validateTest(stateDirectory: state, runtimeDirectory: runtime, production: system)
                XCTFail("accepted \(state) \(runtime)")
            } catch {
                XCTAssertEqual(error, .overlapsProduction(which: which))
            }
        }
    }

    func testIsolatedDirectoriesAreAccepted() {
        XCTAssertNil(reject("/tmp/srm-test/state", "/tmp/srm-test/run"))
        XCTAssertNil(reject("/tmp/srm-test/state", nil))
        XCTAssertNil(reject("/var/folders/xx/T/srm-other/state", "/var/folders/xx/T/srm-other/run"), "prefix is not containment")
    }

    func testProductionLocationsOverlapsAndAliasesAreRejected() {
        XCTAssertEqual(reject(prod.stateDirectory, "/tmp/r"), .overlapsProduction(which: "state"))
        XCTAssertEqual(reject(prod.stateDirectory + "/sub", "/tmp/r"), .overlapsProduction(which: "state"))
        XCTAssertEqual(reject("/Users/u/Library/Application Support", "/tmp/r"), .overlapsProduction(which: "state"),
                       "containing a production location")
        XCTAssertEqual(reject("/Users/u/Library/Application Support/SimulatorResourceManager/test", "/tmp/r"),
                       .overlapsProduction(which: "state"), "inside the product folder")
        XCTAssertEqual(reject("/tmp/s", "/var/folders/xx/T/srm/"), .overlapsProduction(which: "runtime"), "trailing slash")
        XCTAssertEqual(reject("/tmp/s", "/var/folders/xx/T/x/../srm"), .overlapsProduction(which: "runtime"), "dot-dot")
        XCTAssertEqual(reject("/", "/tmp/r"), .overlapsProduction(which: "state"))
        XCTAssertEqual(reject("relative/state", "/tmp/r"), .relativePath("relative/state"))
        XCTAssertEqual(reject("/tmp/a", "/tmp/a/run"), .stateRuntimeOverlap)
    }

    func testSymlinkAliasIsResolved() throws {
        // /tmp is a symlink to /private/tmp on macOS: both spellings are the same location.
        var template = Array("/tmp/srmn.XXXXXX".utf8CString)
        let p = template.withUnsafeMutableBufferPointer { mkdtemp($0.baseAddress!) }
        let root = try XCTUnwrap(p.map { String(cString: $0) })
        defer { try? FileManager.default.removeItem(atPath: root) }
        let aliasProd = NamespaceIsolation.ProductionPaths(stateDirectory: "/private" + root + "/prod/state",
                                                           runtimeDirectory: "/nonexistent-srm/run")
        XCTAssertEqual(NamespaceIsolation.canonical(root), "/private" + root)
        XCTAssertThrowsError(try NamespaceIsolation.validateTest(stateDirectory: root + "/prod/state", runtimeDirectory: nil,
                                                                 production: aliasProd))
        // A symlink to the production folder is resolved.
        XCTAssertEqual(mkdir(root + "/prod", 0o700), 0)
        let link = root + "/link"
        XCTAssertEqual(symlink(root + "/prod", link), 0)
        XCTAssertThrowsError(try NamespaceIsolation.validateTest(stateDirectory: link + "/state", runtimeDirectory: nil,
                                                                 production: aliasProd)) { e in
            XCTAssertEqual(e as? NamespaceIsolation.Rejection, .overlapsProduction(which: "state"))
        }
        // A dangling symlink could later point anywhere: refused.
        let dangling = root + "/dangling"
        XCTAssertEqual(symlink(root + "/not-yet", dangling), 0)
        XCTAssertNil(NamespaceIsolation.canonical(dangling + "/state"))
        XCTAssertThrowsError(try NamespaceIsolation.validateTest(stateDirectory: dangling + "/state", runtimeDirectory: nil,
                                                                 production: aliasProd)) { e in
            XCTAssertEqual(e as? NamespaceIsolation.Rejection, .unresolvablePath(dangling + "/state"))
        }
    }
}

extension NamespaceIsolationTests {
    /// C-002: on a case-insensitive volume a differently capitalised (or Unicode-equivalent) spelling of a
    /// production location is the same location, also for components that do not exist yet.
    func testCaseVariantProductionAliasesAreRejected() throws {
        if NamespaceIsolation.isCaseSensitive("/Users") {
            // Case-sensitive volume: different case is a different directory.
            XCTAssertNil(reject("/Users/u/library/application support/simulatorresourcemanager/authority", "/tmp/r"))
        } else {
            XCTAssertEqual(reject("/Users/u/library/application support/simulatorresourcemanager/authority", "/tmp/r"),
                           .overlapsProduction(which: "state"), "nonexistent components in a different case")
            XCTAssertEqual(reject("/USERS/U/LIBRARY/Application Support/SimulatorResourceManager/x", "/tmp/r"),
                           .overlapsProduction(which: "state"), "inside the product folder, upper case")
            XCTAssertEqual(reject("/tmp/s", "/var/folders/XX/t/SRM"), .overlapsProduction(which: "runtime"))
        }
        // Unicode-equivalent spellings (NFC vs NFD) are the same name on APFS and HFS+.
        let nfc = NamespaceIsolation.ProductionPaths(stateDirectory: "/Users/u/Library/Application Support/Caf\u{E9}/authority",
                                                     runtimeDirectory: "/var/folders/xx/T/srm")
        XCTAssertThrowsError(try NamespaceIsolation.validateTest(
            stateDirectory: "/Users/u/Library/Application Support/Cafe\u{301}/authority", runtimeDirectory: nil,
            production: nfc))

        // Real directories on this volume: existing and nonexistent components in another case.
        var template = Array("/tmp/srmc.XXXXXX".utf8CString)
        let p = template.withUnsafeMutableBufferPointer { mkdtemp($0.baseAddress!) }
        let root = try XCTUnwrap(p.map { String(cString: $0) })
        defer { try? FileManager.default.removeItem(atPath: root) }
        guard !NamespaceIsolation.isCaseSensitive(root) else { return }
        let real = NamespaceIsolation.ProductionPaths(stateDirectory: root + "/Prod/State", runtimeDirectory: root + "/Prod/Run")
        func rejected(_ state: String, _ runtime: String?) -> NamespaceIsolation.Rejection? {
            do throws(NamespaceIsolation.Rejection) {
                try NamespaceIsolation.validateTest(stateDirectory: state, runtimeDirectory: runtime, production: real)
                return nil
            } catch { return error }
        }
        XCTAssertEqual(rejected(root + "/prod/state", root + "/other/run"), .overlapsProduction(which: "state"))
        XCTAssertEqual(rejected(root + "/other/state", root + "/PROD/run/x"), .overlapsProduction(which: "runtime"))
        XCTAssertEqual(mkdir(root + "/Prod", 0o700), 0)
        XCTAssertEqual(rejected(root + "/pROD/sTATE", root + "/other/run"), .overlapsProduction(which: "state"))
        XCTAssertEqual(rejected(root + "/T/state", root + "/t/state/run"), .stateRuntimeOverlap)
        XCTAssertNil(rejected(root + "/other/state", root + "/other/run"))
    }
}

final class SnapshotCacheBoundsTests: XCTestCase {
    /// A collector that never returns until released (F-13).
    final class Gate: @unchecked Sendable {
        let lock = NSLock()
        var started = 0
        let release = DispatchSemaphore(value: 0)
        func enter() { lock.withLock { started += 1 } }
        var count: Int { lock.withLock { started } }
    }

    func testHungCollectorIsNeverReplacedAndReportsUnavailable() {
        let clock = ManualClock()
        let gate = Gate()
        let sources = SnapshotSources(resources: {
            gate.enter()
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().async {
                    gate.release.wait()
                    c.resume()
                }
            }
            return .string("late")
        })
        let cache = SnapshotCache(sources: sources, clock: clock,
                                  policy: .init(refreshAfterMilliseconds: 1_000, staleAfterMilliseconds: 5_000,
                                                refreshTimeoutMilliseconds: 2_000))
        XCTAssertEqual(cache.snapshotView(.resources).status, .unavailable)
        XCTAssertTrue(waitUntil { gate.count == 1 })
        // Repeated reads and timeouts never start a second refresh for the same source.
        for _ in 0..<5 {
            clock.advance(seconds: 3)
            let v = cache.snapshotView(.resources)
            XCTAssertEqual(v.status, .unavailable)
            XCTAssertEqual(v.reason, .snapshotCollectorHung)
            XCTAssertNil(v.value)
        }
        usleep(50_000)
        XCTAssertEqual(gate.count, 1)
        XCTAssertEqual(cache.refreshesInFlight, 1)
        // Shutdown requests cancellation, but the entry stays in flight until the task really ends.
        cache.shutdown()
        XCTAssertEqual(cache.refreshesInFlight, 1)
        gate.release.signal()
        XCTAssertTrue(waitUntil { cache.refreshesInFlight == 0 })
        XCTAssertEqual(gate.count, 1, "no refresh after shutdown")
    }

    /// M20 (D-412): showing the list may use a value up to 15 seconds old; a decision still asks after 5.
    func testShowingTheDeviceListRefreshesLessOftenThanDeciding() {
        let clock = ManualClock()
        let calls = LockedBox(0)
        let cache = SnapshotCache(sources: SnapshotSources(observedDevices: {
            calls.mutate { $0 += 1 }
            return .success([])
        }), clock: clock)
        _ = cache.observedDevicesView(forDisplay: true)
        XCTAssertTrue(waitUntil { calls.current == 1 && cache.refreshesInFlight == 0 })
        clock.advance(seconds: 6)
        XCTAssertEqual(cache.observedDevicesView(forDisplay: true).status, .fresh)
        XCTAssertEqual(cache.refreshesInFlight, 0)
        _ = cache.deviceInventory()
        XCTAssertTrue(waitUntil { calls.current == 2 && cache.refreshesInFlight == 0 })
        clock.advance(seconds: 15)
        _ = cache.observedDevicesView(forDisplay: true)
        XCTAssertTrue(waitUntil { calls.current == 3 && cache.refreshesInFlight == 0 })
    }

    /// The signals come back as they were read, and a source that fails leaves the old ones only until they are stale.
    func testPolicySignalsAreTheOnesThatWereRead() {
        let clock = ManualClock()
        let signals = HostSignals(pressure: .warning, swapOutBytesPerSecond: 7, cpuBusyPercent: nil, diskAvailableBytes: 5, swapUsedBytes: 3)
        let works = LockedBox(true)
        let cache = SnapshotCache(sources: SnapshotSources(hostSignals: { works.current ? signals : nil }), clock: clock)
        XCTAssertNil(cache.policyObservation().signals)
        XCTAssertTrue(waitUntil { cache.policyObservation().signals != nil })
        XCTAssertEqual(cache.policyObservation().signals, signals)
        XCTAssertEqual(cache.policyObservation().status, .fresh)
        works.mutate { $0 = false }
        clock.advance(seconds: 31)
        XCTAssertEqual(cache.policyObservation().status, .stale)
        XCTAssertEqual(cache.policyObservation().ageMilliseconds, 31_000)
    }

    func testFailuresBackOff() {
        let clock = ManualClock()
        let calls = LockedBox(0)
        let sources = SnapshotSources(resources: {
            calls.mutate { $0 += 1 }
            return nil
        })
        let cache = SnapshotCache(sources: sources, clock: clock,
                                  policy: .init(refreshAfterMilliseconds: 1_000, maxBackoffMilliseconds: 8_000))
        _ = cache.snapshotView(.resources)
        XCTAssertTrue(waitUntil { calls.current == 1 && cache.refreshesInFlight == 0 })
        // Backoff after one failure: 2 s. Reads before that start nothing.
        clock.advance(seconds: 1)
        _ = cache.snapshotView(.resources)
        usleep(50_000)
        XCTAssertEqual(calls.current, 1)
        clock.advance(seconds: 1.5)
        _ = cache.snapshotView(.resources)
        XCTAssertTrue(waitUntil { calls.current == 2 && cache.refreshesInFlight == 0 })
        XCTAssertEqual(cache.snapshotView(.resources).reason, .snapshotUnavailable)
    }
}
