import CryptoKit
import Darwin
import Foundation
import SRMCore
@testable import StorageKit
import XCTest

/// A test-owned temporary directory. Only this directory is ever removed (in `cleanup`).
final class FixtureTree {
    let root: String

    init(_ name: String = "fixture") throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("srm-storagekit-tests-\(UUID().uuidString)-\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        guard let r = realpath(base.path, nil) else { throw POSIXError(.ENOENT) }
        root = String(cString: r)
        free(r)
    }

    func path(_ relative: String) -> String { relative.isEmpty ? root : root + "/" + relative }

    @discardableResult
    func dir(_ relative: String) throws -> String {
        try FileManager.default.createDirectory(atPath: path(relative), withIntermediateDirectories: true)
        return path(relative)
    }

    @discardableResult
    func file(_ relative: String, bytes: Int, random: Bool = false) throws -> String {
        let p = path(relative)
        try FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        var data = Data(count: bytes)
        if random && bytes > 0 {
            data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, bytes) }
        } else if bytes > 0 {
            data.withUnsafeMutableBytes { _ = memset($0.baseAddress, 0x41, bytes) }
        }
        guard FileManager.default.createFile(atPath: p, contents: data) else { throw POSIXError(.EIO) }
        return p
    }

    func symlink(_ relative: String, to target: String) throws {
        try FileManager.default.createSymbolicLink(atPath: path(relative), withDestinationPath: target)
    }

    func hardlink(_ relative: String, to existing: String) throws {
        guard link(path(existing), path(relative)) == 0 else { throw POSIXError(.EIO) }
    }

    /// Restores permissions below the root, then removes the test-owned root only.
    func cleanup() {
        Self.unlock(root)
        try? FileManager.default.removeItem(atPath: root)
    }

    /// Makes a directory readable *before* listing it, so locked (chmod 000) fixture directories are
    /// restored too. Symbolic links are never followed (lstat), so nothing outside the root is touched.
    private static func unlock(_ path: String) {
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return }
        chmod(path, 0o755)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [] {
            unlock(path + "/" + name)
        }
    }
}

/// Thread-safe counter/box for closures.
final class Box<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var v: T
    init(_ v: T) { self.v = v }
    var value: T {
        get { lock.withLock { v } }
        set { lock.withLock { v = newValue } }
    }
    func update(_ f: (inout T) -> Void) { lock.withLock { f(&v) } }
}

func scanOnce(_ root: String, groupDepth: Int = 1, budget: ScanBudget = ScanBudget(),
              shouldStop: () -> ScanStopReason? = { nil }) -> TreeScanResult {
    FileTreeScanner().scan(rootID: "t", rootPath: root, groupDepth: groupDepth, budget: budget,
                           startNanoseconds: 0, monotonicNanoseconds: { 0 }, shouldStop: shouldStop)
}

let fixedNow = MeasurementTimestamp(wallClock: Date(timeIntervalSince1970: 1_800_000_000), monotonicNanoseconds: 500_000_000_000)

func device(_ udid: String, name: String = "iPhone", state: DeviceState = .shutdown,
            availability: AvailabilityState = .available,
            runtime: String = "com.apple.CoreSimulator.SimRuntime.iOS-27-2", size: Int64? = 1_000) -> SimulatorDevice {
    SimulatorDevice(udid: udid, name: name, state: state, availability: availability, runtimeIdentifier: runtime,
                    deviceTypeIdentifier: "com.apple.CoreSimulator.SimDeviceType.iPhone-17", lastUsedAt: nil,
                    reportedDataSizeBytes: size)
}

func runtime(_ id: String = "com.apple.CoreSimulator.SimRuntime.iOS-27-2", version: String = "27.2",
             availability: AvailabilityState = .available) -> SimulatorRuntime {
    SimulatorRuntime(identifier: id, name: "iOS \(version)", platform: "iOS", version: version, buildVersion: "24B1",
                     availability: availability, isInternal: false)
}

