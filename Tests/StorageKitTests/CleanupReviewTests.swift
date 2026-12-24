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
        return StorageItem(id: "derived-data:\(Self.dd)/\(sub)", category: sub.hasPrefix("Build") ? .derivedDataBuildProducts : .derivedDataIndex, label: "App/\(sub)",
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
        // M10: the build output is offered on its own, and is never added to the folder that contains it.
        let build = try XCTUnwrap(r.candidates.first { $0.target == .buildProducts(directory: Self.dd) })
        XCTAssertEqual(r.candidates.count, 2, "sub-items are not listed twice")
        XCTAssertEqual(build.allocatedBytes, 2_000_000)
        XCTAssertEqual(build.operation, .deleteBuildProducts)
        XCTAssertEqual(build.reversibility, .irreversible)
        XCTAssertTrue(build.recreationCosts.contains(.symbolicationLoss))
        XCTAssertEqual(r.eligibleUpperBytes, c.reclaimableUpperBytes, "the same bytes count once")
        XCTAssertEqual(r.overlapping(build.target).map(\.id), [c.id])
        func result(_ outcome: CleanupOutcome, _ seconds: Double) -> CleanupItemResult {
            CleanupItemResult(approvalID: "a", operation: .deleteBuildProducts, target: build.target, label: "", location: "", outcome: outcome, failures: [],
                              errorCode: nil, estimatedBytes: nil, freeBytesBefore: nil, freeBytesAfter: nil, startedAt: r.createdAt,
                              finishedAt: r.createdAt.addingTimeInterval(seconds))
        }
        XCTAssertEqual(r.withoutDeleted([result(.deleted, 1)]).candidates, [c], "deleted since the measurement")
        XCTAssertEqual(r.withoutDeleted([result(.refused, 1), result(.deleted, -1)]), r)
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
                                             identity: FileIdentity(device: 1, inode: 42), root: FileIdentity(device: 1, inode: 1))

    func err(_ body: () throws -> CleanupApproval) -> CleanupApprovalError? {
        do { _ = try body(); return nil } catch { return error as? CleanupApprovalError }
    }

    func testApprovalIsSingleUseAndBoundToPlanScopeIdentityAndMonotonicTime() throws {
        let (r, c) = try eligible()
        let clock = ManualClock()
        let book = CleanupApprovalBook(clock: clock)
        let a = try book.grant(c, planID: r.planID, reviewed: CleanupEvidence(identity: identity), current: CleanupEvidence(identity: identity), surface: .appConfirmation)
        XCTAssertEqual(a.operation, .trashDerivedData)
        XCTAssertEqual(a.expiresAt.timeIntervalSince(a.issuedAt), CleanupApprovalBook.defaultValidity)

        XCTAssertEqual(err { try book.validate(a.id, planID: "plan-other", candidate: c, identity: identity) }, .planMismatch)
        var otherOp = c
        otherOp.operation = .deleteUnavailableSimulator
        XCTAssertEqual(err { try book.validate(a.id, planID: r.planID, candidate: otherOp, identity: identity) }, .operationMismatch)
        var otherTarget = c
        otherTarget.target = .derivedData(directory: "Other-abcdefghijklmnopqrstuvwxyzab")
        XCTAssertEqual(err { try book.validate(a.id, planID: r.planID, candidate: otherTarget, identity: identity) }, .targetMismatch)
        let replaced = CleanupIdentity.directory(canonicalPath: "/tmp/DerivedData/" + Self.dd,
                                                 identity: FileIdentity(device: 1, inode: 43), root: FileIdentity(device: 1, inode: 1))
        XCTAssertEqual(err { try book.validate(a.id, planID: r.planID, candidate: c, identity: replaced) }, .identityMismatch,
                       "a replaced folder is refused")
        let movedRoot = CleanupIdentity.directory(canonicalPath: "/tmp/DerivedData/" + Self.dd,
                                                  identity: FileIdentity(device: 1, inode: 42), root: FileIdentity(device: 1, inode: 2))
        XCTAssertEqual(err { try book.validate(a.id, planID: r.planID, candidate: c, identity: movedRoot) }, .identityMismatch,
                       "a substituted root is refused")
        // Full scope (M7-B.1): risk, reversibility and the shown estimate must be what was approved.
        var riskier = c
        riskier.risk = .high
        XCTAssertEqual(err { try book.validate(a.id, planID: r.planID, candidate: riskier, identity: identity) }, .scopeMismatch)
        var bigger = c
        bigger.reclaimableUpperBytes = (c.reclaimableUpperBytes ?? 0) + 1
        XCTAssertEqual(err { try book.validate(a.id, planID: r.planID, candidate: bigger, identity: identity) }, .scopeMismatch)
        XCTAssertNoThrow(try book.consume(a.id, planID: r.planID, candidate: c, identity: identity))
        XCTAssertEqual(err { try book.consume(a.id, planID: r.planID, candidate: c, identity: identity) }, .replayed)

        // Monotonic expiry: a wall clock moved back cannot extend it; the deadline is checked at consumption.
        let b = try book.grant(c, planID: r.planID, reviewed: CleanupEvidence(identity: identity), current: CleanupEvidence(identity: identity), surface: .appConfirmation)
        clock.advance(seconds: CleanupApprovalBook.defaultValidity - 1)
        clock.adjustWallClock(seconds: -3600)
        XCTAssertNoThrow(try book.validate(b.id, planID: r.planID, candidate: c, identity: identity))
        clock.advance(seconds: 1)
        XCTAssertEqual(err { try book.consume(b.id, planID: r.planID, candidate: c, identity: identity) }, .expired)
        XCTAssertEqual(err { try book.validate("cleanup-forged", planID: r.planID, candidate: c, identity: identity) }, .notFound)
    }

    /// M7-B.1: the identity shown in the confirmation sheet must still be the object at approval time.
    func testApprovalRequiresTheIdentityShownInTheSheet() throws {
        let (r, c) = try eligible()
        let book = CleanupApprovalBook()
        let shown = CleanupIdentity.directory(canonicalPath: "/tmp/DerivedData/" + Self.dd,
                                              identity: FileIdentity(device: 1, inode: 41), root: FileIdentity(device: 1, inode: 1))
        XCTAssertEqual(err { try book.grant(c, planID: r.planID, reviewed: CleanupEvidence(identity: shown), current: CleanupEvidence(identity: self.identity),
                                            surface: .appConfirmation) }, .changedSinceReview)
        XCTAssertEqual(book.outstandingCount, 0)
    }

    func testAgentsAndCLICannotGrantAndIneligibleItemsCannotBeApproved() throws {
        let (r, c) = try eligible()
        let book = CleanupApprovalBook()
        for surface in [CleanupApprovalSurface.agent, .cli] {
            XCTAssertEqual(err { try book.grant(c, planID: r.planID, reviewed: CleanupEvidence(identity: self.identity), current: CleanupEvidence(identity: self.identity),
                                                surface: surface) }, .untrustedSurface)
        }
        var blocked = c
        blocked.cleanupClass = .requiresReview
        XCTAssertNotNil(err { try book.grant(blocked, planID: r.planID, reviewed: CleanupEvidence(identity: self.identity), current: CleanupEvidence(identity: self.identity),
                                             surface: .appConfirmation) })
        XCTAssertNotNil(err { try book.grant(c, planID: r.planID, reviewed: CleanupEvidence(identity: self.identity), current: CleanupEvidence(identity: self.identity),
                                             surface: .appConfirmation, validity: CleanupApprovalBook.maxValidity + 1) })
        let wrong = CleanupIdentity.simulator(udid: Self.udidA, name: "x", runtimeIdentifier: "y")
        XCTAssertNotNil(err { try book.grant(c, planID: r.planID, reviewed: CleanupEvidence(identity: wrong), current: CleanupEvidence(identity: wrong), surface: .appConfirmation) })
        XCTAssertEqual(book.outstandingCount, 0)
    }

    // MARK: Use of the project (TD-3103)

    func testProjectUseIsJudgedAtTheMomentOfTheQuestion() {
        func a(_ ago: TimeInterval, recorded: Bool = true, complete: Bool = true) -> ProjectActivity {
            ProjectActivity(lastUsed: fixedNow.wallClock.addingTimeInterval(-ago), recordedByXcode: recorded, complete: complete)
        }
        let now = fixedNow.wallClock
        let old = a(30 * 86_400)
        XCTAssertNil(ProjectActivity.problem(old, approved: old, at: now))
        XCTAssertEqual(ProjectActivity.problem(a(3_599), approved: a(3_599), at: now), .active)
        XCTAssertNil(ProjectActivity.problem(a(3_600), approved: a(3_600), at: now))
        XCTAssertEqual(ProjectActivity.problem(a(-86_400), approved: a(-86_400), at: now), .active, "a date in the future is not old")
        XCTAssertEqual(ProjectActivity.problem(a(7_200), approved: old, at: now), .changed)
        XCTAssertEqual(ProjectActivity.problem(old, approved: nil, at: now), .changed, "nothing was shown")
        XCTAssertEqual(ProjectActivity.problem(nil, approved: old, at: now), .unknown)
        XCTAssertEqual(ProjectActivity.problem(a(30 * 86_400, complete: false), approved: old, at: now), .unknown)
        XCTAssertEqual([old, a(86_400), a(30 * 86_400, recorded: false), a(30 * 86_400, complete: false)].map { $0.use(at: now) },
                       [.unused, .recent, .unknown, .unknown])
    }

    // MARK: Preflight

    func observation(_ id: Result<CleanupIdentity, CleanupPathProblem>?, activity: ActivityObservation = idleActivity(),
                     running: Int? = 0, pressure: MemoryPressureState = .normal) -> CleanupObservation {
        CleanupObservation(identity: id, leased: false, managed: false, runningWorkloads: running, activity: activity,
                           now: fixedNow, pressure: pressure, pinned: false)
    }

    func grantAtFixedNow(_ c: CleanupCandidate, _ planID: String, _ id: CleanupIdentity) throws -> CleanupApproval {
        try CleanupApprovalBook(clock: FixedClock(fixedNow)).grant(c, planID: planID, reviewed: CleanupEvidence(identity: id), current: CleanupEvidence(identity: id),
                                                                    surface: .appConfirmation)
    }

    func testPreflightRevalidatesEverythingAndFailsClosed() throws {
        let (r, c) = try eligible()
        let a = try grantAtFixedNow(c, r.planID, identity)
        XCTAssertEqual(CleanupPreflight.check(a, observation(.success(identity))), [])
        XCTAssertEqual(CleanupPreflight.check(a, observation(.failure(.symbolicLink))), [.pathUnsafe])
        XCTAssertEqual(CleanupPreflight.check(a, observation(.failure(.missing))), [.targetMissing])
        let other = CleanupIdentity.directory(canonicalPath: "/tmp/DerivedData/" + Self.dd, identity: FileIdentity(device: 1, inode: 7),
                                              root: FileIdentity(device: 1, inode: 1))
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
    }

    /// H5: Simulator.app, builds, tests and participating workloads now block a simulator operation too.
    func testSimulatorPreflightRechecksStateLeaseManagementAndActivity() throws {
        let (item, dev) = device()
        let r = CleanupReviewBuilder.review(inventory([item], devices: [dev]), context: known)
        let c = try XCTUnwrap(candidate(r, "simulator:" + Self.udidA))
        let id = CleanupIdentity.simulator(udid: Self.udidA, name: "Old iPhone", runtimeIdentifier: dev.runtimeIdentifier)
        let a = try grantAtFixedNow(c, r.planID, id)
        func check(state: String?, availability: String? = "unavailable", leased: Bool? = false, managed: Bool? = false,
                   pinned: Bool = false, running: Int? = 0, activity: ActivityObservation = idleActivity()) -> [CleanupPreflightFailure] {
            CleanupPreflight.check(a, CleanupObservation(identity: .success(id), deviceState: state, deviceAvailability: availability,
                                                         leased: leased, managed: managed, runningWorkloads: running,
                                                         activity: activity, now: fixedNow, pressure: .normal, pinned: pinned))
        }
        XCTAssertEqual(check(state: "Shutdown"), [])
        XCTAssertEqual(check(state: "Booted"), [.deviceNotShutdown], "booted after planning")
        XCTAssertEqual(check(state: "Shutdown", availability: "available"), [.deviceAvailable], "runtime came back")
        XCTAssertEqual(check(state: "Shutdown", leased: true), [.leased])
        XCTAssertEqual(check(state: "Shutdown", managed: nil), [.coordinationUnknown])
        XCTAssertEqual(check(state: "Shutdown", pinned: true), [.pinned])
        XCTAssertEqual(check(state: nil), [.targetMissing])
        var sim = idleActivity()
        sim.simulatorAppRunning = true
        XCTAssertEqual(check(state: "Shutdown", activity: sim), [.simulatorAppRunning], "previously only an unknown signal blocked")
        var tests = idleActivity()
        tests.xctestRunning = true
        XCTAssertEqual(check(state: "Shutdown", activity: tests), [.activeBuildOrTest])
        XCTAssertEqual(check(state: "Shutdown", running: 1), [.runningWorkload])
        XCTAssertEqual(check(state: "Shutdown", running: nil), [.coordinationUnknown])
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
        guard case .success(.directory(let path, _, _)) = DerivedDataPathGuard.observe(Self.dd, resolver: resolver) else {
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
}

/// v1.4.0 M15-C: planned, removed and observed space are never put in place of each other.
final class CleanupRunSummaryTests: XCTestCase {
    func result(_ o: CleanupOutcome, estimate: UInt64? = 1_000, removed: UInt64? = nil, before: UInt64? = nil, after: UInt64? = nil, code: String? = nil,
                failures: [CleanupPreflightFailure] = []) -> CleanupItemResult {
        var r = CleanupItemResult(approvalID: UUID().uuidString, operation: .deleteBuildProducts, target: .buildProducts(directory: "x"), label: "x", location: "x",
                                  outcome: o, failures: failures, errorCode: code, estimatedBytes: estimate, freeBytesBefore: before, freeBytesAfter: after,
                                  startedAt: Date(), finishedAt: Date())
        r.removal = removed.map { var s = CleanupRemovalStats(); s.allocatedBytes = $0; s.logicalBytes = $0 - 1; return s }
        return r
    }

    func testTheNumbersStayApart() {
        let s = CleanupRunSummary([result(.deleted, removed: 900, before: 10_000, after: 10_880), result(.partiallyDeleted, removed: 100, before: 10_880, after: 11_000, code: "remove_failed"),
                                   result(.refused, code: "x", failures: [.projectActive]), result(.cancelled, code: "goal_reached")], goalBytes: 1_000)
        XCTAssertEqual([s.plannedUpperBytes, s.removedBytes, s.removedLogicalBytes], [4_000, 1_000, 998])
        XCTAssertEqual(s.observedFreeDelta, 1_000)
        XCTAssertEqual(s.gain, .consistent)
        XCTAssertEqual(s.goalReached, true)
        XCTAssertEqual(s.goalOutcome, .reached)
        XCTAssertEqual([s.items, s.deleted, s.partial, s.untouched, s.unsettled], [4, 1, 1, 2, 0])
        XCTAssertEqual(s.reasons, ["goal_reached", "project_active", "remove_failed"])
        XCTAssertTrue(s.needsRecovery)
    }

    /// D-414: what a package tool left is an ordinary cache; nothing has to be recovered, and it is never counted as complete.
    func testAPartlyEmptiedCacheIsNeitherCompleteNorInNeedOfRecovery() {
        func cache(_ o: CleanupOutcome, _ code: String?, removed: UInt64? = nil) -> CleanupItemResult {
            var r = result(o, removed: removed, code: code)
            (r.operation, r.target) = (.cleanPackageCache, .packageCache(tool: .pip))
            return r
        }
        let partial = CleanupRunSummary([cache(.partiallyDeleted, "rest_left", removed: 10)])
        XCTAssertEqual([partial.items, partial.deleted, partial.partial], [1, 0, 1])
        XCTAssertEqual(partial.reasons, ["rest_left"])
        XCTAssertFalse(partial.needsRecovery)
        XCTAssertFalse(CleanupRunSummary([cache(.failed, "nothing_removed")]).needsRecovery)
        XCTAssertTrue(CleanupRunSummary([cache(.uncertain, "unreadable")]).needsRecovery)
        XCTAssertTrue(CleanupRunSummary([result(.failed)]).needsRecovery)
        XCTAssertEqual(CleanupRunSummary([cache(.deleted, "tool_timeout", removed: 1)]).reasons, [])
        XCTAssertEqual([cache(.failed, "nothing_removed"), cache(.failed, "tool_failed"), cache(.partiallyDeleted, "rest_left"), cache(.uncertain, "unreadable"), cache(.deleted, nil)].map(\.verdict),
                       ["nothing_removed", "failed", "partially_deleted", "uncertain", "deleted"])
    }

    func testAGainIsNeverInvented() {
        XCTAssertEqual(CleanupRunSummary([result(.refused)], goalBytes: 1).gain, .nothingRemoved)
        let unmeasured = CleanupRunSummary([result(.deleted, removed: 500, before: 1, after: 501), result(.deleted, removed: 500)], goalBytes: 1)
        XCTAssertNil(unmeasured.observedFreeDelta, "one missing reading makes the sum unknown")
        XCTAssertEqual(unmeasured.gain, .unavailable)
        XCTAssertNil(unmeasured.goalReached)
        XCTAssertEqual(unmeasured.goalOutcome, .unknown)
        XCTAssertEqual(CleanupRunSummary([result(.deleted, removed: 1_000, before: 5_000, after: 5_000)]).gain, .less, "a snapshot still holds the data")
        let negative = CleanupRunSummary([result(.deleted, removed: 1_000, before: 5_000, after: 4_000)], goalBytes: 1)
        XCTAssertEqual(negative.gain, .less)
        XCTAssertEqual(negative.goalReached, false)
        XCTAssertEqual(negative.goalOutcome, .missed)
        XCTAssertEqual(CleanupRunSummary([result(.deleted, removed: 1_000, before: 5_000, after: 9_000)]).gain, .more)
        XCTAssertNil(CleanupRunSummary([result(.refused, estimate: nil)]).plannedUpperBytes)
    }
}
