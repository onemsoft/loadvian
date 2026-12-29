import Darwin
import Foundation
import IPCKit
import LeaseKit
import PolicyKit
import ResourceKit
import SimulatorKit
import SRMCore
import SRMDaemon
import StateStore
import StorageKit

// loadviand: foreground per-user coordination daemon (Phase 04 leases, Phase 05 admission, M4-B production
// activation). Never installs itself, never runs as root, never listens on TCP, never restarts itself,
// never runs simctl or a workload and never signals a process (execution stays with the client, D-081).

/// Admission signals from two consecutive host samples (swap-out and CPU rates need an interval).
/// Read-only: sysctl/Mach/IOKit and the home volume's capacity; no subprocess, no traversal.
final class HostSignalSampler: @unchecked Sendable {
    private let lock = NSLock()
    private var previous: HostSample?
    private var sequence: UInt64 = 0
    private let collector = HostCollector()
    private let rates = RateCalculator()
    private var space = FreeSpaceReader(path: NSHomeDirectory())

    func next() -> HostSignals {
        let (prev, seq) = lock.withLock { () -> (HostSample?, UInt64) in
            sequence += 1
            return (previous, sequence)
        }
        let sample = collector.sample(sequence: seq)
        let r = rates.rates(previous: prev, current: sample)
        lock.withLock { previous = sample }
        let pressure: PressureLevel = switch sample.pressure.state {
        case .normal: .normal
        case .warning: .warning
        case .critical: .critical
        case .unknown: .unknown
        }
        let disk = lock.withLock { space.available(at: clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) }
        return HostSignals(pressure: pressure,
                           swapOutBytesPerSecond: r.swapOutBytesPerSecond.isValid ? r.swapOutBytesPerSecond.value : nil,
                           cpuBusyPercent: r.cpuIdlePercent.isValid ? r.cpuIdlePercent.value.map { max(0, 100 - $0) } : nil,
                           diskAvailableBytes: disk,
                           swapUsedBytes: sample.swap.isValid ? sample.swap.value?.usedBytes : nil,
                           memoryAvailableBytes: sample.vmCounters.isValid ? sample.vmCounters.value.map { v in
                               Int64(clamping: ProcessInfo.processInfo.physicalMemory) - Int64(clamping: (v.activePages + v.wiredPages + v.compressorPages) * v.pageSizeBytes)
                           } : nil)
    }
}

/// Test namespace only: admission signals read from a small JSON file at every refresh, so tests and
/// demos can drive pressure deterministically. Malformed or oversized files yield no signals (WAIT).
func fixtureSignals(path: String) -> HostSignals? {
    guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
    defer { try? handle.close() }
    guard let data = try? handle.read(upToCount: 4_097), data.count <= 4_096 else { return nil }
    return try? JSONDecoder().decode(HostSignals.self, from: data)
}

let usage = """
loadviand \(SRMIdentity.version) — \(SRMIdentity.productName) background coordination service (runs in the foreground as your user)

USAGE:
  loadviand run [--state-dir <dir>] [--runtime-dir <dir>] [--test-namespace [--fixture <file>]]
  loadviand recover --state-dir <dir> [--test-namespace] [--acknowledge]
  loadviand version

RUN OPTIONS:
  --state-dir <dir>       Authority store directory (0700; created if missing)
  --runtime-dir <dir>     Socket directory (0700; created if missing; socket path < 104 bytes)
  --test-namespace        Isolated test namespace: synthetic fixture devices, lease mutations enabled.
                          Requires explicit --state-dir and --runtime-dir outside production locations.
  --fixture <file>        Synthetic pool fixture (test namespace only; ids must start with 'synthetic-')
  --policy-fixture <file> Test namespace only: admission signals (PolicyKit HostSignals JSON, re-read at
                          every refresh) instead of the real host's signals
  --no-observation        Disable read-only resource/volume/simulator snapshots
  --tick-ms <n>           Housekeeping interval (10-5000, default 250)
  --session-idle-ms <n>   Test namespace only: session idle timeout (1000-3600000)
  --grace-ms <n>          Test namespace only: lease expiry grace (0-600000)
  --reconcile-interval-ms <n>  Test namespace only (0-600000)
  --min-ttl-ms <n>        Test namespace only: minimum lease TTL (100-60000)

RECOVER:
  Without --acknowledge prints the recovery state only. With --acknowledge (daemon must be stopped):
  ends active leases as revoked_recovery, quarantines every managed device, raises the epoch.
  Never deletes or rewrites the database file; an unreadable or corrupt file is left untouched.

The daemon stops on SIGINT or SIGTERM. Default directories: state in Application Support,
socket in the per-user temporary directory.

"""

