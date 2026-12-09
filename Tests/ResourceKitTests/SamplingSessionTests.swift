import Foundation
@testable import ResourceKit
import SRMCore
import XCTest

/// Advances the manual clock instead of sleeping, so tests are instant and deterministic.
private struct ClockSleeper: SamplingSleeper {
    let clock: ManualClock
    func sleep(nanoseconds: UInt64) async throws {
        try Task.checkCancellation()
        clock.advance(nanoseconds: nanoseconds)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.withLock { value += 1; return value } }
    var count: Int { lock.withLock { value } }
}

private func collector(clock: ManualClock, pressure: @escaping @Sendable (UInt64) -> Int = { _ in 1 },
                       collectionSeconds: @escaping @Sendable (UInt64) -> Double = { _ in 0.01 })
    -> @Sendable (UInt64) -> HostSample {
    { seq in
        clock.advance(seconds: collectionSeconds(seq))
        let swapouts = 1_000 + seq * 10
        let vm = VMCounters(pageSizeBytes: 16_384, freePages: 1, activePages: 1, inactivePages: 1, speculativePages: 0,
                            wiredPages: 1, purgeablePages: 0, compressorPages: 1, internalPages: 1, externalPages: 1,
                            cumulativeSwapins: 0, cumulativeSwapouts: swapouts, cumulativeCompressions: 0,
                            cumulativeDecompressions: 0, cumulativePageins: 0, cumulativePageouts: 0)
        return HostSample(sequence: seq, collectedAt: clock.now(),
                          bootTimeMicroseconds: .valid(1, unit: "us", source: "t"),
                          pressure: MemoryPressureReading(level: .valid(pressure(seq), unit: "level", source: "t")),
                          swap: .missing(unit: "bytes", source: "t", validity: .unavailable),
                          vmCounters: .valid(vm, unit: "pages", source: "t"),
                          cpuTicks: .missing(unit: "ticks", source: "t", validity: .unsupported),
                          loadAverages: .missing(unit: "x", source: "t", validity: .unsupported),
                          diskIO: .missing(unit: "bytes", source: "t", validity: .unsupported))
    }
}

final class SamplingSessionTests: XCTestCase {
    func testBoundedByCountWithRates() async {
        let clock = ManualClock()
        let session = SamplingSession<Int>(configuration: SamplingConfiguration(hostIntervalSeconds: 5),
                                           clock: clock, sleeper: ClockSleeper(clock: clock),
                                           collectHost: collector(clock: clock))
        var ticks: [SamplingTick<Int>] = []
        for await t in await session.stream(maxTicks: 4, maxDurationSeconds: nil) { ticks.append(t) }
        XCTAssertEqual(ticks.count, 4)
        XCTAssertEqual(ticks.map(\.sample.sequence), [0, 1, 2, 3])
        XCTAssertEqual(ticks[0].rates.swapOutBytesPerSecond.validity, .insufficientData)
        XCTAssertEqual(ticks[1].rates.swapOutBytesPerSecond.validity, .valid)
        XCTAssertEqual(ticks[1].rates.intervalSeconds.value ?? 0, 5, accuracy: 0.001)
        XCTAssertTrue(ticks.allSatisfy { $0.events.isEmpty })
        let historyCount = await session.history.count
        XCTAssertEqual(historyCount, 4)
    }

    func testBoundedByDuration() async {
        let clock = ManualClock()
        let session = SamplingSession<Int>(configuration: SamplingConfiguration(hostIntervalSeconds: 2),
                                           clock: clock, sleeper: ClockSleeper(clock: clock),
                                           collectHost: collector(clock: clock))
        var n = 0
        for await _ in await session.stream(maxTicks: nil, maxDurationSeconds: 7) { n += 1 }
        XCTAssertEqual(n, 4, "ticks at 0, 2, 4, 6 s")
    }

    func testUnboundedIsRefused() async {
        let clock = ManualClock()
        let session = SamplingSession<Int>(clock: clock, sleeper: ClockSleeper(clock: clock), collectHost: collector(clock: clock))
        var n = 0
        for await _ in await session.stream(maxTicks: nil, maxDurationSeconds: nil) { n += 1 }
        XCTAssertEqual(n, 0)
    }

