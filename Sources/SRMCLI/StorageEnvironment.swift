import Foundation
import HostIntelKit
import ResourceKit
import SimulatorKit
import SRMCore
import StorageKit

/// Everything the storage commands read from the host. Injected so tests use fixtures only.
public struct StorageEnvironment: Sendable {
    public var resolver: StorageRootResolver
    public var volume: @Sendable (MeasurementTimestamp) -> StorageVolume?
    /// `simctl runtime list -j`, parsed.
    public var runtimeImages: @Sendable () async -> Result<[RuntimeImage], DiagnosticError>
    /// Current memory pressure (read again during detailed scans).
    public var pressure: @Sendable () -> MemoryPressureState
    /// Process-name based activity (no arguments are read).
    public var activity: @Sendable (MeasurementTimestamp) -> ActivityObservation
    /// Progress/diagnostic lines for interactive use (stderr).
    public var progress: @Sendable (String) -> Void
    public var monotonicNanoseconds: @Sendable () -> UInt64
    /// M8-B: reads one named data-location variable of this process (never the whole environment).
    public var environmentVariable: @Sendable (String) -> String?
    /// M8-B: application folders searched for AI tool bundles (nil: `/Applications` and `~/Applications`).
    public var applicationDirectories: [String]?
    /// M8-B: fixed standalone Codex CLI locations (nil: defaults; existence only, never executed).
    public var standaloneCodexLocations: [String]?
    /// M21: `diskutil apfs list -plist`; nil when it is not available.
    public var apfsList: @Sendable () async -> Data? = { nil }
    /// Test seam: programs of package tools to use instead of the installed ones.
    var packageTools: [PackageTool: PackageToolProgram] = [:]
    /// Measure the cache of this tool only; nil: all.
    var onlyPackageTool: PackageTool?

    public init(resolver: StorageRootResolver,
                volume: @escaping @Sendable (MeasurementTimestamp) -> StorageVolume?,
                runtimeImages: @escaping @Sendable () async -> Result<[RuntimeImage], DiagnosticError>,
                pressure: @escaping @Sendable () -> MemoryPressureState,
                activity: @escaping @Sendable (MeasurementTimestamp) -> ActivityObservation,
                progress: @escaping @Sendable (String) -> Void = { _ in },
                monotonicNanoseconds: @escaping @Sendable () -> UInt64 = { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) },
                environmentVariable: @escaping @Sendable (String) -> String? = { _ in nil },
                applicationDirectories: [String]? = nil, standaloneCodexLocations: [String]? = nil) {
        self.environmentVariable = environmentVariable
        self.applicationDirectories = applicationDirectories
        self.standaloneCodexLocations = standaloneCodexLocations
        self.resolver = resolver
        self.volume = volume
        self.runtimeImages = runtimeImages
        self.pressure = pressure
        self.activity = activity
        self.progress = progress
        self.monotonicNanoseconds = monotonicNanoseconds
    }

    public static func live(runner: any CommandRunner) -> StorageEnvironment {
        let resolver = StorageRootResolver()
        let home = resolver.homeDirectory
        let hostProbe = DarwinHostProbe()
        let processProbe = DarwinProcessProbe()
        var env = StorageEnvironment(
            resolver: resolver,
            volume: { DarwinVolumeCapacityProbe().volume(path: home, label: "~", at: $0) },
            runtimeImages: {
                do {
                    let r = try await runner.run(KnownCommand.simctlRuntimeListJSON.spec)
                    guard r.succeeded else {
                        return .failure(DiagnosticError(code: .commandFailed, message: "simctl runtime list failed"))
                    }
                    if r.stdoutTruncated {
                        return .failure(DiagnosticError(code: .outputTruncated, message: "simctl runtime list output truncated"))
                    }
                    guard let parsed = RuntimeImageParser.parse(r.stdout) else {
                        return .failure(DiagnosticError(code: .invalidOutput, message: "simctl runtime list returned invalid JSON"))
                    }
                    return .success(parsed.images)
                } catch let e as CommandError {
                    return .failure(e.diagnostic())
                } catch {
                    return .failure(DiagnosticError(code: .commandFailed, message: "simctl runtime list could not run"))
                }
            },
            pressure: {
                switch hostProbe.sysctlInteger("kern.memorystatus_vm_pressure_level") {
                case .success(let v): MemoryPressureState(rawLevel: Int(v))
                case .failure: .unknown(rawLevel: nil)
                }
            },
            activity: { now in ActivitySampler.observe(probe: processProbe, at: now) },
            progress: { line in FileHandle.standardError.write(Data(line.utf8)) },
            environmentVariable: { name in
                // Only the AI data-location variables of this process are ever read.
                guard ["CLAUDE_CONFIG_DIR", "CODEX_HOME"].contains(name) else { return nil }
                return ProcessInfo.processInfo.environment[name]
            })
        env.apfsList = {
            guard let r = try? await runner.run(KnownCommand.diskutilAPFSList.spec), r.succeeded, !r.stdoutTruncated else { return nil }
            return r.stdout
        }
        return env
    }
}

/// Detects development activity from executable names/paths of the current user's processes only.
/// It reads no arguments, environment or memory of any process (Q-021 stays deferred).
public enum ActivitySampler {
    public static func observe(probe: any ProcessProbe, at now: MeasurementTimestamp) -> ActivityObservation {
        guard case .success(let pids) = probe.listPIDs() else {
            return ActivityObservation(observedAt: nil, xcodeRunning: nil, xcodebuildRunning: nil, xctestRunning: nil,
                                       simulatorAppRunning: nil, bootedDeviceCount: nil, source: "process list unavailable")
        }
        var xcode = false, xcodebuild = false, xctest = false, simulator = false
        var unreadable = 0
        for pid in pids {
            switch probe.read(pid: pid) {
            case .record(let r):
                guard r.uid == probe.currentUID else { continue }
                let path = r.executablePath ?? ""
                switch r.name {
                case "Xcode" where path.hasSuffix(".app/Contents/MacOS/Xcode") || path.isEmpty: xcode = true
                case "xcodebuild": xcodebuild = true
                case "xctest": xctest = true
                case "Simulator" where path.hasSuffix("Simulator.app/Contents/MacOS/Simulator") || path.isEmpty: simulator = true
                default: break
                }
            case .denied:
                // Another user's process (always `launchd`) says nothing about this user's builds; only a verified owner
                // counts (as in D-230).
                switch probe.owner(pid: pid) {
                case .gone: continue
                case .user(let uid) where uid != probe.currentUID: continue
                case .user, .unknown: unreadable += 1
                }
            case .exited: continue
            }
        }
        // Unreadable same-user processes could hide activity: report unknown instead of false.
        func flag(_ v: Bool) -> Bool? { v ? true : (unreadable > 0 ? nil : false) }
        return ActivityObservation(observedAt: now, xcodeRunning: flag(xcode), xcodebuildRunning: flag(xcodebuild),
                                   xctestRunning: flag(xctest), simulatorAppRunning: flag(simulator),
                                   bootedDeviceCount: nil,
                                   source: "process names (libproc), current user only; \(unreadable) unreadable")
    }
}
