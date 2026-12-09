import Foundation
@testable import ResourceKit
import SRMCore
import XCTest

private let page: UInt64 = 16_384

private func vm(swapins: UInt64 = 1_000, swapouts: UInt64 = 2_000, pageins: UInt64 = 3_000,
                pageouts: UInt64 = 4_000, compressions: UInt64 = 5_000, decompressions: UInt64 = 6_000,
                pageSize: UInt64 = page) -> VMCounters {
    VMCounters(pageSizeBytes: pageSize, freePages: 1, activePages: 1, inactivePages: 1, speculativePages: 0,
               wiredPages: 1, purgeablePages: 0, compressorPages: 1, internalPages: 1, externalPages: 1,
               cumulativeSwapins: swapins, cumulativeSwapouts: swapouts, cumulativeCompressions: compressions,
               cumulativeDecompressions: decompressions, cumulativePageins: pageins, cumulativePageouts: pageouts)
}

private func sample(_ seq: UInt64, mono: UInt64, uptime: UInt64? = nil, boot: Int64 = 1_700_000_000_000_000,
                    vm v: VMCounters? = vm(), ticks: CPUTicks? = CPUTicks(user: 100, system: 50, idle: 850, nice: 0),
                    disk: DiskIOCounters? = DiskIOCounters(bytesRead: 1_000_000, bytesWritten: 2_000_000,
                                                           readOperations: 10, writeOperations: 20, driverCount: 2),
                    pressure: Int = 1) -> HostSample {
    let ts = MeasurementTimestamp(wallClock: Date(timeIntervalSince1970: 1_800_000_000 + Double(mono) / 1e9),
                                  monotonicNanoseconds: mono, uptimeNanoseconds: uptime ?? mono)
    func m<T: Sendable & Hashable & Codable>(_ x: T?, _ unit: String) -> Measured<T> {
        x.map { .valid($0, unit: unit, source: "test") } ?? .missing(unit: unit, source: "test", validity: .unavailable, detail: "gone")
    }
    return HostSample(sequence: seq, collectedAt: ts, bootTimeMicroseconds: .valid(boot, unit: "us", source: "test"),
                      pressure: MemoryPressureReading(level: .valid(pressure, unit: "level", source: "test")),
                      swap: .missing(unit: "bytes", source: "test", validity: .unavailable),
                      vmCounters: m(v, "pages"), cpuTicks: m(ticks, "ticks"),
                      loadAverages: .missing(unit: "x", source: "test", validity: .unsupported), diskIO: m(disk, "bytes"))
}

private let s = UInt64(1_000_000_000)

final class RateCalculatorTests: XCTestCase {
    let calc = RateCalculator()

    func testFirstSampleIsInsufficientDataNotZero() {
        let r = calc.rates(previous: nil, current: sample(0, mono: 10 * s))
        XCTAssertEqual(r.swapOutBytesPerSecond.validity, .insufficientData)
        XCTAssertNil(r.swapOutBytesPerSecond.value)
        XCTAssertEqual(r.cpuUserPercent.validity, .insufficientData)
        XCTAssertNotNil(r.intervalIssue)
        XCTAssertNil(r.fromSequence)
    }

    func testNormalInterval() throws {
        let a = sample(0, mono: 10 * s)
        let b = sample(1, mono: 15 * s, vm: vm(swapins: 1_010, swapouts: 2_050, pageins: 3_000, pageouts: 4_005,
                                               compressions: 5_500, decompressions: 6_100),
                       ticks: CPUTicks(user: 300, system: 150, idle: 1_350, nice: 100),
                       disk: DiskIOCounters(bytesRead: 6_000_000, bytesWritten: 2_000_000, readOperations: 20,
                                            writeOperations: 20, driverCount: 2))
        let r = calc.rates(previous: a, current: b)
        XCTAssertNil(r.intervalIssue)
        XCTAssertEqual(r.intervalSeconds.value, 5)
        XCTAssertEqual(r.swapInBytesPerSecond.value, Double(10 * page) / 5)
        XCTAssertEqual(r.swapOutBytesPerSecond.value, Double(50 * page) / 5)
        XCTAssertEqual(r.pageInBytesPerSecond.value, 0, "a real zero delta is a valid zero")
        XCTAssertEqual(r.pageInBytesPerSecond.validity, .valid)
        XCTAssertEqual(r.compressionsPagesPerSecond.value, 100)
        XCTAssertEqual(r.swapOutBytesPerSecond.unit, "B/s")
        XCTAssertEqual(r.swapOutBytesPerSecond.derivation, .derived)
        XCTAssertEqual(r.swapOutBytesPerSecond.confidence, .high)
        // CPU: du=200, ds=100, di=500, dn=100 → total 900; user includes nice.
        XCTAssertEqual(try XCTUnwrap(r.cpuUserPercent.value), 300.0 / 900 * 100, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(r.cpuSystemPercent.value), 100.0 / 900 * 100, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(r.cpuIdlePercent.value), 500.0 / 900 * 100, accuracy: 1e-9)
        XCTAssertEqual(r.diskReadBytesPerSecond.value, 1_000_000)
        XCTAssertEqual(r.diskWriteBytesPerSecond.value, 0)
        XCTAssertEqual(r.diskReadBytesPerSecond.confidence, .medium)
    }

