import Foundation
import IPCKit
import LeaseKit
import SRMAppCore
import SRMCore
import StorageKit
import XCTest

/// M7-A (D-134, D-135): Simulators page logic with synthetic inventory only. No simctl, no scan.
final class SimulatorBrowserTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let ios = "com.apple.CoreSimulator.SimRuntime.iOS-26-5"
    let old = "com.apple.CoreSimulator.SimRuntime.iOS-17-0"
    let phone = "com.apple.CoreSimulator.SimDeviceType.iPhone-17"
    let pad = "com.apple.CoreSimulator.SimDeviceType.iPad-Pro"

    func udid(_ n: Int) -> String { String(format: "00000000-0000-4000-8000-%012d", n) }

    func device(_ n: Int, _ name: String, _ state: DeviceState, available: Bool = true, runtime: String? = nil,
                type: String? = nil, reported: Int64? = nil, lastUsed: String? = nil) -> SimulatorDevice {
        SimulatorDevice(udid: udid(n), name: name, state: state,
                        availability: available ? .available : .unavailable(reason: "runtime profile not found"),
                        runtimeIdentifier: runtime ?? ios, deviceTypeIdentifier: type ?? phone, lastUsedAt: lastUsed,
                        reportedDataSizeBytes: reported)
    }

    func inventory(_ devices: [SimulatorDevice]) -> SimulatorInventory {
        SimulatorInventory(
            runtimes: [SimulatorRuntime(identifier: ios, name: "iOS 26.5", platform: "iOS", version: "26.5", buildVersion: "x",
                                        availability: .available, isInternal: false),
                       SimulatorRuntime(identifier: old, name: "iOS 17.0", platform: "iOS", version: "17.0", buildVersion: "y",
                                        availability: .unavailable(reason: "missing"), isInternal: false)],
            deviceTypes: [SimulatorDeviceType(identifier: phone, name: "iPhone 17", productFamily: "iPhone",
                                              minRuntimeVersion: nil, maxRuntimeVersion: nil),
                          SimulatorDeviceType(identifier: pad, name: "iPad Pro", productFamily: "iPad",
                                              minRuntimeVersion: nil, maxRuntimeVersion: nil)],
            devices: devices, issues: [], isPartial: false, source: "fixture", collectedAt: FixedClock().now())
    }

    var fixture: [SimulatorDevice] {
        [device(1, "iPhone 17 Pro Max (Chessaro UI Tests)", .booted, reported: 2_000),
         device(2, "iPhone 17", .shutdown, reported: 9_000),
         device(3, "iPad Pro 13-inch (M5)", .shutdown, type: pad),
         device(4, "iPhone 15 (legacy)", .shutdown, available: false, runtime: old),
         device(5, "iPhone 15 booted but unavailable", .booted, available: false, runtime: old),
         device(6, "Çalışma Cihazı", .booting)]
    }

    func pool(_ ids: [Int], leased: Int? = nil) -> [PoolDeviceView] {
        ids.map { n in
            let d = ManagedDevice(id: udid(n), name: "m\(n)", pool: "default", ownership: .userEnrolled, fenceGeneration: 1,
                                  availability: n == leased ? .leased : .available, availabilityReason: .fixtureEnrolled,
                                  availabilitySince: now, enrolledAt: now)
            return PoolDeviceView(device: d, effectiveAvailability: d.availability, effectiveReason: .fixtureEnrolled,
                                  activeLeaseId: n == leased ? "lease-1" : nil)
        }
    }

    func rows(daemon: Bool = true, pool p: [PoolDeviceView] = [], leases: [LeaseRecord] = [], sessions: [SessionRecord] = [],
              cache: DeviceStorageCache? = nil, devices: [SimulatorDevice]? = nil) -> [SimulatorRow] {
        SimulatorBrowser.rows(inventory: inventory(devices ?? fixture), pool: p, daemonObserved: daemon, leases: leases,
                              sessions: sessions, cache: cache, now: now)
    }

    func names(_ q: SimulatorQuery, _ search: String = "", _ r: [SimulatorRow]? = nil) -> [String] {
        SimulatorBrowser.apply(q, search: search, to: r ?? rows()).map(\.name)
    }

    // MARK: Filters

    func testDefaultQueryIsRunning() {
        XCTAssertEqual(SimulatorQuery().filter, .running)
        let d = UserDefaults(suiteName: "m7a-\(UUID().uuidString)")!
        XCTAssertEqual(SimulatorQuery.load(d).filter, .running, "first use defaults to Running")
        var q = SimulatorQuery.load(d)
        q.filter = .unavailable
        q.runtime = old
        q.sort = .storage
        q.ascending = false
        q.save(d)
        XCTAssertEqual(SimulatorQuery.load(d), q, "the filter preference persists locally")
    }

    func testRunningIsBootStateAndUnavailableIsRuntimeAvailability() {
        let all = rows()
        func ids(_ f: SimulatorFilter) -> Set<String> {
            Set(all.filter { SimulatorBrowser.matches($0, filter: f) }.map(\.udid))
        }
        XCTAssertEqual(ids(.running), [udid(1), udid(5), udid(6)])
        XCTAssertEqual(ids(.shutdown), [udid(2), udid(3), udid(4)])
        XCTAssertEqual(ids(.unavailable), [udid(4), udid(5)], "an unavailable device can be running")
        XCTAssertEqual(ids(.all).count, 6)
        // Every device stays reachable through All; running and shut down partition recognized boot states.
        XCTAssertTrue(ids(.running).isDisjoint(with: ids(.shutdown)))
        let booted = all.first { $0.udid == udid(5) }!
        XCTAssertTrue(booted.isRunning)
        XCTAssertTrue(booted.isUnavailable)
    }

    func testManagedFilterAndUnknownManagement() {
        let managed = rows(pool: pool([2, 3]))
        XCTAssertEqual(Set(managed.filter { SimulatorBrowser.matches($0, filter: .managed) }.map(\.udid)), [udid(2), udid(3)])
        let offline = rows(daemon: false, pool: pool([2]))
        XCTAssertTrue(offline.allSatisfy { $0.management == .unknown }, "no service observation is unknown, not unmanaged")
        XCTAssertTrue(offline.filter { SimulatorBrowser.matches($0, filter: .managed) }.isEmpty)
        let s = SimulatorSummary.make(rows: offline, daemonObserved: false, runtimes: nil)
        XCTAssertNil(s.managed, "managed count is never shown as zero without the service")
    }

    func testRuntimeAndDeviceTypeFilters() {
        var q = SimulatorQuery(filter: .all)
        q.runtime = old
        XCTAssertEqual(Set(names(q)), ["iPhone 15 (legacy)", "iPhone 15 booted but unavailable"])
        q = SimulatorQuery(filter: .all, deviceType: pad)
        XCTAssertEqual(names(q), ["iPad Pro 13-inch (M5)"])
        let r = rows()
        XCTAssertEqual(SimulatorBrowser.runtimeOptions(r).map(\.name), ["iOS 17.0", "iOS 26.5"])
        XCTAssertEqual(SimulatorBrowser.deviceTypeOptions(r).map(\.name), ["iPad Pro", "iPhone 17"])
    }

    // MARK: Search and sort

    func testSearchIsCaseAndDiacriticInsensitive() {
        let q = SimulatorQuery(filter: .all)
        XCTAssertEqual(names(q, "chessaro"), ["iPhone 17 Pro Max (Chessaro UI Tests)"])
        XCTAssertEqual(names(q, "calisma"), ["Çalışma Cihazı"])
        XCTAssertEqual(names(q, "ÇALIŞMA"), ["Çalışma Cihazı"])
        XCTAssertEqual(names(q, "  "), names(q), "blank search matches everything")
        XCTAssertEqual(names(q, udid(3).suffix(6).lowercased()), ["iPad Pro 13-inch (M5)"])
        XCTAssertTrue(names(q, "no such device").isEmpty)
    }

    func testSortingByNameRuntimeStateAndStorage() {
        var q = SimulatorQuery(filter: .all, sort: .name)
        let byName = names(q)
        XCTAssertEqual(byName, byName.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        q.ascending = false
        XCTAssertEqual(names(q), names(SimulatorQuery(filter: .all, sort: .name)).reversed())

        q = SimulatorQuery(filter: .all, sort: .state)
        let state = SimulatorBrowser.apply(q, search: "", to: rows())
        XCTAssertEqual(state.first?.state, .booted)
        XCTAssertEqual(state.prefix(3).filter(\.isRunning).count, 3, "running devices come first")

        q = SimulatorQuery(filter: .all, sort: .runtime)
        XCTAssertEqual(SimulatorBrowser.apply(q, search: "", to: rows()).first?.runtimeName, "iOS 17.0")

        q = SimulatorQuery(filter: .all, sort: .storage)
        let asc = SimulatorBrowser.apply(q, search: "", to: rows()).map(\.storage.sortBytes)
        XCTAssertEqual(asc.prefix(2), [2_000, 9_000])
        XCTAssertTrue(asc.dropFirst(2).allSatisfy { $0 == nil }, "unknown sizes sort after known ones")
        q.ascending = false
        let desc = SimulatorBrowser.apply(q, search: "", to: rows()).map(\.storage.sortBytes)
        XCTAssertEqual(desc.prefix(2), [9_000, 2_000])
        XCTAssertTrue(desc.dropFirst(2).allSatisfy { $0 == nil }, "unknown sizes stay last when descending")
    }

    func testEmptyRunningFilter() {
        let r = rows(devices: [device(2, "iPhone 17", .shutdown)])
        XCTAssertTrue(SimulatorBrowser.apply(SimulatorQuery(), search: "", to: r).isEmpty)
        XCTAssertEqual(SimulatorBrowser.apply(SimulatorQuery(filter: .all), search: "", to: r).count, 1)
    }

    // MARK: Storage

    func testStorageValuesNeverFabricateZero() {
        let r = rows()
        let byID = Dictionary(uniqueKeysWithValues: r.map { ($0.udid, $0.storage) })
        XCTAssertEqual(byID[udid(2)], .reported(logical: 9_000))
        XCTAssertEqual(byID[udid(3)], .unknown)
        XCTAssertNil(DeviceStorageValue.unknown.sortBytes)
        let s = SimulatorSummary.make(rows: r, daemonObserved: true, runtimes: nil)
        XCTAssertNil(s.deviceAllocatedBytes, "reported logical sizes are not summed as measured storage")
        XCTAssertNil(s.runtimeReportedBytes)
        XCTAssertEqual(s.measuredDevices, 0)
    }

    func testCachedMeasurementsStaleAndIncomplete() {
        let at = now.addingTimeInterval(-60)
        let cache = DeviceStorageCache(lastRunAt: at, devices: [
            udid(2): DeviceStorageRecord(allocatedBytes: 5_000_000_000, logicalBytes: 6_000_000_000, privateBytes: nil,
                                         complete: true, incompleteReasons: [], measuredAt: at),
            udid(3): DeviceStorageRecord(allocatedBytes: nil, logicalBytes: nil, privateBytes: nil, complete: false,
                                         incompleteReasons: ["entry_budget"], measuredAt: at),
        ], stopReason: "entry_budget")
        var r = rows(cache: cache)
        let byID = Dictionary(uniqueKeysWithValues: r.map { ($0.udid, $0.storage) })
        XCTAssertEqual(byID[udid(2)], .measured(allocated: 5_000_000_000, logical: 6_000_000_000, privateBytes: nil,
                                               at: at, stale: false))
        XCTAssertEqual(byID[udid(3)], .incomplete(at: at, reasons: ["entry_budget"]))
        XCTAssertEqual(byID[udid(1)], .reported(logical: 2_000), "a device outside the cache falls back to simctl")
        var s = SimulatorSummary.make(rows: r, daemonObserved: true, runtimes: nil)
        XCTAssertEqual(s.deviceAllocatedBytes, 5_000_000_000)
        XCTAssertEqual(s.measuredDevices, 1)
        XCTAssertFalse(s.deviceStorageStale)
        XCTAssertEqual(s.deviceStorageAt, at)

        let later = now.addingTimeInterval(DeviceStorageCache.staleAfter)
        r = SimulatorBrowser.rows(inventory: inventory(fixture), pool: [], daemonObserved: true, leases: [], sessions: [],
                                  cache: cache, now: later)
        if case .measured(_, _, _, _, let stale) = r.first(where: { $0.udid == udid(2) })!.storage {
            XCTAssertTrue(stale)
        } else {
            XCTFail("expected a measured value")
        }
        s = SimulatorSummary.make(rows: r, daemonObserved: true, runtimes: nil)
        XCTAssertTrue(s.deviceStorageStale)

        let d = UserDefaults(suiteName: "m7a-\(UUID().uuidString)")!
        cache.save(d)
        XCTAssertEqual(DeviceStorageCache.load(d), cache, "measurements are reused across launches")
    }

    private func measurement(_ alloc: UInt64, complete: Bool, reasons: [String] = []) -> StorageMeasurement {
        var t = GroupTally()
        t.logicalBytes = alloc - 1_096
        t.allocatedBytes = alloc
        return StorageInventoryBuilder.measurement(t, completeness: .init(status: complete ? .complete : .partial,
                                                                          reasons: reasons), privateMeasured: false)
    }

    func testMergeKeepsCompleteDevicesAndNeverReportsPartialTotals() {
        let t0 = now.addingTimeInterval(-3_600)
        var c = DeviceStorageCache.empty(at: t0).merging([udid(2): measurement(4_096, complete: true),
                                                          udid(3): measurement(8_192, complete: false, reasons: ["cancelled"])],
                                                         at: t0, stopReason: "cancelled")
        XCTAssertEqual(c.devices[udid(2)]?.allocatedBytes, 4_096)
        XCTAssertEqual(c.devices[udid(2)]?.logicalBytes, 3_000)
        XCTAssertNil(c.devices[udid(2)]?.privateBytes)
        XCTAssertEqual(c.devices[udid(3)]?.complete, false)
        XCTAssertNil(c.devices[udid(3)]?.allocatedBytes, "a partial total is never reported")

        // A later cancelled run: device 2 incomplete (keeps its earlier complete value and timestamp),
        // device 3 now complete, device 1 not started (absent, so untouched).
        c = c.merging([udid(2): measurement(9_000, complete: false, reasons: ["cancelled"]),
                       udid(3): measurement(12_288, complete: true)], at: now, stopReason: "cancelled")
        XCTAssertEqual(c.devices[udid(2)]?.allocatedBytes, 4_096)
        XCTAssertEqual(c.devices[udid(2)]?.measuredAt, t0)
        XCTAssertEqual(c.devices[udid(3)]?.allocatedBytes, 12_288)
        XCTAssertNil(c.devices[udid(1)])
        XCTAssertEqual(c.lastRunAt, now)
        let s = SimulatorSummary.make(rows: rows(cache: c), daemonObserved: true, runtimes: nil)
        XCTAssertEqual(s.deviceAllocatedBytes, 4_096 + 12_288, "sum of complete devices only")
        XCTAssertEqual(s.deviceStorageAt, t0, "oldest included measurement")
    }

    func testReclaimableIsOnlyAnUpperBoundOfMeasuredStorage() {
        XCTAssertEqual(DeviceStorageValue.measured(allocated: 10, logical: 9, privateBytes: nil, at: now, stale: false)
            .reclaimableUpperBound, 10)
        XCTAssertNil(DeviceStorageValue.reported(logical: 10).reclaimableUpperBound, "simctl size is not an estimate")
        XCTAssertNil(DeviceStorageValue.incomplete(at: now, reasons: []).reclaimableUpperBound)
        XCTAssertNil(DeviceStorageValue.unknown.reclaimableUpperBound)
    }

    func testDemoAndConstrainedHostsNeverStartAMeasurement() {
        XCTAssertEqual(DeviceMeasurementGate.refusal(isDemo: true, hostCondition: .headroom, policyConstrained: false), .demo)
        XCTAssertEqual(DeviceMeasurementGate.refusal(isDemo: false, hostCondition: .warning, policyConstrained: nil), .constrained)
        XCTAssertEqual(DeviceMeasurementGate.refusal(isDemo: false, hostCondition: .critical, policyConstrained: nil), .constrained)
        XCTAssertEqual(DeviceMeasurementGate.refusal(isDemo: false, hostCondition: .headroom, policyConstrained: true), .constrained)
        XCTAssertNil(DeviceMeasurementGate.refusal(isDemo: false, hostCondition: .headroom, policyConstrained: false))
    }

    func testRuntimeStorageCountedOncePerRuntime() {
        let image = RuntimeImage(imageID: "IMG", runtimeIdentifier: ios, version: "26.5", build: "x", platformIdentifier: nil,
                                 state: "Ready", kind: "Disk Image",
                                 reportedBytes: .valid(8_000_000_000, unit: "bytes", source: "t"), deletable: nil,
                                 mounted: true, lastUsedAt: nil)
        let model = RuntimeDependencyResolver.resolve(inventory: inventory(fixture), images: [image])
        let s = SimulatorSummary.make(rows: rows(), daemonObserved: true, runtimes: model)
        XCTAssertEqual(s.runtimeReportedBytes, 8_000_000_000, "four devices share one runtime; counted once")
        XCTAssertEqual(s.runtimesWithSize, 1)
        XCTAssertEqual(s.runtimeCount, 2)
    }

    // MARK: Leases and cleanup preparation

    func testLeasePresentationUsesDaemonRecordsOnly() {
        let lease = LeaseRecord(id: "lease-1", deviceId: udid(2).lowercased(), sessionId: "s-1", project: "Chessaro",
                                epoch: 1, fence: 1, state: .active, endReason: nil, createdAt: now,
                                expiresAt: now.addingTimeInterval(600), renewedAt: nil, endedAt: nil,
                                ttlMilliseconds: 600_000, renewCount: 0)
        let ended = LeaseRecord(id: "lease-0", deviceId: udid(3), sessionId: "s-1", project: "Old", epoch: 1, fence: 1,
                                state: .ended, endReason: nil, createdAt: now, expiresAt: now, renewedAt: nil, endedAt: now,
                                ttlMilliseconds: 1, renewCount: 0)
        let session = SessionRecord(id: "s-1", clientId: "c", instanceId: "i", label: "claude-code main", clientKind: "mcp",
                                    boundToConnection: true, state: .active, endReason: nil, createdAt: now, lastSeenAt: now,
                                    endedAt: nil, idleTimeoutMilliseconds: 1, peerPID: 42)
        let r = rows(pool: pool([2, 3], leased: 2), leases: [lease, ended], sessions: [session])
        let leased = r.first { $0.udid == udid(2) }!
        XCTAssertEqual(leased.lease?.leaseId, "lease-1")
        XCTAssertEqual(leased.lease?.project, "Chessaro")
        XCTAssertEqual(leased.lease?.sessionLabel, "claude-code main")
        XCTAssertEqual(leased.lease?.clientKind, "mcp")
        XCTAssertEqual(leased.lease?.expiresAt, now.addingTimeInterval(600))
        XCTAssertEqual(leased.management, .managed(.leased))
        XCTAssertNil(r.first { $0.udid == udid(3) }!.lease, "ended leases are not shown as current")
        XCTAssertTrue(r.filter { $0.udid != udid(2) }.allSatisfy { $0.lease == nil })
    }

    func testCleanupReadinessIsNeverAnEligibilityDecision() {
        let cache = DeviceStorageCache(lastRunAt: now, devices: [
            udid(4): DeviceStorageRecord(allocatedBytes: 3_000_000_000, logicalBytes: nil, privateBytes: nil, complete: true,
                                         incompleteReasons: [], measuredAt: now),
        ], stopReason: nil)
        let r = rows(cache: cache)
        for row in r {
            let c = CleanupReadiness.observe(row)
            XCTAssertFalse(c.evaluated)
            XCTAssertTrue(c.unknowns.contains(.userDataValue))
            XCTAssertTrue(c.unknowns.contains(.approvalSurface))
        }
        let legacy = CleanupReadiness.observe(r.first { $0.udid == udid(4) }!)
        XCTAssertEqual(legacy.signals, [.unavailableDevice, .largeShutdownDevice])
        XCTAssertTrue(legacy.unknowns.contains(.lastUse))
        let running = CleanupReadiness.observe(r.first { $0.udid == udid(1) }!)
        XCTAssertTrue(running.constraints.contains(.running))
        XCTAssertTrue(running.constraints.contains(.protectedStorage))
        let offline = CleanupReadiness.observe(rows(daemon: false).first!)
        XCTAssertTrue(offline.constraints.contains(.managementUnknown))
        let unmeasured = CleanupReadiness.observe(r.first { $0.udid == udid(2) }!)
        XCTAssertTrue(unmeasured.constraints.contains(.notMeasured), "reported simctl size is not a measurement")
    }

    func testLastUsedIsOnlyTheSimctlValue() {
        let r = rows(devices: [device(1, "a", .shutdown, lastUsed: "2026-12-01T10:00:00Z"), device(2, "b", .shutdown)])
        XCTAssertEqual(r[0].lastUsedAt, "2026-12-01T10:00:00Z")
        XCTAssertNil(r[1].lastUsedAt, "unknown, never estimated")
        XCTAssertEqual(r[0].lastUsedDate, Date(timeIntervalSince1970: 1_796_119_200))
        XCTAssertNotNil(SimctlDate.parse("2026-12-01T10:00:00.123Z"))
        XCTAssertNil(SimctlDate.parse("yesterday"), "unparseable values are shown as Unknown")
    }
}
