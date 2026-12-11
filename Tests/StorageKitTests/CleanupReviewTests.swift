import Darwin
import Foundation
import SRMCore
@testable import StorageKit
import XCTest

/// Temporary home directory (resolved, so canonical-path checks hold under /private).
private final class FakeHome {
    let root: String
    init() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("m7b-cleanup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let r = realpath(base.path, nil)!
        root = String(cString: r)
        free(r)
    }

    func file(_ rel: String, _ bytes: Int) throws {
        let p = root + "/" + rel
        try FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: p, contents: Data(repeating: 0x41, count: bytes))
    }

    func cleanup() { try? FileManager.default.removeItem(atPath: root) }
}

/// M7-B: review classification, approval scope and replay, and path boundaries. Fixtures and temporary
/// directories only; nothing is moved or deleted.
final class CleanupReviewTests: XCTestCase {
    static let dd = "App-abcdefghijklmnopqrstuvwxyzab"
    static let udidA = "5F1C0000-0000-4000-8000-00000000000A"

    func ddItem(_ sub: String, bytes: UInt64 = 2_000_000, protection: Protection = .none, complete: Bool = true) -> StorageItem {
        let m: StorageMeasurement
        if complete {
            m = completeMeasurement(bytes)
        } else {
            var t = GroupTally()
            t.addAllocated(bytes)
            m = StorageInventoryBuilder.measurement(t, completeness: .init(status: .partial, reasons: ["cancelled"]),
                                                    privateMeasured: false)
        }
        return StorageItem(id: "derived-data:\(Self.dd)/\(sub)", category: .derivedDataBuildProducts, label: "App/\(sub)",
                           location: "~/Library/Developer/Xcode/DerivedData/\(Self.dd)/\(sub)", ownership: .xcode,
                           attribution: .confirmed, measurement: m, lastObservedAt: fixedNow, protection: protection,
                           recreationCosts: [.coldBuild])
    }

    func device(state: String = "Shutdown", availability: String = "unavailable", complete: Bool = true)
        -> (StorageItem, DeviceStorage) {
        let m = complete ? completeMeasurement(3_000_000) : StorageMeasurement.notMeasured("test")
        let protection = availability == "unavailable" && state == "Shutdown"
            ? Protection(status: .requiresReview, reasons: [.userSimulatorData, .unavailableDevice])
            : Protection(status: .protected, reasons: [.userSimulatorData])
        let item = StorageItem(id: "devices:\(Self.udidA)", category: .simulatorDeviceData, label: "Old iPhone",
                               location: "~/Library/Developer/CoreSimulator/Devices/\(Self.udidA)", ownership: .user,
                               attribution: .confirmed, measurement: m, lastObservedAt: fixedNow, protection: protection,
                               recreationCosts: [.userDataLoss, .recreateDevice])
        let d = DeviceStorage(udid: Self.udidA, name: "Old iPhone", deviceTypeIdentifier: nil,
                              runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.iOS-17-0", runtimeVersion: nil,
                              state: state, availability: availability, location: item.location, directoryPresent: true,
                              management: "unmanaged", reportedBytes: .missing(unit: "bytes", source: "t", validity: .unavailable),
                              measurement: m, protection: protection, notes: [])
        return (item, d)
    }

    func inventory(_ items: [StorageItem], devices: [DeviceStorage] = [], activity: ActivityObservation = idleActivity())
        -> StorageInventory {
        StorageInventory(snapshotID: "inv-m7b", collectedAt: fixedNow, pressure: "normal", level: .detailed, volume: nil,
                         roots: [], items: items, devices: devices,
                         runtimes: RuntimeDependencyModel(runtimes: [], unknownRuntimeReferences: [], unmatchedImages: []),
                         derivedData: [],
                         scans: [ScanSummary(rootID: "t", durationSeconds: 0, entries: 1, stopReason: nil, incompleteReasons: [],
                                             rootError: nil, peakOpenDirectories: 1, hardLinkIdentitiesRetained: 0)],
                         categories: [], activity: activity, issues: [], notes: [])
    }

