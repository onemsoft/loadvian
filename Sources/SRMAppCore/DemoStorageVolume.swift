import Foundation
import StorageKit

extension DemoStorageFixture {
    /// Synthetic volume: 494 GB total, 120 GB available, 18 GB purgeable.
    public static func volume(at now: Date) -> VolumeReading {
        VolumeReading(collectedAt: now, totalBytes: 494_000_000_000, availableBytes: 120_000_000_000,
                      importantUsageBytes: 138_000_000_000)
    }
}
