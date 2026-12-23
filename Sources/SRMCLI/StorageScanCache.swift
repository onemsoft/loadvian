import Foundation
import SRMCore
import StorageKit

/// Persisted result of the last on-demand developer storage scan (Caches; bounded by the inventory limits).
/// The app writes it; `loadvian recommendations` (M11) only reads it.
public enum StorageScanCache {
    public static func url(fileManager: FileManager = .default) -> URL? {
        fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.onemsoft.labs.loadvian", isDirectory: true)
            .appendingPathComponent("developer-storage.json")
    }

    /// Bounded read (M7-B.1 Low, enforced on the descriptor in M7-B.2): an inventory within the scan limits
    /// is far smaller; a larger file is ignored.
    public static let maxFileBytes = 8 * 1_048_576

    public static func load(_ url: URL?) -> StorageInventory? {
        guard let url, let data = PrivateFile.read(url, maxBytes: maxFileBytes) else { return nil }
        return try? SRMJSON.decoder().decode(StorageInventory.self, from: data)
    }

    /// Written as a new 0600 file and renamed into place; false when nothing was written (no file with
    /// broader permissions is ever left behind; the cache is optional).
    @discardableResult
    public static func save(_ inv: StorageInventory, to url: URL?) -> Bool {
        guard let url, let data = try? SRMJSON.encoder(pretty: false).encode(inv) else { return false }
        do { try PrivateFile.write(data, to: url) } catch { return false }
        return true
    }
}
