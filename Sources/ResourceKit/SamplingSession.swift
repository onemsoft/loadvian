import Foundation
import SRMCore

/// Suspends the sampling loop. Injected so tests run without real time passing.
public protocol SamplingSleeper: Sendable {
    func sleep(nanoseconds: UInt64) async throws
}

public struct TaskSleeper: SamplingSleeper {
    public init() {}
    public func sleep(nanoseconds: UInt64) async throws { try await Task.sleep(nanoseconds: nanoseconds) }
}

/// Configuration of the in-process adaptive sampler. Defaults follow the Phase 02 brief:
/// host every 5 s, process attribution every 10 s, bounded history.
public struct SamplingConfiguration: Sendable, Hashable {
    public var hostIntervalSeconds: Double
    /// Attribution runs on every n-th host tick, n = round(attributionInterval / hostInterval), at least 1.
    public var attributionIntervalSeconds: Double
    /// Under warning pressure the attribution interval is multiplied by this factor (critical: squared),
    /// so the costly process scan does not add load when memory is tight. Host sampling is never stretched.
    public var pressureAttributionStretch: Double
    public var historyCapacity: Int
    /// Ticks buffered for a slow consumer; older ticks are dropped and counted.
    public var streamBufferCapacity: Int

    public init(hostIntervalSeconds: Double = 5, attributionIntervalSeconds: Double = 10,
                pressureAttributionStretch: Double = 2, historyCapacity: Int = 120, streamBufferCapacity: Int = 8) {
        self.hostIntervalSeconds = min(max(hostIntervalSeconds, 0.5), 3600)
        self.attributionIntervalSeconds = min(max(attributionIntervalSeconds, self.hostIntervalSeconds), 3600)
        self.pressureAttributionStretch = max(1, pressureAttributionStretch)
        self.historyCapacity = max(2, historyCapacity)
        self.streamBufferCapacity = max(1, streamBufferCapacity)
    }

    /// Host ticks between attribution scans for a pressure state.
    public func attributionEvery(pressure: MemoryPressureState) -> Int {
        let base = attributionIntervalSeconds / hostIntervalSeconds
        let factor: Double
        switch pressure {
        case .normal: factor = 1
        case .warning: factor = pressureAttributionStretch
        case .critical, .unknown: factor = pressureAttributionStretch * pressureAttributionStretch
        }
        return max(1, Int((base * factor).rounded()))
    }
}

/// Something noteworthy that happened between two ticks.
public enum SamplingEvent: Sendable, Hashable, Codable {
    /// Memory pressure state changed between consecutive samples.
    case pressureChanged(from: String, to: String)
    /// Scheduled ticks were skipped because collection overran its slot (no overlapping collections).
    case ticksSkipped(count: Int)
    /// Ticks were dropped because the consumer did not keep up (bounded buffer).
    case ticksDropped(count: Int)
    /// The attribution scan was deferred because of memory pressure.
    case attributionDeferred(reason: String)
}

/// One sampler tick: the raw host sample, rates against the previous sample and optional attribution.
public struct SamplingTick<Extra: Sendable>: Sendable {
    public var sample: HostSample
    public var rates: HostRates
    public var extra: Extra?
    public var events: [SamplingEvent]
    /// Monotonic time spent collecting this tick (host + attribution): the sampler's own overhead.
    public var collectionSeconds: Double
}