func fail(_ message: String, _ code: Int32) -> Never {
    FileHandle.standardError.write(Data("loadviand: \(message)\n".utf8))
    exit(code)
}

func logLine(_ message: String) {
    let stamp = ISO8601DateFormatter().string(from: Date())
    FileHandle.standardError.write(Data("\(stamp) \(message)\n".utf8))
}

/// Signal sources run on their own queue. This function is nonisolated on purpose: a handler closure
/// written in top-level code would be main-actor isolated, and the runtime isolation check traps
/// (`dispatch_assert_queue`) when the handler runs on the signal queue while the main thread is
/// blocked in `server.run()`.
nonisolated func installShutdownSignals(_ server: DaemonServer) -> [DispatchSourceSignal] {
    let signalQueue = DispatchQueue(label: "loadviand.signals")
    return [SIGINT, SIGTERM].map { sig -> DispatchSourceSignal in
        let s = DispatchSource.makeSignalSource(signal: sig, queue: signalQueue)
        s.setEventHandler { server.requestShutdown() }
        s.resume()
        return s
    }
}

var args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else {
    FileHandle.standardOutput.write(Data(usage.utf8))
    exit(0)
}
args.removeFirst()

var stateDir = SRMPaths.defaultStateDirectory()
var runtimeDir = SRMPaths.defaultRuntimeDirectory()
var testNamespace = false
var observeSimulators = false
var stateDirGiven = false
var runtimeDirGiven = false
var fixturePath: String?
var policyFixturePath: String?
var acknowledge = false
var observation = true
var tickMs = 250
var timing = LeaseTiming.standard
var timingOverridden = false

