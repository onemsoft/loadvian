import Foundation
import IPCKit
import LeaseKit

/// Bounded exponential reconnection backoff. Pure and deterministic (no jitter needed for one
/// local client): 1 s, 2 s, 4 s, 8 s, 16 s, then `maximum`. Success resets it.
public struct ReconnectBackoff: Sendable, Hashable {
    public let initialSeconds: Double
    public let maximumSeconds: Double
    public private(set) var failures = 0

    public init(initialSeconds: Double = 1, maximumSeconds: Double = 30) {
        self.initialSeconds = max(0.1, initialSeconds)
        self.maximumSeconds = max(self.initialSeconds, maximumSeconds)
    }

    /// Delay before the next attempt after one more failure.
    public mutating func recordFailure() -> Double {
        failures += 1
        let exponent = min(failures - 1, 16)
        return min(maximumSeconds, initialSeconds * Double(1 << exponent))
    }

    public mutating func reset() { failures = 0 }
}

/// What the app knows about the daemon right now.
public enum DaemonConnectionState: Sendable, Hashable {
    /// Nothing attempted yet.
    case idle
    case connecting
    case connected(NegotiatedProtocol, mode: AuthorityMode)
    /// No daemon listens on the socket. `retryIn` is the bounded backoff delay.
    case notRunning(retryInSeconds: Double)
    case incompatible(daemonMinimum: Int, daemonMaximum: Int)
    /// Lost or failing; the reason is a language-independent token.
    case unreachable(reason: String, retryInSeconds: Double)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    /// Starting a service helps only when none runs: next to an incompatible or unresponsive one the instance lock refuses it (M12).
    public var canStartService: Bool {
        if case .notRunning = self { return true }
        return false
    }

    public var negotiated: NegotiatedProtocol? {
        if case .connected(let n, _) = self { return n }
        return nil
    }

    public var isRecovery: Bool {
        if case .connected(_, .recovery) = self { return true }
        return false
    }

    public static func failed(_ failure: DaemonCallFailure, retryIn: Double) -> DaemonConnectionState {
        switch failure {
        case .notRunning: .notRunning(retryInSeconds: retryIn)
        case .incompatible(let lo, let hi): .incompatible(daemonMinimum: lo, daemonMaximum: hi)
        case .timeout: .unreachable(reason: "timeout", retryInSeconds: retryIn)
        case .transport(let r): .unreachable(reason: r, retryInSeconds: retryIn)
        case .protocolError(let b): .unreachable(reason: b.code.rawValue, retryInSeconds: retryIn)
        }
    }
}

/// Provenance of a displayed value. Every metric in the app carries one, so a stale or synthetic
/// value is never presented as a live observation.
public enum DataFreshness: Sendable, Hashable {
    case live
    case stale(ageSeconds: Double)
    case unavailable
    /// Synthetic data from the isolated demo namespace.
    case demo

    /// `live` while younger than `staleAfter`; `stale` after; `unavailable` without a value.
    public static func evaluate(observedAt: Date?, now: Date, staleAfterSeconds: Double) -> DataFreshness {
        guard let observedAt else { return .unavailable }
        let age = max(0, now.timeIntervalSince(observedAt))
        return age <= staleAfterSeconds ? .live : .stale(ageSeconds: age)
    }

    /// Maps the daemon's snapshot status.
    public static func from(_ status: SnapshotStatus, ageSeconds: Double?) -> DataFreshness {
        switch status {
        case .fresh: .live
        case .stale: .stale(ageSeconds: ageSeconds ?? 0)
        case .unavailable, .disabled: .unavailable
        }
    }
}

/// Polling cadence. The app samples less when it is in the background and stops daemon polling
/// entirely while disconnected (reconnects follow the backoff instead).
public struct RefreshCadence: Sendable, Hashable {
    public var hostSampleSeconds: Double
    public var daemonPollSeconds: Double
    public var attributionSeconds: Double

    public init(hostSampleSeconds: Double, daemonPollSeconds: Double, attributionSeconds: Double) {
        self.hostSampleSeconds = hostSampleSeconds
        self.daemonPollSeconds = daemonPollSeconds
        self.attributionSeconds = attributionSeconds
    }

    /// `interval` is the user's foreground setting (1–10 s). Background: 5× slower, at least 15 s.
    /// Process attribution (a process table walk) runs at most every 5 s and only when visible.
    public static func make(interval: Double, active: Bool) -> RefreshCadence {
        let base = min(10, max(1, interval))
        if active {
            return RefreshCadence(hostSampleSeconds: base, daemonPollSeconds: max(2, base * 2),
                                  attributionSeconds: max(5, base * 2.5))
        }
        let slow = max(15, base * 5)
        return RefreshCadence(hostSampleSeconds: slow, daemonPollSeconds: slow * 2, attributionSeconds: .infinity)
    }
}
