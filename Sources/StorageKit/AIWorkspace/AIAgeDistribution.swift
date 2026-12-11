import Foundation

// M8-C (D-179): aggregate modification-age distribution, collected during the same traversal as the
// inventory (no second recursive scan). Modification age is not last-use age: an old file is not
// unused, orphaned or safe to delete. Every bucket stays protected.

/// Modification-age bucket. Boundaries use completed days `d = floor((reference - mtime) / 86 400)`:
/// `0–7` is `d <= 7`, `8–30` is `8 <= d <= 30`, and so on; `more than 365` is `d >= 366`.
public enum ModificationAgeBucket: String, Sendable, Hashable, Codable, CaseIterable, Comparable, CodingKeyRepresentable {
    case days0to7 = "0-7d"
    case days8to30 = "8-30d"
    case days31to90 = "31-90d"
    case days91to180 = "91-180d"
    case days181to365 = "181-365d"
    case over365 = "over-365d"
    /// Missing, invalid (`<= 0`, not finite) or future-dated relative to the scan reference.
    case unknown

    public static func < (lhs: Self, rhs: Self) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }

    /// Classifies one modification time against the fixed reference of a scan (seconds since 1970).
    /// Future-dated files (modified after the reference, including during the scan) are `unknown`:
    /// they are never claimed to be old, and never claimed to be recent either.
    public static func bucket(modification: Double?, reference: Double) -> ModificationAgeBucket {
        guard let m = modification, m.isFinite, m > 0, reference.isFinite, m <= reference else { return .unknown }
        let days = ((reference - m) / 86_400).rounded(.down)
        switch days {
        case ...7: return .days0to7
        case ...30: return .days8to30
        case ...90: return .days31to90
        case ...180: return .days91to180
        case ...365: return .days181to365
        default: return .over365
        }
    }
}

public struct AgeBucketTally: Sendable, Hashable, Codable {
    public var files: Int = 0
    public var logicalBytes: UInt64 = 0
    public var allocatedBytes: UInt64 = 0

    public init(files: Int = 0, logicalBytes: UInt64 = 0, allocatedBytes: UInt64 = 0) {
        self.files = files
        self.logicalBytes = logicalBytes
        self.allocatedBytes = allocatedBytes
    }

    mutating func merge(_ o: AgeBucketTally) {
        files += o.files
        logicalBytes = logicalBytes.addingReportingOverflow(o.logicalBytes).overflow ? .max : logicalBytes + o.logicalBytes
        allocatedBytes = allocatedBytes.addingReportingOverflow(o.allocatedBytes).overflow ? .max : allocatedBytes + o.allocatedBytes
    }
}

/// Regular files only, counted after hard-link de-duplication (the same rule as the inventory totals):
/// a file is in exactly one bucket, so bucket sums never exceed the inventory's file count and bytes.
public struct ModificationAgeHistogram: Sendable, Hashable, Codable {
    public var buckets: [ModificationAgeBucket: AgeBucketTally] = [:]
    /// Files modified after the scan reference (part of `unknown`).
    public var futureDatedFiles = 0
    /// M8-D (D-184): exact split at a requested minimum age, collected in the same traversal (nil: none).
    public var threshold: AgeThresholdTally?

    public init() {}

    mutating func add(modification: Double?, reference: Double, logical: UInt64, allocated: UInt64,
                      thresholdDays: Int? = nil) {
        let b = ModificationAgeBucket.bucket(modification: modification, reference: reference)
        if b == .unknown, let m = modification, m.isFinite, m > reference { futureDatedFiles += 1 }
        let one = AgeBucketTally(files: 1, logicalBytes: logical, allocatedBytes: allocated)
        buckets[b, default: AgeBucketTally()].merge(one)
        if let days = thresholdDays {
            var t = threshold ?? AgeThresholdTally(days: days)
            switch AIAgeThreshold.compare(modification: modification, reference: reference, days: days) {
            case .older: t.older.merge(one)
            case .notOlder: t.notOlder.merge(one)
            case .unknown: t.unknown.merge(one)
            }
            threshold = t
        }
    }