var i = 0
@MainActor func value(_ name: String) -> String {
    guard i + 1 < args.count else { fail("\(name) needs a value", 64) }
    i += 1
    return args[i]
}
@MainActor func number(_ name: String, _ range: ClosedRange<Int>) -> Int {
    guard let v = Int(value(name)), range.contains(v) else { fail("\(name) must be in \(range)", 64) }
    return v
}
while i < args.count {
    switch args[i] {
    case "--state-dir": stateDir = value("--state-dir"); stateDirGiven = true
    case "--runtime-dir": runtimeDir = value("--runtime-dir"); runtimeDirGiven = true
    case "--test-namespace": testNamespace = true
    case "--fixture": fixturePath = value("--fixture")
    case "--policy-fixture": policyFixturePath = value("--policy-fixture")
    case "--acknowledge": acknowledge = true
    case "--no-observation": observation = false
    case "--observe-simulators":
        // Development builds only (D-282): the isolated service reads the real simulator list, so that the app's
        // optimization screens can be checked on an approved disposable simulator without the user's own store.
        #if DEBUG
        observeSimulators = true
        #else
        fail("--observe-simulators exists in development builds only", 64)
        #endif
    case "--tick-ms": tickMs = number("--tick-ms", 10...5_000)
    case "--session-idle-ms":
        timing.sessionIdleTimeoutMilliseconds = Int64(number("--session-idle-ms", 1_000...3_600_000)); timingOverridden = true
    case "--grace-ms":
        timing.graceMilliseconds = Int64(number("--grace-ms", 0...600_000)); timingOverridden = true
    case "--reconcile-interval-ms":
        timing.reconcileIntervalMilliseconds = Int64(number("--reconcile-interval-ms", 0...600_000)); timingOverridden = true
    case "--min-ttl-ms":
        timing.minimumTTLMilliseconds = Int64(number("--min-ttl-ms", 100...60_000)); timingOverridden = true
    case "-h", "--help":
        FileHandle.standardOutput.write(Data(usage.utf8))
        exit(0)
    default:
        fail("unknown option '\(DiagnosticSanitizer(maxCharacters: 40).sanitize(args[i]))'", 64)
    }
    i += 1
}
for p in [stateDir, runtimeDir] where !p.hasPrefix("/") { fail("directories must be absolute paths", 64) }
if timingOverridden && !testNamespace { fail("timing overrides require --test-namespace", 64) }
if fixturePath != nil && !testNamespace { fail("--fixture requires --test-namespace", 64) }
if observeSimulators && !testNamespace { fail("--observe-simulators requires --test-namespace", 64) }
if policyFixturePath != nil && !testNamespace { fail("--policy-fixture requires --test-namespace", 64) }
if let p = policyFixturePath, !p.hasPrefix("/") { fail("--policy-fixture must be an absolute path", 64) }
let namespace: AuthorityNamespaceKind = testNamespace ? .test : .default
if testNamespace {
    // F-05: a test namespace never defaults to production locations.
    guard stateDirGiven, command == "recover" || runtimeDirGiven else {
        fail("--test-namespace requires explicit --state-dir and --runtime-dir outside the production locations", 64)
    }
    do throws(NamespaceIsolation.Rejection) {
        try NamespaceIsolation.validateTest(stateDirectory: stateDir, runtimeDirectory: runtimeDirGiven ? runtimeDir : nil,
                                            production: .system)
    } catch {
        fail("\(error.description)", 64)
    }
}