    func testNonPositiveIntervalIsInvalid() {
        let a = sample(0, mono: 10 * s)
        for mono in [10 * s, 9 * s] {
            let r = calc.rates(previous: a, current: sample(1, mono: mono))
            XCTAssertEqual(r.swapOutBytesPerSecond.validity, .invalidOutput, "\(mono)")
            XCTAssertEqual(r.intervalSeconds.validity, .invalidOutput)
        }
    }

    func testVeryShortIntervalIsInsufficient() {
        let r = calc.rates(previous: sample(0, mono: 10 * s), current: sample(1, mono: 10 * s + 1_000_000))
        XCTAssertEqual(r.swapOutBytesPerSecond.validity, .insufficientData)
    }

    func testLongIntervalLowersConfidence() {
        let r = calc.rates(previous: sample(0, mono: 10 * s), current: sample(1, mono: 200 * s))
        XCTAssertEqual(r.swapOutBytesPerSecond.validity, .valid)
        XCTAssertEqual(r.swapOutBytesPerSecond.confidence, .medium)
    }

    func testIrregularIntervalsUseActualElapsedTime() {
        let a = sample(0, mono: 10 * s)
        let b = sample(1, mono: 17 * s + s / 2, vm: vm(swapouts: 2_075))
        XCTAssertEqual(calc.rates(previous: a, current: b).swapOutBytesPerSecond.value, Double(75 * page) / 7.5)
    }

    func testCounterResetIsDiscontinuity() {
        let r = calc.rates(previous: sample(0, mono: 10 * s), current: sample(1, mono: 15 * s, vm: vm(swapouts: 10)))
        XCTAssertEqual(r.swapOutBytesPerSecond.validity, .discontinuity)
        XCTAssertNil(r.swapOutBytesPerSecond.value)
        XCTAssertEqual(r.swapInBytesPerSecond.validity, .valid, "other counters stay usable")
    }

    func testRebootIsDiscontinuity() {
        let r = calc.rates(previous: sample(0, mono: 10 * s), current: sample(1, mono: 15 * s, boot: 1_700_000_100_000_000))
        XCTAssertEqual(r.swapOutBytesPerSecond.validity, .discontinuity)
        XCTAssertEqual(r.cpuUserPercent.validity, .discontinuity)
    }

    func testSleepWakeIsDiscontinuity() {
        // 5 s monotonic but only 1 s of uptime: the host slept ~4 s inside the interval.
        let r = calc.rates(previous: sample(0, mono: 10 * s, uptime: 10 * s), current: sample(1, mono: 15 * s, uptime: 11 * s))
        XCTAssertEqual(r.swapOutBytesPerSecond.validity, .discontinuity)
        XCTAssertTrue(r.intervalIssue?.contains("slept") ?? false)
        // Small drift below tolerance is fine.
        let ok = calc.rates(previous: sample(0, mono: 10 * s, uptime: 10 * s),
                            current: sample(1, mono: 15 * s, uptime: 15 * s - s / 2))
        XCTAssertEqual(ok.swapOutBytesPerSecond.validity, .valid)
    }