    let known = CleanupReviewContext(leasedDevices: [], managedDevices: [], runningWorkloads: 0)

    func candidate(_ r: CleanupReview, _ key: String) -> CleanupCandidate? { r.candidates.first { $0.id == key } }

    // MARK: Classification

    func testDerivedDataProjectIsCombinedAndOnlyPotentiallyEligible() throws {
        let r = CleanupReviewBuilder.review(inventory([ddItem("Build/Products"), ddItem("Index.noindex", bytes: 1_000_000)]),
                                            context: known)
        let c = try XCTUnwrap(candidate(r, "derived-data:" + Self.dd))
        XCTAssertEqual(c.cleanupClass, .potentiallyEligible)
        XCTAssertEqual(c.operation, .trashDerivedData)
        XCTAssertEqual(c.allocatedBytes, 3_000_000, "sub-items summed once")
        XCTAssertEqual(c.reversibility, .recoverableFromTrash)
        XCTAssertFalse(c.dataLoss)
        XCTAssertEqual(r.candidates.count, 1, "sub-items are not listed twice")
    }

    func testIncompleteOrActiveOrUnknownWorkNeverBecomesEligible() throws {
        let partial = CleanupReviewBuilder.review(inventory([ddItem("Build/Products"), ddItem("Index.noindex", complete: false)]),
                                                  context: known)
        let p = try XCTUnwrap(candidate(partial, "derived-data:" + Self.dd))
        XCTAssertNil(p.allocatedBytes, "a partial total is never shown")
        XCTAssertNil(p.operation)
        XCTAssertTrue(p.blockers.contains(.measurementIncomplete))

        let running = CleanupReviewBuilder.review(inventory([ddItem("Build/Products")]),
                                                  context: CleanupReviewContext(leasedDevices: [], managedDevices: [],
                                                                                runningWorkloads: 1))
        XCTAssertEqual(candidate(running, "derived-data:" + Self.dd)?.cleanupClass, .blockedByActiveWork)

        let unknown = CleanupReviewBuilder.review(inventory([ddItem("Build/Products")]),
                                                  context: CleanupReviewContext(leasedDevices: nil, managedDevices: nil,
                                                                                runningWorkloads: nil))
        XCTAssertNotEqual(candidate(unknown, "derived-data:" + Self.dd)?.cleanupClass, .potentiallyEligible)

        let build = ddItem("Build/Products", protection: Protection(status: .protected, reasons: [.possibleActiveBuild]))
        let active = CleanupReviewBuilder.review(inventory([build]), context: known)
        XCTAssertEqual(candidate(active, "derived-data:" + Self.dd)?.cleanupClass, .blockedByActiveWork)
    }

    func testUnavailableDeviceNeedsEveryProtectionAndPinWins() throws {
        let (item, dev) = device()
        let ok = CleanupReviewBuilder.review(inventory([item], devices: [dev]), context: known)
        let c = try XCTUnwrap(candidate(ok, "simulator:" + Self.udidA))
        XCTAssertEqual(c.cleanupClass, .potentiallyEligible, "never 'safe': eligible for an explicitly approved operation")
        XCTAssertEqual(c.operation, .deleteUnavailableSimulator)
        XCTAssertEqual(c.reversibility, .irreversible)
        XCTAssertTrue(c.dataLoss)

        var ctx = known
        ctx.pinnedDevices = [Self.udidA.lowercased().uppercased()]
        XCTAssertEqual(candidate(CleanupReviewBuilder.review(inventory([item], devices: [dev]), context: ctx),
                                 "simulator:" + Self.udidA)?.cleanupClass, .protected)

        ctx = CleanupReviewContext(leasedDevices: [Self.udidA], managedDevices: [], runningWorkloads: 0)
        XCTAssertEqual(candidate(CleanupReviewBuilder.review(inventory([item], devices: [dev]), context: ctx),
                                 "simulator:" + Self.udidA)?.cleanupClass, .blockedByActiveWork)

        ctx = CleanupReviewContext(leasedDevices: [], managedDevices: [Self.udidA], runningWorkloads: 0)
        XCTAssertEqual(candidate(CleanupReviewBuilder.review(inventory([item], devices: [dev]), context: ctx),
                                 "simulator:" + Self.udidA)?.cleanupClass, .protected)

        ctx = CleanupReviewContext(leasedDevices: nil, managedDevices: nil, runningWorkloads: nil)
        XCTAssertEqual(candidate(CleanupReviewBuilder.review(inventory([item], devices: [dev]), context: ctx),
                                 "simulator:" + Self.udidA)?.cleanupClass, .insufficientEvidence, "unknown coordination blocks")
    }

