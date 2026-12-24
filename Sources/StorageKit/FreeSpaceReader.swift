import Darwin
import SRMCore

/// Free space of one volume for a reader that asks every few seconds (D-412). What macOS could still free by itself is asked
/// for at most once a minute, because the answer comes from another process and costs about 15 ms. The free blocks are read each
/// time, so that a disk that fills up shows at once.
public struct FreeSpaceReader: Sendable {
    public static let interval: UInt64 = 60_000_000_000
    private let path: String
    private let free: @Sendable (String) -> Int64?
    private let full: @Sendable (String) -> Int64?
    private var purgeable: (bytes: Int64, at: UInt64)?

    public init(path: String) {
        self.init(path: path, free: { p in
            var s = statfs()
            guard statfs(p, &s) == 0 else { return nil }
            return Int64(clamping: UInt64(s.f_bavail) &* UInt64(s.f_bsize))
        }, full: { p in
            let v = DarwinVolumeCapacityProbe().volume(path: p, label: "~", at: SystemClock().now())
            return v.availableForImportantUsageBytes.isValid ? v.availableForImportantUsageBytes.value
                : v.availableBytes.isValid ? v.availableBytes.value : nil
        })
    }

    init(path: String, free: @escaping @Sendable (String) -> Int64?, full: @escaping @Sendable (String) -> Int64?) {
        self.path = path
        self.free = free
        self.full = full
    }

    /// Nil when it cannot be read: unknown, never 0.
    public mutating func available(at now: UInt64) -> Int64? {
        guard let blocks = free(path) else {
            purgeable = nil
            return full(path)
        }
        if let p = purgeable, now >= p.at, now - p.at < Self.interval { return blocks + p.bytes }
        guard let all = full(path) else { return nil }
        purgeable = (max(all - blocks, 0), now)
        return all
    }
}