func simInventory(_ devices: [SimulatorDevice], runtimes: [SimulatorRuntime] = [runtime()],
                  partial: Bool = false) -> SimulatorInventory {
    SimulatorInventory(runtimes: runtimes, deviceTypes: [], devices: devices, issues: [], isPartial: partial,
                       source: "fixture", collectedAt: fixedNow)
}

func idleActivity(at now: MeasurementTimestamp = fixedNow) -> ActivityObservation {
    ActivityObservation(observedAt: now, xcodeRunning: false, xcodebuildRunning: false, xctestRunning: false,
                        simulatorAppRunning: false, bootedDeviceCount: 0, source: "fixture")
}

func image(_ runtimeID: String = "com.apple.CoreSimulator.SimRuntime.iOS-27-2", size: UInt64 = 8_000_000_000) -> RuntimeImage {
    RuntimeImage(imageID: "IMG-" + runtimeID, runtimeIdentifier: runtimeID, version: "27.2", build: "24B1",
                 platformIdentifier: "com.apple.platform.iphonesimulator", state: "Ready", kind: "Disk Image",
                 reportedBytes: .valid(size, unit: "bytes", source: "fixture"), deletable: true, mounted: true,
                 lastUsedAt: nil)
}

/// A complete measurement of `bytes` allocated (for planner tests).
func completeMeasurement(_ bytes: UInt64, privateBytes: UInt64? = nil) -> StorageMeasurement {
    var t = GroupTally()
    t.addLogical(bytes)
    t.addAllocated(bytes)
    t.addPrivate(privateBytes ?? bytes)
    t.stats.files = 1
    return StorageInventoryBuilder.measurement(t, completeness: ScanCompleteness(status: .complete), privateMeasured: true)
}

/// A git index with these paths, byte for byte as git writes version 2 and 3 (without extensions; the checksum is not read).
func gitIndex(_ paths: [String], version: UInt8 = 2, hashBytes: Int = 20, mode: [UInt8] = [0, 0, 0x81, 0xA4], extensions: [UInt8] = []) -> Data {
    gitIndex(names: paths.map { Array($0.utf8) }, version: version, hashBytes: hashBytes, mode: mode, extensions: extensions)
}

func gitIndex(names paths: [[UInt8]], version: UInt8 = 2, hashBytes: Int = 20, mode: [UInt8] = [0, 0, 0x81, 0xA4], extensions: [UInt8] = []) -> Data {
    var d = Data("DIRC".utf8) + [0, 0, 0, version, 0, 0, UInt8(paths.count >> 8), UInt8(paths.count & 0xFF)]
    for p in paths {
        let name = p, length = min(name.count, 0xFFF)
        var e = [UInt8](repeating: 7, count: 24) + mode + [UInt8](repeating: 0, count: 12) + [UInt8](repeating: 9, count: hashBytes)
        e += [UInt8(length >> 8) | (version == 3 ? 0x40 : 0), UInt8(length & 0xFF)] + (version == 3 ? [0x20, 0] : []) + name
        e += [UInt8](repeating: 0, count: 8 - e.count % 8)
        d += Data(e)
    }
    d += extensions
    return d + (hashBytes == 32 ? Data(SHA256.hash(data: d)) : Data(Insecure.SHA1.hash(data: d)))
}

/// What `NextProject.takesLocks` looks for in an installed Next.js, below a folder.
func installNext(in folder: String, config: String = "lockDistDir: true,") throws {
    let n = folder + "/node_modules/"
    for (p, t) in [("next/package.json", "{}"), ("next/dist/build/lockfile.js", "bindings.lockfileTryAcquireSync(path)"), ("next/dist/server/config-shared.js", config),
                   ("next/dist/build/index.js", "acquireWithRetriesOrExit"), ("next/dist/server/lib/router-utils/setup-dev-bundler.js", "acquireWithRetriesOrExit"),
                   ("@next/swc-darwin-arm64/next-swc.darwin-arm64.node", "x")] {
        try FileManager.default.createDirectory(atPath: (n + p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(t.utf8).write(to: URL(fileURLWithPath: n + p))
    }
}