    func testAvailableRunningOrUnmeasuredDevicesAreNeverEligible() {
        for (state, availability, complete) in [("Shutdown", "available", true), ("Booted", "unavailable", true),
                                                ("Shutdown", "unavailable", false)] {
            let (item, dev) = device(state: state, availability: availability, complete: complete)
            let c = candidate(CleanupReviewBuilder.review(inventory([item], devices: [dev]), context: known),
                              "simulator:" + Self.udidA)
            XCTAssertNotEqual(c?.cleanupClass, .potentiallyEligible, "\(state) \(availability) \(complete)")
            XCTAssertNil(c?.operation)
        }
    }

    func testOtherCategoriesAreReviewOnlyAndNothingIsEverSafe() {
        let logs = StorageItem(id: "simulator-logs:", category: .simulatorLogs, label: "logs", location: "~/Library/Logs/CoreSimulator",
                               ownership: .coreSimulator, attribution: .confirmed, measurement: completeMeasurement(9_000_000),
                               lastObservedAt: fixedNow, protection: .none, recreationCosts: [.diagnosticsLoss])
        let archive = StorageItem(id: "archives:2026", category: .xcodeArchives, label: "2026", location: "~/x",
                                  ownership: .user, attribution: .confirmed, measurement: completeMeasurement(1),
                                  lastObservedAt: fixedNow, protection: Protection(status: .protected, reasons: [.symbolicationData]),
                                  recreationCosts: [.symbolicationLoss])
        let r = CleanupReviewBuilder.review(inventory([logs, archive]), context: known)
        XCTAssertEqual(r.candidates.first { $0.target == .item(id: "simulator-logs:") }?.cleanupClass, .requiresReview)
        XCTAssertEqual(r.candidates.first { $0.target == .item(id: "archives:2026") }?.cleanupClass, .protected)
        XCTAssertTrue(r.candidates.allSatisfy { $0.operation == nil })
        XCTAssertFalse(CleanupClass.allCases.map(\.rawValue).contains("safe"))
    }

    // MARK: Approvals

    func eligible() throws -> (CleanupReview, CleanupCandidate) {
        let r = CleanupReviewBuilder.review(inventory([ddItem("Build/Products")]), context: known)
        return (r, try XCTUnwrap(candidate(r, "derived-data:" + Self.dd)))
    }

    let identity = CleanupIdentity.directory(canonicalPath: "/tmp/DerivedData/" + CleanupReviewTests.dd,
                                             identity: FileIdentity(device: 1, inode: 42))