    func testHistoryIsBounded() async {
        let clock = ManualClock()
        let session = SamplingSession<Int>(configuration: SamplingConfiguration(hostIntervalSeconds: 1, historyCapacity: 3),
                                           clock: clock, sleeper: ClockSleeper(clock: clock),
                                           collectHost: collector(clock: clock))
        for await _ in await session.stream(maxTicks: 10, maxDurationSeconds: nil) {}
        let history = await session.history
        XCTAssertEqual(history.count, 3)
        XCTAssertEqual(history.droppedCount, 7)
        XCTAssertEqual(history.elements.map(\.sequence), [7, 8, 9])
    }

    func testOverrunSkipsTicksInsteadOfOverlapping() async {
        let clock = ManualClock()
        // Tick 1 takes 12 s with a 5 s interval: the slots at 10 s are skipped and reported.
        let session = SamplingSession<Int>(configuration: SamplingConfiguration(hostIntervalSeconds: 5),
                                           clock: clock, sleeper: ClockSleeper(clock: clock),
                                           collectHost: collector(clock: clock, collectionSeconds: { $0 == 1 ? 12 : 0.01 }))
        var ticks: [SamplingTick<Int>] = []
        for await t in await session.stream(maxTicks: 3, maxDurationSeconds: nil) { ticks.append(t) }
        XCTAssertEqual(ticks.count, 3)
        XCTAssertTrue(ticks[2].events.contains { if case .ticksSkipped = $0 { return true }; return false })
        let skipped = await session.skippedTicks
        XCTAssertGreaterThan(skipped, 0)
    }

    func testAttributionCadenceAndPressureStretch() async {
        let clock = ManualClock()
        let calls = Counter()
        // Pressure is warning from tick 4 on: attribution every 2 ticks becomes every 4 ticks.
        let session = SamplingSession<Int>(
            configuration: SamplingConfiguration(hostIntervalSeconds: 5, attributionIntervalSeconds: 10),
            clock: clock, sleeper: ClockSleeper(clock: clock),
            collectHost: collector(clock: clock, pressure: { $0 >= 4 ? 2 : 1 }),
            collectExtra: { calls.next() })
        var ticks: [SamplingTick<Int>] = []
        for await t in await session.stream(maxTicks: 12, maxDurationSeconds: nil) { ticks.append(t) }
        let withExtra = ticks.filter { $0.extra != nil }.map(\.sample.sequence)
        XCTAssertEqual(withExtra.first, 0, "first tick always attributes")
        XCTAssertTrue(withExtra.contains(2))
        XCTAssertTrue(ticks.contains { $0.events.contains(.pressureChanged(from: "normal", to: "warning")) })
        XCTAssertTrue(ticks.contains { $0.events.contains { if case .attributionDeferred = $0 { return true }; return false } })
        XCTAssertLessThan(calls.count, 7, "fewer scans under pressure than the normal cadence (6 + 1)")
    }

    func testCancellationStopsLoop() async {
        let clock = ManualClock()
        let session = SamplingSession<Int>(configuration: SamplingConfiguration(hostIntervalSeconds: 1),
                                           clock: clock, sleeper: ClockSleeper(clock: clock),
                                           collectHost: collector(clock: clock))
        var n = 0
        for await _ in await session.stream(maxTicks: 1_000, maxDurationSeconds: nil) {
            n += 1
            if n == 3 { break }
        }
        XCTAssertEqual(n, 3)
    }

    func testConfigurationClamps() {
        let c = SamplingConfiguration(hostIntervalSeconds: 0.01, attributionIntervalSeconds: 0.001, historyCapacity: 0)
        XCTAssertEqual(c.hostIntervalSeconds, 0.5)
        XCTAssertEqual(c.attributionIntervalSeconds, 0.5)
        XCTAssertEqual(c.historyCapacity, 2)
        XCTAssertEqual(SamplingConfiguration().attributionEvery(pressure: .normal), 2)
        XCTAssertEqual(SamplingConfiguration().attributionEvery(pressure: .warning), 4)
        XCTAssertEqual(SamplingConfiguration().attributionEvery(pressure: .critical), 8)
        XCTAssertEqual(SamplingConfiguration().attributionEvery(pressure: .unknown(rawLevel: nil)), 8)
    }

    func testRingBuffer() {
        var r = RingBuffer<Int>(capacity: 3)
        XCTAssertNil(r.last)
        for i in 1...5 { r.append(i) }
        XCTAssertEqual(r.elements, [3, 4, 5])
        XCTAssertEqual(r.last, 5)
        XCTAssertEqual(r.droppedCount, 2)
    }
}