/// Foreground, in-process sampler. Single loop task: collections never overlap. Bounded history,
/// bounded output buffer, cooperative cancellation. Never starts a daemon or a background agent.
public actor SamplingSession<Extra: Sendable> {
    public typealias HostCollect = @Sendable (UInt64) -> HostSample
    public typealias ExtraCollect = @Sendable () async -> Extra

    private let configuration: SamplingConfiguration
    private let collectHost: HostCollect
    private let collectExtra: ExtraCollect?
    private let clock: any SRMClock
    private let sleeper: any SamplingSleeper
    private let calculator: RateCalculator
    public private(set) var history: RingBuffer<HostSample>
    public private(set) var skippedTicks = 0
    public private(set) var droppedTicks = 0

    public init(configuration: SamplingConfiguration = SamplingConfiguration(), clock: any SRMClock = SystemClock(),
                sleeper: any SamplingSleeper = TaskSleeper(), calculator: RateCalculator = RateCalculator(),
                collectHost: @escaping HostCollect, collectExtra: ExtraCollect? = nil) {
        self.configuration = configuration
        self.collectHost = collectHost
        self.collectExtra = collectExtra
        self.clock = clock
        self.sleeper = sleeper
        self.calculator = calculator
        self.history = RingBuffer(capacity: configuration.historyCapacity)
    }

    /// Runs until `maxTicks` ticks were produced, `maxDurationSeconds` elapsed or the consumer/task is cancelled.
    /// At least one bound must be given: an unbounded foreground sampler is not offered in Phase 02.
    public func stream(maxTicks: Int?, maxDurationSeconds: Double?) -> AsyncStream<SamplingTick<Extra>> {
        let (stream, continuation) = AsyncStream<SamplingTick<Extra>>.makeStream(
            bufferingPolicy: .bufferingNewest(configuration.streamBufferCapacity))
        // Strong capture: the loop is bounded (count/duration) and stops on cancellation.
        let task = Task {
            await self.loop(continuation: continuation, maxTicks: maxTicks, maxDurationSeconds: maxDurationSeconds)
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    private func loop(continuation: AsyncStream<SamplingTick<Extra>>.Continuation, maxTicks: Int?,
                      maxDurationSeconds: Double?) async {
        guard maxTicks != nil || maxDurationSeconds != nil else { return }
        let intervalNs = UInt64(configuration.hostIntervalSeconds * 1e9)
        let start = clock.now().monotonicNanoseconds
        let endNs: UInt64? = maxDurationSeconds.map { start &+ UInt64(max(0, $0) * 1e9) }
        var sequence: UInt64 = 0
        var nextDeadline = start
        var ticksSinceAttribution = Int.max / 2
        var pendingEvents: [SamplingEvent] = []

        while !Task.isCancelled {
            if let maxTicks, Int(sequence) >= maxTicks { break }
            let tickStart = clock.now().monotonicNanoseconds
            if let endNs, tickStart > endNs { break }

            let sample = collectHost(sequence)
            let previous = history.last
            let rates = calculator.rates(previous: previous, current: sample)
            var events = pendingEvents
            pendingEvents = []
            if let previous, previous.pressure.state != sample.pressure.state {
                events.append(.pressureChanged(from: previous.pressure.state.label, to: sample.pressure.state.label))
            }

            var extra: Extra?
            if let collectExtra {
                let every = configuration.attributionEvery(pressure: sample.pressure.state)
                let normalEvery = configuration.attributionEvery(pressure: .normal)
                ticksSinceAttribution += 1
                if ticksSinceAttribution >= every {
                    extra = await collectExtra()
                    ticksSinceAttribution = 0
                } else if ticksSinceAttribution >= normalEvery {
                    events.append(.attributionDeferred(reason: "memory pressure \(sample.pressure.state.label)"))
                }
            }
            history.append(sample)
            let tickEnd = clock.now().monotonicNanoseconds
            let tick = SamplingTick(sample: sample, rates: rates, extra: extra, events: events,
                                    collectionSeconds: Double(tickEnd &- tickStart) / 1e9)
            if case .dropped = continuation.yield(tick) {
                droppedTicks += 1
                pendingEvents.append(.ticksDropped(count: 1))
            }
            sequence += 1

            // Fixed-rate schedule. If collection overran, skip the missed slots instead of
            // running collections back-to-back or concurrently.
            nextDeadline &+= intervalNs
            let now = clock.now().monotonicNanoseconds
            if now >= nextDeadline {
                let missed = Int((now - nextDeadline) / max(intervalNs, 1)) + 1
                skippedTicks += missed
                pendingEvents.append(.ticksSkipped(count: missed))
                nextDeadline &+= UInt64(missed) &* intervalNs
            }
            if let maxTicks, Int(sequence) >= maxTicks { break }
            if let endNs, nextDeadline > endNs { break }
            do {
                try await sleeper.sleep(nanoseconds: nextDeadline - clock.now().monotonicNanoseconds.clamped(below: nextDeadline))
            } catch {
                break
            }
        }
    }
}

extension UInt64 {
    /// Returns self, or `bound` when self is greater (so `bound - x` cannot underflow).
    func clamped(below bound: UInt64) -> UInt64 { Swift.min(self, bound) }
}