    func testApprovalIsSingleUseAndBoundToPlanOperationTargetIdentityAndTime() throws {
        let (r, c) = try eligible()
        let book = CleanupApprovalBook()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let a = try book.grant(c, planID: r.planID, identity: identity, surface: .appConfirmation, now: now)
        XCTAssertEqual(a.operation, .trashDerivedData)
        XCTAssertEqual(a.expiresAt.timeIntervalSince(now), CleanupApprovalBook.defaultValidity)

        func err(_ body: () throws -> CleanupApproval) -> CleanupApprovalError? {
            do { _ = try body(); return nil } catch { return error as? CleanupApprovalError }
        }
        XCTAssertEqual(err { try book.validate(a.id, planID: "plan-other", operation: a.operation, target: a.target,
                                               identity: identity, now: now) }, .planMismatch)
        XCTAssertEqual(err { try book.validate(a.id, planID: r.planID, operation: .deleteUnavailableSimulator, target: a.target,
                                               identity: identity, now: now) }, .operationMismatch)
        XCTAssertEqual(err { try book.validate(a.id, planID: r.planID, operation: a.operation,
                                               target: .derivedData(directory: "Other-abcdefghijklmnopqrstuvwxyzab"),
                                               identity: identity, now: now) }, .targetMismatch)
        let replaced = CleanupIdentity.directory(canonicalPath: "/tmp/DerivedData/" + Self.dd,
                                                 identity: FileIdentity(device: 1, inode: 43))
        XCTAssertEqual(err { try book.validate(a.id, planID: r.planID, operation: a.operation, target: a.target,
                                               identity: replaced, now: now) }, .identityMismatch, "a replaced folder is refused")
        XCTAssertNoThrow(try book.consume(a.id, planID: r.planID, operation: a.operation, target: a.target,
                                          identity: identity, now: now))
        XCTAssertEqual(err { try book.consume(a.id, planID: r.planID, operation: a.operation, target: a.target,
                                              identity: identity, now: now) }, .replayed)

        let b = try book.grant(c, planID: r.planID, identity: identity, surface: .appConfirmation, now: now)
        XCTAssertEqual(err { try book.consume(b.id, planID: r.planID, operation: b.operation, target: b.target, identity: identity,
                                              now: now.addingTimeInterval(CleanupApprovalBook.defaultValidity)) }, .expired)
        XCTAssertEqual(err { try book.validate("cleanup-forged", planID: r.planID, operation: b.operation, target: b.target,
                                               identity: identity, now: now) }, .notFound)
    }

    func testAgentsAndCLICannotGrantAndIneligibleItemsCannotBeApproved() throws {
        let (r, c) = try eligible()
        let book = CleanupApprovalBook()
        for surface in [CleanupApprovalSurface.agent, .cli] {
            XCTAssertThrowsError(try book.grant(c, planID: r.planID, identity: identity, surface: surface, now: Date())) {
                XCTAssertEqual($0 as? CleanupApprovalError, .untrustedSurface)
            }
        }
        var blocked = c
        blocked.cleanupClass = .requiresReview
        XCTAssertThrowsError(try book.grant(blocked, planID: r.planID, identity: identity, surface: .appConfirmation, now: Date()))
        XCTAssertThrowsError(try book.grant(c, planID: r.planID, identity: identity, surface: .appConfirmation, now: Date(),
                                            validity: CleanupApprovalBook.maxValidity + 1))
        let wrong = CleanupIdentity.simulator(udid: Self.udidA, name: "x", runtimeIdentifier: "y")
        XCTAssertThrowsError(try book.grant(c, planID: r.planID, identity: wrong, surface: .appConfirmation, now: Date()))
        XCTAssertEqual(book.outstandingCount, 0)
    }

    // MARK: Preflight

    func observation(_ id: Result<CleanupIdentity, CleanupPathProblem>?, activity: ActivityObservation = idleActivity(),
                     running: Int? = 0, pressure: MemoryPressureState = .normal, reservation: Bool = true)
        -> CleanupObservation {
        CleanupObservation(identity: id, leased: false, managed: false, runningWorkloads: running, activity: activity,
                           now: fixedNow, pressure: pressure, pinned: false, reservationHeld: reservation)
    }

