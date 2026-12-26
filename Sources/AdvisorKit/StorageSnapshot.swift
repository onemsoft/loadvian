import Darwin
import Foundation
import StorageKit

/// The last complete looks at this Mac, kept so that a plan can be shown at once, also while memory pressure forbids a new look
/// (D-445). It is shown with its age and gives no right to anything: every way to clean reads its object again.
public struct StorageSnapshot: Sendable, Hashable, Codable {
    static let currentVersion = 1

    public var version = StorageSnapshot.currentVersion
    /// Each part has the date of its own look.
    public var map: StorageMap?
    public var review: CleanupReview?
    public var discovery: DiscoveryReport?
    /// Sizes of an older map, for what grew since. Only places that were measured to the end.
    public var earlier: Sizes?

    public struct Sizes: Sendable, Hashable, Codable {
        public var at: Date
        public var bytes: [String: UInt64]

        public init(_ m: StorageMap) {
            (at, bytes) = (m.collectedAt, Dictionary(m.areas.compactMap { a in a.state == .complete ? a.allocatedBytes.map { (a.id, $0) } : nil }, uniquingKeysWith: { a, _ in a }))
        }
    }

    /// The place that grew the most between the two maps.
    public var largestGrowth: (area: StorageMapArea, before: UInt64, since: Date)? {
        guard let map, let earlier, earlier.at < map.collectedAt else { return nil }
        return map.areas.compactMap { a -> (area: StorageMapArea, before: UInt64, since: Date)? in
            guard a.state == .complete, let now = a.allocatedBytes, let before = earlier.bytes[a.id], now > before else { return nil }
            return (a, before, earlier.at)
        }.max { (($0.area.allocatedBytes ?? 0) - $0.before, $1.area.id) < (($1.area.allocatedBytes ?? 0) - $1.before, $0.area.id) }
    }

    public init(map: StorageMap? = nil, review: CleanupReview? = nil, discovery: DiscoveryReport? = nil) {
        (self.map, self.review, self.discovery) = (map, review, discovery)
    }

    /// Of the oldest part.
    public var measuredAt: Date? { [map?.collectedAt, review?.createdAt, discovery?.collectedAt].compactMap { $0 }.min() }

    /// Without what is gone meanwhile. Looks up names only, so it is allowed at any memory pressure.
    func withoutMissing(home: String, exists: (String) -> Bool) -> StorageSnapshot {
        var s = self
        func there(_ p: String) -> Bool { exists(p.hasPrefix("~/") ? home + p.dropFirst() : p) }
        // Other locations are words, such as the way in Xcode.
        s.review?.candidates.removeAll { ($0.location.hasPrefix("~/") || $0.location.hasPrefix("/")) && !there($0.location) }
        for i in (s.discovery?.projects ?? []).indices { s.discovery?.projects[i].dependencies.removeAll { !there($0.path) } }
        s.discovery?.largeFiles.removeAll { !there($0.path) }
        return s
    }
}

public struct StorageSnapshotStore: Sendable {
    static let maxBytes = 32 * 1_048_576
    /// Two looks closer together than this say nothing about growth.
    static let comparedAfter: TimeInterval = 20 * 3_600
    let home: String
    let url: URL

    public init(home: String) {
        (self.home, url) = (home, URL(fileURLWithPath: home + "/Library/Application Support/Loadvian/storage-snapshot.json"))
    }

    /// Nil: none, damaged, of another version, or from the future.
    public func load(now: Date) -> StorageSnapshot? {
        guard let d = PrivateFile.read(url, maxBytes: Self.maxBytes), let s = try? JSONDecoder().decode(StorageSnapshot.self, from: d), s.version == StorageSnapshot.currentVersion,
              s.measuredAt != nil, ![s.map?.collectedAt, s.review?.createdAt, s.discovery?.collectedAt].contains(where: { $0.map { $0 > now.addingTimeInterval(60) } == true }) else { return nil }
        return s.withoutMissing(home: home) {
            var st = stat()
            return lstat($0, &st) == 0 || errno != ENOENT
        }
    }

    /// Replaces the parts that are given. A look that ended early never replaces a complete one.
    @discardableResult
    public func save(map: StorageMap? = nil, review: CleanupReview? = nil, discovery: DiscoveryReport? = nil, now: Date) -> Bool {
        var s = load(now: now) ?? StorageSnapshot()
        if let map, map.stop == nil || s.map == nil || s.map?.stop != nil {
            if let old = s.map, map.collectedAt.timeIntervalSince(old.collectedAt) >= Self.comparedAfter { s.earlier = .init(old) }
            s.map = map
        }
        if let review { s.review = review }
        if let discovery, discovery.stop == nil || s.discovery == nil || s.discovery?.stop != nil { s.discovery = discovery }
        guard s.measuredAt != nil, let d = try? JSONEncoder().encode(s), d.count <= Self.maxBytes else { return false }
        return (try? PrivateFile.write(d, to: url)) != nil
    }
}
