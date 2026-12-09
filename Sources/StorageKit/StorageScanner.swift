import Foundation
import SRMCore

/// Which observation level host conditions allow (storage-intelligence.md §4).
public enum ObservationLevel: String, Sendable, Hashable, Codable {
    /// Detailed bounded traversal is allowed (pressure is known and normal).
    case detailed
    /// Lightweight inventory only: root metadata, one-level entry counts, simulator and runtime inventory.
    case lightweight
    /// Only existence checks and volume capacity; no directory listing at all.
    case minimal
}

public enum ScanPolicy {
    /// Detailed scans need known, normal pressure. Warning, critical and unknown pressure refuse them;
    /// there is deliberately no force option.
    public static func detailedScanRefusal(_ pressure: MemoryPressureState) -> DiagnosticError? {
        switch pressure {
        case .normal: return nil
        case .warning, .critical:
            return DiagnosticError(code: .unsafeConditions,
                                   message: "detailed storage scan refused: memory pressure is \(pressure.label); retry when it is normal",
                                   context: ["pressure": pressure.label])
        case .unknown:
            return DiagnosticError(code: .unsafeConditions,
                                   message: "detailed storage scan refused: memory pressure is unknown (never treated as normal)",
                                   context: ["pressure": pressure.label])
        }
    }

    /// The richest observation level allowed for a pressure state.
    public static func level(for pressure: MemoryPressureState) -> ObservationLevel {
        switch pressure {
        case .normal: .detailed
        case .warning: .lightweight
        case .critical, .unknown: .minimal
        }
    }
}

/// One allowed root to scan in detail.
public struct ScanRequest: Sendable, Hashable {
    public var root: StorageRoot
    /// Absolute canonical path of the root (resolved by `StorageRootResolver`).
    public var path: String

    public init(root: StorageRoot, path: String) {
        self.root = root
        self.path = path
    }
}

/// Runs detailed scans one at a time with a shared budget, cooperative cancellation and periodic
/// pressure checks. A second concurrent scan on the same scanner is refused.
public actor StorageScanner {
    private let pressure: @Sendable () -> MemoryPressureState
    private let monotonicNanoseconds: @Sendable () -> UInt64
    private let walker = FileTreeScanner()
    private var running = false
    /// Pressure readings taken during the last scan (for tests and reports).
    public private(set) var pressureChecks = 0

    public init(pressure: @escaping @Sendable () -> MemoryPressureState,
                monotonicNanoseconds: @escaping @Sendable () -> UInt64 = { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }) {
        self.pressure = pressure
        self.monotonicNanoseconds = monotonicNanoseconds
    }

    /// Scans the requests sequentially. Throws `unsafe_conditions` before starting when pressure is not
    /// normal; once started, a pressure change stops the scan and returns partial results.
    public func scan(_ requests: [ScanRequest], budget: ScanBudget,
                     progress: (@Sendable (ScanProgress) -> Void)? = nil) throws(DiagnosticError) -> [TreeScanResult] {
        guard !running else {
            throw DiagnosticError(code: .unsafeConditions, message: "another detailed storage scan is already running")
        }
        pressureChecks = 1
        if let refusal = ScanPolicy.detailedScanRefusal(pressure()) { throw refusal }
        running = true
        defer { running = false }

        let start = monotonicNanoseconds()
        var results: [TreeScanResult] = []
        var used = 0
        var stopped: ScanStopReason?
        for request in requests {
            if let stop = stopped {
                results.append(TreeScanResult(rootID: request.root.id, groups: [:], total: GroupTally(), stopReason: stop,
                                              incompleteReasons: ["not_started"], rootError: nil, durationSeconds: 0,
                                              peakOpenDirectories: 0, hardLinkIdentitiesRetained: 0))
                continue
            }
            var checks = 0
            let r = walker.scan(
                rootID: request.root.id, rootPath: request.path, groupDepth: request.root.groupDepth, budget: budget,
                entriesAlreadyUsed: used, startNanoseconds: start, monotonicNanoseconds: monotonicNanoseconds,
                shouldStop: {
                    if Task.isCancelled { return .cancelled }
                    checks += 1
                    return self.pressureIsSafe() ? nil : .pressureUnsafe
                },
                progress: progress)
            pressureChecks += checks
            used += r.total.stats.entries
            stopped = r.stopReason
            results.append(r)
        }
        return results
    }

    private nonisolated func pressureIsSafe() -> Bool {
        ScanPolicy.detailedScanRefusal(pressure()) == nil
    }
}