    public mutating func merge(_ o: ModificationAgeHistogram) {
        for (k, v) in o.buckets { buckets[k, default: AgeBucketTally()].merge(v) }
        futureDatedFiles += o.futureDatedFiles
        if let ot = o.threshold {
            if var t = threshold {
                // Different cut points cannot be combined: the split becomes unavailable, never approximated.
                if t.days == ot.days { t.merge(ot) } else { t.mismatched = true }
                threshold = t
            } else {
                threshold = ot
            }
        }
    }

    public var files: Int { buckets.values.reduce(0) { $0 + $1.files } }

    /// Every bucket in order (empty ones included) for stable output.
    public var ordered: [(bucket: ModificationAgeBucket, tally: AgeBucketTally)] {
        ModificationAgeBucket.allCases.map { ($0, buckets[$0] ?? AgeBucketTally()) }
    }
}

/// M8-D (D-184): configurable minimum modification age. "Older than N days" means `d > N` completed days
/// (`d = floor((reference - mtime) / 86 400)`, the bucket rule). Exact for any N: it is counted per file in the
/// same traversal, never derived from histogram buckets. Modification age is not last use.
public enum AIAgeThreshold {
    public static let presets = [30, 60, 90, 180, 365]
    public static let range = 1...3_650

    public enum Comparison: Sendable, Hashable { case older, notOlder, unknown }

    public static func isValid(_ days: Int) -> Bool { range.contains(days) }

    public static func compare(modification: Double?, reference: Double, days: Int) -> Comparison {
        guard let m = modification, m.isFinite, m > 0, reference.isFinite, m <= reference else { return .unknown }
        let completed = ((reference - m) / 86_400).rounded(.down)
        return completed > Double(days) ? .older : .notOlder
    }
}

/// Regular files split at one threshold. `unknown` holds missing, invalid and future-dated times: it is never
/// counted as old and never as recent.
public struct AgeThresholdTally: Sendable, Hashable, Codable {
    public var days: Int
    public var older = AgeBucketTally()
    public var notOlder = AgeBucketTally()
    public var unknown = AgeBucketTally()
    /// Merged from scans with different thresholds: the split is unusable.
    public var mismatched = false

    public init(days: Int) { self.days = days }

    mutating func merge(_ o: AgeThresholdTally) {
        older.merge(o.older)
        notOlder.merge(o.notOlder)
        unknown.merge(o.unknown)
        mismatched = mismatched || o.mismatched
    }

    /// Every counted file is older than the threshold (no recent and no uncertain file).
    public var entirelyOlder: Bool { !mismatched && older.files > 0 && notOlder.files == 0 && unknown.files == 0 }
}

/// Reported age distribution of one scope (family, category, total). Bytes are allocated/logical of
/// regular files only; a partial scope has an incomplete distribution and says so.
public struct AIAgeDistribution: Sendable, Hashable, Codable {
    public struct Bucket: Sendable, Hashable, Codable {
        public var bucket: ModificationAgeBucket
        public var files: Int
        public var logicalBytes: UInt64
        public var allocatedBytes: UInt64
    }

    /// Fixed reference timestamp of the scan (scan start).
    public var reference: Date
    public var buckets: [Bucket]
    public var futureDatedFiles: Int
    public var complete: Bool
    /// Always `modification-time`: never access time, never last use.
    public var basis: String
    public var disposition: AIArtifactDisposition

    public init(_ h: ModificationAgeHistogram, reference: Date, complete: Bool) {
        self.reference = reference
        self.buckets = h.ordered.map { Bucket(bucket: $0.bucket, files: $0.tally.files, logicalBytes: $0.tally.logicalBytes,
                                              allocatedBytes: $0.tally.allocatedBytes) }
        self.futureDatedFiles = h.futureDatedFiles
        self.complete = complete
        self.basis = "modification-time"
        self.disposition = .protected
    }

    public var histogram: ModificationAgeHistogram {
        var h = ModificationAgeHistogram()
        for b in buckets where b.files > 0 || b.allocatedBytes > 0 {
            h.buckets[b.bucket] = AgeBucketTally(files: b.files, logicalBytes: b.logicalBytes, allocatedBytes: b.allocatedBytes)
        }
        h.futureDatedFiles = futureDatedFiles
        return h
    }
}
