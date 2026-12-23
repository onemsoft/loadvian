import Darwin
import Foundation

/// Free space of the volume that holds one folder, with the identity of both (M10-R1, D-253). Two readings may only be
/// compared when folder and volume are the same.
public struct VolumeSpace: Sendable, Hashable {
    public var folder: FileIdentity
    public var volume: UUID
    public var availableBytes: UInt64

    public init(folder: FileIdentity, volume: UUID, availableBytes: UInt64) {
        self.folder = folder
        self.volume = volume
        self.availableBytes = availableBytes
    }

    /// Everything is read from one descriptor. Nil when any part is unavailable, for example on a volume without a UUID.
    public static func read(_ path: String) -> VolumeSpace? {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        var fs = statfs()
        guard fstat(fd, &st) == 0, fstatfs(fd, &fs) == 0 else { return nil }
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.volattr = attrgroup_t(bitPattern: Int32(bitPattern: UInt32(ATTR_VOL_INFO))) | attrgroup_t(ATTR_VOL_UUID)
        // Length (4 bytes), then the UUID.
        var buffer = [UInt8](repeating: 0, count: 20)
        guard fgetattrlist(fd, &list, &buffer, buffer.count, 0) == 0,
              buffer.withUnsafeBytes({ $0.loadUnaligned(as: UInt32.self) }) == 20 else { return nil }
        let u = Array(buffer[4...])
        let uuid = UUID(uuid: (u[0], u[1], u[2], u[3], u[4], u[5], u[6], u[7], u[8], u[9], u[10], u[11], u[12], u[13], u[14], u[15]))
        return VolumeSpace(folder: FileIdentity(device: UInt64(bitPattern: Int64(st.st_dev)), inode: UInt64(st.st_ino)), volume: uuid,
                           availableBytes: UInt64(fs.f_bavail) * UInt64(fs.f_bsize))
    }

    /// The two values, only when both were read on the volume of the folder an operation worked in.
    public static func comparable(_ before: VolumeSpace?, _ after: VolumeSpace?, in root: FileIdentity) -> (before: UInt64, after: UInt64)? {
        guard let before, let after, before.folder == root, after.folder == root, before.volume == after.volume else { return nil }
        return (before.availableBytes, after.availableBytes)
    }
}