    func testPreflightRevalidatesEverythingAndFailsClosed() throws {
        let (r, c) = try eligible()
        let a = try CleanupApprovalBook().grant(c, planID: r.planID, identity: identity, surface: .appConfirmation,
                                                now: fixedNow.wallClock)
        XCTAssertEqual(CleanupPreflight.check(a, observation(.success(identity))), [])
        XCTAssertEqual(CleanupPreflight.check(a, observation(.failure(.symbolicLink))), [.pathUnsafe])
        XCTAssertEqual(CleanupPreflight.check(a, observation(.failure(.missing))), [.targetMissing])
        let other = CleanupIdentity.directory(canonicalPath: "/tmp/DerivedData/" + Self.dd, identity: FileIdentity(device: 1, inode: 7))
        XCTAssertEqual(CleanupPreflight.check(a, observation(.success(other))), [.identityChanged])
        var busy = idleActivity()
        busy.xcodebuildRunning = true
        XCTAssertTrue(CleanupPreflight.check(a, observation(.success(identity), activity: busy)).contains(.activeBuildOrTest))
        var unknown = idleActivity()
        unknown.xcodeRunning = nil
        XCTAssertTrue(CleanupPreflight.check(a, observation(.success(identity), activity: unknown)).contains(.activityUnknown))
        XCTAssertTrue(CleanupPreflight.check(a, observation(.success(identity), running: nil)).contains(.coordinationUnknown))
        XCTAssertTrue(CleanupPreflight.check(a, observation(.success(identity), running: 2)).contains(.runningWorkload))
        XCTAssertTrue(CleanupPreflight.check(a, observation(.success(identity), pressure: .warning)).contains(.resourcePressure))
        XCTAssertTrue(CleanupPreflight.check(a, observation(.success(identity), reservation: false)).contains(.noReservation))
    }

    func testSimulatorPreflightRechecksStateLeaseAndManagement() throws {
        let (item, dev) = device()
        let r = CleanupReviewBuilder.review(inventory([item], devices: [dev]), context: known)
        let c = try XCTUnwrap(candidate(r, "simulator:" + Self.udidA))
        let id = CleanupIdentity.simulator(udid: Self.udidA, name: "Old iPhone", runtimeIdentifier: dev.runtimeIdentifier)
        let a = try CleanupApprovalBook().grant(c, planID: r.planID, identity: id, surface: .appConfirmation, now: fixedNow.wallClock)
        func check(state: String?, availability: String? = "unavailable", leased: Bool? = false, managed: Bool? = false,
                   pinned: Bool = false) -> [CleanupPreflightFailure] {
            CleanupPreflight.check(a, CleanupObservation(identity: .success(id), deviceState: state, deviceAvailability: availability,
                                                         leased: leased, managed: managed, runningWorkloads: 0,
                                                         activity: idleActivity(), now: fixedNow, pressure: .normal,
                                                         pinned: pinned, reservationHeld: true))
        }
        XCTAssertEqual(check(state: "Shutdown"), [])
        XCTAssertEqual(check(state: "Booted"), [.deviceNotShutdown], "booted after planning")
        XCTAssertEqual(check(state: "Shutdown", availability: "available"), [.deviceAvailable], "runtime came back")
        XCTAssertEqual(check(state: "Shutdown", leased: true), [.leased])
        XCTAssertEqual(check(state: "Shutdown", managed: nil), [.coordinationUnknown])
        XCTAssertEqual(check(state: "Shutdown", pinned: true), [.pinned])
        XCTAssertEqual(check(state: nil), [.targetMissing])
    }

    // MARK: Path boundaries (temporary directories only)