    func testMissingValuesPropagateWithoutZero() {
        let r = calc.rates(previous: sample(0, mono: 10 * s, vm: nil), current: sample(1, mono: 15 * s))
        XCTAssertEqual(r.swapOutBytesPerSecond.validity, .insufficientData)
        XCTAssertNil(r.swapOutBytesPerSecond.value)
        let r2 = calc.rates(previous: sample(0, mono: 10 * s), current: sample(1, mono: 15 * s, ticks: nil, disk: nil))
        XCTAssertEqual(r2.cpuUserPercent.validity, .unavailable)
        XCTAssertEqual(r2.diskReadBytesPerSecond.validity, .unavailable)
        XCTAssertEqual(r2.swapOutBytesPerSecond.validity, .valid)
    }

    func testLargeCountersDoNotOverflow() throws {
        let big = UInt64.max - 10
        let a = sample(0, mono: 10 * s, vm: vm(swapouts: big - 1_000))
        let b = sample(1, mono: 11 * s, vm: vm(swapouts: big))
        XCTAssertEqual(try XCTUnwrap(calc.rates(previous: a, current: b).swapOutBytesPerSecond.value),
                       Double(1_000) * Double(page), accuracy: 1)
    }

    func testThirtyTwoBitTickWrap() throws {
        let max32 = UInt64(UInt32.max)
        let a = sample(0, mono: 10 * s, ticks: CPUTicks(user: max32 - 99, system: 0, idle: 0, nice: 0))
        let b = sample(1, mono: 15 * s, ticks: CPUTicks(user: 100, system: 0, idle: 200, nice: 0))
        let r = calc.rates(previous: a, current: b)
        // user delta = 100 + 100 = 200 (wrapped), idle 200.
        XCTAssertEqual(try XCTUnwrap(r.cpuUserPercent.value), 50, accuracy: 1e-9)
        XCTAssertEqual(RateCalculator.delta(5, 3), nil, "64-bit decrease is a reset")
        XCTAssertEqual(RateCalculator.delta(max32, 0, counterBits: 32), 1)
    }

    func testNoTicksElapsedIsInsufficient() {
        let t = CPUTicks(user: 1, system: 1, idle: 1, nice: 1)
        let r = calc.rates(previous: sample(0, mono: 10 * s, ticks: t), current: sample(1, mono: 15 * s, ticks: t))
        XCTAssertEqual(r.cpuUserPercent.validity, .insufficientData)
    }

    func testDiskDriverSetChangeIsDiscontinuity() {
        let r = calc.rates(previous: sample(0, mono: 10 * s),
                           current: sample(1, mono: 15 * s, disk: DiskIOCounters(bytesRead: 9_000_000, bytesWritten: 9_000_000,
                                                                                 readOperations: 1, writeOperations: 1,
                                                                                 driverCount: 3)))
        XCTAssertEqual(r.diskReadBytesPerSecond.validity, .discontinuity)
    }

    func testPageSizeChangeIsDiscontinuity() {
        let r = calc.rates(previous: sample(0, mono: 10 * s), current: sample(1, mono: 15 * s, vm: vm(pageSize: 4_096)))
        XCTAssertEqual(r.swapOutBytesPerSecond.validity, .discontinuity)
    }

    func testStaleness() {
        let m = Measured<Int>.valid(1, unit: "x", source: "t")
        let t0 = MeasurementTimestamp(wallClock: Date(), monotonicNanoseconds: 10 * s)
        let fresh = MeasurementTimestamp(wallClock: Date(), monotonicNanoseconds: 14 * s)
        let old = MeasurementTimestamp(wallClock: Date(), monotonicNanoseconds: 40 * s)
        XCTAssertEqual(m.checkingFreshness(sampledAt: t0, now: fresh, maxAgeSeconds: 15).validity, .valid)
        let stale = m.checkingFreshness(sampledAt: t0, now: old, maxAgeSeconds: 15)
        XCTAssertEqual(stale.validity, .stale)
        XCTAssertNil(stale.value)
        XCTAssertEqual(m.checkingFreshness(sampledAt: old, now: t0, maxAgeSeconds: 15).validity, .stale)
    }

    func testRatesEncodeWithExplicitValidity() throws {
        let r = calc.rates(previous: nil, current: sample(0, mono: 10 * s))
        let json = String(decoding: try SRMJSON.encoder(pretty: false).encode(r), as: UTF8.self)
        XCTAssertTrue(json.contains("\"insufficient_data\""))
        XCTAssertFalse(json.contains("\"value\":0"), "missing values must never encode as zero")
    }
}