switch command {
case "version", "--version":
    print("loadviand \(SRMIdentity.version) protocol \(IPCProtocol.version)")
    exit(0)
case "recover":
    do { try SecureDirectory.ensure(stateDir, create: false) } catch { fail("state directory rejected: \(error)", 69) }
    let lock: InstanceLock
    do { lock = try InstanceLock.acquire(path: stateDir + "/" + SRMPaths.lockFileName) } catch {
        fail("the daemon appears to be running (instance lock held); stop it first. Nothing was changed.", 75)
    }
    defer { lock.release() }
    let dbPath = stateDir + "/" + SRMPaths.databaseFileName
    guard FileManager.default.fileExists(atPath: dbPath) else { fail("no authority store in the state directory", 69) }
    switch StateStore.open(path: dbPath, namespaceKind: namespace, now: Date(),
                           options: .init(permitsDefaultNamespaceUpgrade: StateStore.defaultNamespaceUpgradeAuthorized)) {
    case .ready(let store):
        store.close()
        print("{\"mode\":\"normal\",\"action\":\"none\"}")
        exit(0)
    case .unavailable(let reason, let detail):
        fail("store unavailable (\(reason.rawValue)): \(DiagnosticSanitizer(maxCharacters: 200).sanitize(detail)). "
             + "The file was not modified. Preserve it for diagnosis; recovery from an unreadable store is manual.", 69)
    case .refused(let f):
        fail("store refused: \(f.code.rawValue) \(f.args)", 64)
    case .recovery(let store, let reason, _):
        guard acknowledge else {
            store.close()
            print("{\"mode\":\"recovery\",\"reason\":\"\(reason.rawValue)\",\"action\":\"none\",\"hint\":\"rerun with --acknowledge\"}")
            exit(1)
        }
        do {
            let ack = try store.acknowledgeRecovery(now: Date())
            store.close()
            let data = try SRMJSON.encoder(pretty: true).encode(ack)
            FileHandle.standardOutput.write(data + Data("\n".utf8))
            exit(ack.remainingViolations.isEmpty ? 0 : 1)
        } catch {
            store.close()
            fail("recovery acknowledgement failed; nothing was committed", 70)
        }
    }
case "run":
    if !testNamespace {
        // D-115: the renamed authority never coordinates this host while a pre-rename `srmd` is running.
        // Read-only probe; the legacy daemon and its state are never touched.
        if let evidence = LegacyAuthorityProbe.runningLegacyDaemon() {
            fail("a legacy srmd daemon (Simulator Resource Manager) appears to be running (\(evidence.rawValue)). "
                 + "Stop it first; two authorities must not coordinate the same host. Nothing was changed.", 75)
        }
        // M5-C (C-1): on a fresh installation the private product folder above the default state
        // directory does not exist yet. Create exactly that folder (0700, validated); an existing one
        // is validated, never re-permissioned. Custom --state-dir parents are never created.
        if stateDir == SRMPaths.defaultStateDirectory() {
            let parent = (stateDir as NSString).deletingLastPathComponent
            do { try SecureDirectory.ensure(parent, create: true) } catch {
                fail("product directory rejected (\(error)): \(parent). Nothing was changed.", 69)
            }
        }
        if LegacyAuthorityProbe.legacyStatePresent() {
            logLine("legacy state directory present, not used and not modified: \(LegacyPaths.stateDirectory())")
        }
    }
    var fixture: PoolFixture?
    if let fixturePath {
        do { fixture = try PoolFixture.load(path: fixturePath) } catch { fail("fixture rejected", 65) }
    }
    var sources = SnapshotSources.none
    if observation {
        let collector = HostCollector()
        sources.resources = { JSONValue.from(collector.resourceSnapshot()) }
        let home = NSHomeDirectory()
        sources.storageVolume = {
            JSONValue.from(DarwinVolumeCapacityProbe().volume(path: home, label: "~", at: SystemClock().now()))
        }
        if let fixtureFile = policyFixturePath {
            sources.hostSignals = { fixtureSignals(path: fixtureFile) }
        } else {
            let sampler = HostSignalSampler()
            sources.hostSignals = { sampler.next() }
        }
        if !testNamespace || observeSimulators {
            // Observation only: `simctl list -j` never boots, creates or changes a device.
            let discovery = SimulatorDiscovery(runner: ProcessCommandRunner(), clock: SystemClock())
            sources.observedDevices = {
                do {
                    let inventory = try await discovery.inventory()
                    return .success(inventory.devices.map {
                        ObservedDevice(udid: $0.udid, name: $0.name, bootState: $0.state.rawValue,
                                       runtime: $0.runtimeIdentifier)
                    })
                } catch {
                    return .failure(LeaseFailure(.snapshotUnavailable))
                }
            }
        }
    }
    var config = DaemonConfiguration(stateDirectory: stateDir, runtimeDirectory: runtimeDir, namespaceKind: namespace,
                                     fixture: fixture, timing: timing, tickIntervalMilliseconds: tickMs)
    if !testNamespace {
        // M5-C (C-2): an `srmd` started after this daemon is detected at every activation and
        // activated-scope mutation (read-only probe) and makes them fail closed.
        config.legacyAuthorityCheck = { LegacyAuthorityProbe.runningLegacyDaemon()?.rawValue }
    }
    // M4-B: approval decisions only from Loadvian's own surfaces installed next to this executable.
    let trusted = Bundle.main.executablePath.map { TrustedSurfacePolicy.installed(daemonExecutable: $0) } ?? .refuseAll
    let server = DaemonServer(configuration: config, snapshots: sources, log: { logLine($0) },
                              processes: DarwinProcessObserver(), trustedSurface: trusted)
    signal(SIGPIPE, SIG_IGN)
    signal(SIGINT, SIG_IGN)
    signal(SIGTERM, SIG_IGN)
    let sources2 = installShutdownSignals(server)
    do {
        try server.run()
    } catch {
        let e = error
        switch e {
        case .alreadyRunning: fail("\(e.description). The running daemon was not touched.", 75)
        default: fail(e.description, 69)
        }
    }
    _ = sources2
    exit(0)
default:
    fail("unknown command '\(DiagnosticSanitizer(maxCharacters: 40).sanitize(command))'", 64)
}