    func testPathGuardRefusesTraversalSymlinksSharedCachesAndForeignNames() throws {
        let home = try FakeHome()
        defer { home.cleanup() }
        let root = "Library/Developer/Xcode/DerivedData"
        try home.file("\(root)/\(Self.dd)/Build/x", 10)
        try home.file("\(root)/ModuleCache.noindex/m", 10)
        try home.file("outside/\(Self.dd.replacingOccurrences(of: "App", with: "Out"))/x", 10)
        let linked = "Link-abcdefghijklmnopqrstuvwxyzab"
        try FileManager.default.createSymbolicLink(atPath: home.root + "/\(root)/\(linked)",
                                                   withDestinationPath: home.root + "/outside")
        let resolver = StorageRootResolver(homeDirectory: home.root)
        guard case .success(.directory(let path, _)) = DerivedDataPathGuard.observe(Self.dd, resolver: resolver) else {
            return XCTFail("project directory should resolve")
        }
        XCTAssertEqual(path, home.root + "/\(root)/\(Self.dd)")
        for (name, problem) in [("../outside", CleanupPathProblem.invalidName), ("..", .invalidName), (".hidden", .invalidName),
                                ("ModuleCache.noindex", .sharedCache), ("Random", .invalidName),
                                (linked, .symbolicLink), ("Gone-abcdefghijklmnopqrstuvwxyzab", .missing),
                                ("\(Self.dd)/Build", .invalidName)] {
            guard case .failure(let p) = DerivedDataPathGuard.observe(name, resolver: resolver) else {
                XCTFail("\(name) must be refused")
                continue
            }
            XCTAssertEqual(p, problem, name)
        }
        // A symlinked DerivedData root is refused as a whole.
        let home2 = try FakeHome()
        defer { home2.cleanup() }
        try home2.file("real/\(Self.dd)/x", 1)
        try FileManager.default.createDirectory(atPath: home2.root + "/Library/Developer/Xcode", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: home2.root + "/\(root)", withDestinationPath: home2.root + "/real")
        guard case .failure(.rootUnavailable) = DerivedDataPathGuard.observe(Self.dd, resolver: StorageRootResolver(homeDirectory: home2.root)) else {
            return XCTFail("a symlinked root must be refused")
        }
    }

    func testReplacedDirectoryChangesIdentity() throws {
        let home = try FakeHome()
        defer { home.cleanup() }
        let dir = "Library/Developer/Xcode/DerivedData/\(Self.dd)"
        try home.file("\(dir)/a", 1)
        let resolver = StorageRootResolver(homeDirectory: home.root)
        guard case .success(let first) = DerivedDataPathGuard.observe(Self.dd, resolver: resolver) else { return XCTFail() }
        try FileManager.default.moveItem(atPath: home.root + "/" + dir, toPath: home.root + "/moved")
        try home.file("\(dir)/b", 1)
        guard case .success(let second) = DerivedDataPathGuard.observe(Self.dd, resolver: resolver) else { return XCTFail() }
        XCTAssertNotEqual(first, second, "same name, different directory: an approval for the first no longer matches")
    }

    func testHistoryIsBoundedAndHoldsNoFileContents() throws {
        let r = CleanupItemResult(approvalID: "cleanup-1", operation: .trashDerivedData, target: .derivedData(directory: Self.dd),
                                  label: "App", location: "~/Library/Developer/Xcode/DerivedData/" + Self.dd, outcome: .refused,
                                  failures: [.pinned], errorCode: nil, estimatedBytes: 10, freeBytesBefore: 100,
                                  freeBytesAfter: 90, startedAt: fixedNow.wallClock, finishedAt: fixedNow.wallClock)
        XCTAssertEqual(r.observedFreeDelta, -10)
        var h = CleanupHistory()
        for _ in 0..<(CleanupHistory.maxEntries + 5) { h = h.appending([r]) }
        XCTAssertEqual(h.entries.count, CleanupHistory.maxEntries)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("m7b-\(UUID().uuidString)/h.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try h.save(to: url)
        XCTAssertEqual(CleanupHistory.load(from: url), h)
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(text.contains(NSHomeDirectory()), "sanitized locations only")
    }
}
