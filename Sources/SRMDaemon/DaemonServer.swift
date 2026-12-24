import Darwin
import Foundation
import IPCKit
import LeaseKit
import SRMCore
import StateStore

public enum DaemonStartError: Error, Sendable, CustomStringConvertible {
    case stateDirectory(DirectoryCheckError)
    case runtimeDirectory(DirectoryCheckError)
    case socketPathTooLong(bytes: Int, limit: Int)
    /// Another daemon holds the instance lock. It is never signalled or terminated.
    case alreadyRunning(holderPID: Int32?)
    case lock(InstanceLockError)
    case staleSocket(StaleSocketError)
    case listen(SocketError)
    case storeRefused(LeaseFailure)
    case fixtureNotAllowed
    case fixture(LeaseFailure)
    /// Test namespace paths overlap production locations (F-05).
    case namespacePaths(NamespaceIsolation.Rejection)

    public var code: String {
        switch self {
        case .stateDirectory: "state_directory_rejected"
        case .runtimeDirectory: "runtime_directory_rejected"
        case .socketPathTooLong: "socket_path_too_long"
        case .alreadyRunning: "already_running"
        case .lock: "lock_failed"
        case .staleSocket: "socket_path_in_use"
        case .listen: "listen_failed"
        case .storeRefused: "store_refused"
        case .fixtureNotAllowed: "fixture_requires_test_namespace"
        case .fixture: "fixture_rejected"
        case .namespacePaths: "test_namespace_paths_rejected"
        }
    }

    public var description: String {
        switch self {
        case .stateDirectory(let e), .runtimeDirectory(let e): "\(code): \(e.kind.rawValue)"
        case .socketPathTooLong(let b, let l): "\(code): \(b) bytes, limit \(l - 1)"
        case .alreadyRunning(let pid): "\(code): pid \(pid.map { String($0) } ?? "unknown")"
        case .lock(let e): "\(code): \(e)"
        case .staleSocket(let e): "\(code): \(e)"
        case .listen(let e): "\(code): \(e)"
        case .storeRefused(let f), .fixture(let f): "\(code): \(f.code.rawValue)"
        case .fixtureNotAllowed: code
        case .namespacePaths(let r): "\(code): \(r.description)"
        }
    }
}

/// The foreground per-user daemon (`loadviand run`). No LaunchAgent, no root, no TCP, no restart loop:
/// it runs until SIGINT/SIGTERM or `stop()`, then shuts down gracefully.
public final class DaemonServer: @unchecked Sendable {
    public let configuration: DaemonConfiguration
    private let clock: any SRMClock
    private let probeOverride: (any WorkloadProbe)?
    private let snapshotSources: SnapshotSources
    private let log: @Sendable (String) -> Void
    /// Peer admission rule; the default accepts only the daemon's own effective UID.
    private let peerAllowed: @Sendable (PeerCredentials) -> Bool
    /// M4-B: process observation (execution markers, device references) and the trusted approval surface.
    private let processes: (any ProcessObserving)?
    private let trustedSurface: TrustedSurfacePolicy
    private var approvalsRef: ApprovalBook?

    /// Lifecycle (F-08): created → running → draining → stopped. Guarded by `stateLock`.
    public enum Lifecycle: String, Sendable { case created, running, draining, stopped }

    private let stateLock = NSLock()
    private var lifecycle = Lifecycle.created
    private var listener: Int32 = -1
    private var socketIdentity: NodeIdentity?
    private var instanceLock: InstanceLock?
    private var authorityRef: LeaseAuthority?
    private var routerRef: RequestRouter?
    private var cache: SnapshotCache?
    private var stopping = false
    private var activeConnections = 0
    /// Open client sockets, so shutdown can interrupt blocked reads and writes (F-08).
    private var connectionFDs: [Int: Int32] = [:]
    private var peerConnections: [String: Int] = [:]
    /// Reconnect-loop protection per client process (F-09); bounded, idle entries pruned.
    private var peerConnectBuckets: [String: RateLimiter] = [:]
    private var globalLimiter: RateLimiter
    private var stats = ConnectionStatistics()
    private var nextConnectionId = 0
    private let workers = DispatchGroup()
    private let probeQueue = DispatchQueue(label: "loadviand.reconcile-probes")
    static let maxTrackedPeers = 1_024
    private let shutdownRequested = DispatchSemaphore(value: 0)
    public private(set) var startup: (mode: AuthorityMode, reason: LeaseReasonCode?, detail: String?) = (.normal, nil, nil)

    public init(configuration: DaemonConfiguration, clock: any SRMClock = SystemClock(), probe: (any WorkloadProbe)? = nil,
                snapshots: SnapshotSources = .none, log: @escaping @Sendable (String) -> Void = { _ in },
                peerAllowed: (@Sendable (PeerCredentials) -> Bool)? = nil,
                processes: (any ProcessObserving)? = DarwinProcessObserver(),
                trustedSurface: TrustedSurfacePolicy = .refuseAll) {
        self.configuration = configuration
        self.processes = processes
        self.trustedSurface = trustedSurface
        self.clock = clock
        probeOverride = probe
        snapshotSources = snapshots
        self.log = log
        self.peerAllowed = peerAllowed ?? { $0.uid == geteuid() }
        globalLimiter = RateLimiter(ratePerSecond: configuration.ipcLimits.globalRateLimitPerSecond,
                                    burst: configuration.ipcLimits.globalRateLimitBurst,
                                    nowNanoseconds: clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
    }

    private var isStopping: Bool { stateLock.withLock { stopping } }

    public var authority: LeaseAuthority? { stateLock.withLock { authorityRef } }
    public var state: Lifecycle { stateLock.withLock { lifecycle } }

    public var connectionStatistics: ConnectionStatistics {
        stateLock.withLock {
            var s = stats
            s.active = activeConnections
            s.maximum = configuration.ipcLimits.maxConnections
            s.serverBusy = routerRef?.serverBusyCount ?? 0
            return s
        }
    }

    // MARK: - Lifecycle

    public func start() throws(DaemonStartError) {
        let cfg = configuration
        // F-05: validated before anything is created, so a rejected test daemon touches no directory.
        if cfg.namespaceKind == .test {
            do throws(NamespaceIsolation.Rejection) {
                try NamespaceIsolation.validateTest(stateDirectory: cfg.stateDirectory, runtimeDirectory: cfg.runtimeDirectory,
                                                    production: cfg.productionPaths)
            } catch { throw .namespacePaths(error) }
        }
        do { try SecureDirectory.ensure(cfg.stateDirectory, create: true) } catch let e as DirectoryCheckError {
            throw .stateDirectory(e)
        } catch { throw .stateDirectory(DirectoryCheckError(.statFailed)) }
        do { try SecureDirectory.ensure(cfg.runtimeDirectory, create: true) } catch let e as DirectoryCheckError {
            throw .runtimeDirectory(e)
        } catch { throw .runtimeDirectory(DirectoryCheckError(.statFailed)) }
        let pathBytes = cfg.socketPath.utf8.count
        guard pathBytes < UnixSocket.maxPathBytes else {
            throw .socketPathTooLong(bytes: pathBytes, limit: UnixSocket.maxPathBytes)
        }
        if cfg.fixture != nil, cfg.namespaceKind != .test { throw .fixtureNotAllowed }
        guard stateLock.withLock({ lifecycle == .created }) else { throw .lock(.lockFailed(errno: EALREADY)) }

        let lock: InstanceLock
        do { lock = try InstanceLock.acquire(path: cfg.lockPath) } catch let e as InstanceLockError {
            if case .alreadyRunning(let pid) = e { throw .alreadyRunning(holderPID: pid) }
            throw .lock(e)
        } catch { throw .lock(.openFailed(errno: 0)) }

        let now = clock.now()
        let instanceId = LeaseIdentifiers.generate(prefix: LeaseIdentifiers.instancePrefix)
        var store: StateStore?
        var recovery: LeaseAuthority.Recovery?
        switch StateStore.open(path: cfg.databasePath, namespaceKind: cfg.namespaceKind, now: now.wallClock,
                               options: .init(limits: cfg.leaseLimits, faults: cfg.storeFaults,
                                              permitsDefaultNamespaceUpgrade: StateStore.defaultNamespaceUpgradeAuthorized)) {
        case .ready(let s):
            store = s
        case .recovery(let s, let reason, let detail):
            store = s
            recovery = .init(reason: reason, detail: detail)
        case .unavailable(let reason, let detail):
            recovery = .init(reason: reason, detail: detail)
        case .refused(let failure):
            lock.release()
            throw .storeRefused(failure)
        }
        if let backup = store?.preMigrationBackupPath {
            // M7-D (D-161): the schema was upgraded; the verified pre-upgrade copy is kept for rollback.
            log("authority store schema upgraded; pre-migration backup kept at \(backup)")
        }
        var restart: RestartSummary?
        if let store, recovery == nil {
            do {
                restart = try store.registerInstance(id: instanceId, pid: getpid(), bootSession: Self.bootSessionUUID(),
                                                     now: now.wallClock)
            } catch {
                recovery = .init(reason: .persistenceFailure, detail: "register_instance")
                store.enterRecovery(.persistenceFailure, detail: "register_instance", now: now.wallClock)
            }
            if let fixture = cfg.fixture, recovery == nil {
                do { _ = try store.enrollFixture(fixture.specs, now: now.wallClock) } catch let f as LeaseFailure {
                    store.close()
                    lock.release()
                    throw .fixture(f)
                } catch {
                    store.close()
                    lock.release()
                    throw .fixture(LeaseFailure(.persistenceFailure))
                }
            }
        }
        let cache = SnapshotCache(sources: snapshotSources, clock: clock)
        let activity = ActivityRegistry()
        let inventory: @Sendable () -> DeviceInventoryView? = { cache.deviceInventory() }
        // Default namespace: minimum S-01 evidence for enrolled real devices. Test namespaces keep
        // their synthetic fixture probe.
        var realProbe: (any WorkloadProbe)?
        if cfg.namespaceKind == .default, let processes {
            realProbe = SimulatorWorkloadProbe(inventory: inventory, processes: processes, activity: { activity.isActive($0) })
        }
        let probe: any WorkloadProbe = probeOverride ?? realProbe
            ?? (cfg.fixture.map { FixtureWorkloadProbe(fixture: $0) } ?? UnverifiedWorkloadProbe())
        // M7-B.1 (D-150): cleanup operations persist in the authority store; the daemon generation is this
        // instance. Shared by the coordinator (DerivedData) and the authority (simulators).
        let cleanup = CleanupReservationBook(clock: clock, generation: instanceId, persistence: store)
        let authority = LeaseAuthority(store: store, recovery: recovery, clock: clock, timing: cfg.timing,
                                       namespaceKind: cfg.namespaceKind, probe: probe, instanceId: instanceId,
                                       restart: restart, probeExecution: .queue(probeQueue),
                                       maxSessionsPerPeer: cfg.maxSessionsPerPeer,
                                       legacyAuthorityCheck: cfg.namespaceKind == .default ? cfg.legacyAuthorityCheck : nil,
                                       cleanup: cleanup, optimizeInDefaultNamespace: cfg.optimizeInDefaultNamespace,
                                       cleanupInDefaultNamespace: cfg.cleanupInDefaultNamespace,
                                       packageCachesInDefaultNamespace: cfg.packageCachesInDefaultNamespace, log: log)
        let approvals = ApprovalBook(clock: clock)
        let coordinator = WorkloadCoordinator(authority: authority, clock: clock, configuration: cfg.policy,
                                              limits: cfg.coordinatorLimits, observe: { cache.policyObservation() },
                                              approvals: approvals, processes: processes, inventory: inventory,
                                              derivedDataRoot: cfg.stateDirectory + "/" + Self.derivedDataDirectory,
                                              cleanup: cleanup)
        activity.add { [weak coordinator] in coordinator?.isDeviceBusy($0) ?? false }
        activity.add { [weak authority] in authority?.isPowerInFlight($0) ?? false }
        activity.add { [weak cleanup] in cleanup?.blocksDevice($0) ?? false }
        let router = RequestRouter(authority: authority, snapshots: cache, limits: cfg.ipcLimits, coordinator: coordinator,
                                   approvals: approvals, trustedSurface: trustedSurface, processes: processes,
                                   cleanup: cleanup,
                                   status: { [weak self] in self?.statusResult() ?? Self.placeholderStatus() })
        do { try StaleSocket.clear(path: cfg.socketPath) } catch let e as StaleSocketError {
            store?.close()
            lock.release()
            throw .staleSocket(e)
        } catch {
            store?.close()
            lock.release()
            throw .staleSocket(.unexpectedNode)
        }
        let fd: Int32
        do { fd = try UnixSocket.listen(path: cfg.socketPath) } catch let e as SocketError {
            store?.close()
            lock.release()
            throw .listen(e)
        } catch {
            store?.close()
            lock.release()
            throw .listen(SocketError(.system, "listen"))
        }
        let identity = StaleSocket.identity(path: cfg.socketPath)
        stateLock.withLock {
            listener = fd
            socketIdentity = identity
            instanceLock = lock
            authorityRef = authority
            approvalsRef = approvals
            routerRef = router
            self.cache = cache
            lifecycle = .running
            startup = (authority.recovery == nil ? .normal : .recovery, authority.recovery?.reason,
                       authority.recovery?.detail)
        }
        log("loadviand started instance=\(instanceId) namespace=\(cfg.namespaceKind.rawValue) "
            + "mode=\(authority.recovery == nil ? "normal" : "recovery")"
            + (authority.recovery.map { " reason=\($0.reason.rawValue)" } ?? ""))
        // The router is handed to the accept loop directly (safe publication, no unlocked field read).
        spawn { [self] in acceptLoop(fd, router: router) }
        spawn { [self] in tickLoop(authority, coordinator) }
    }

    /// Managed DerivedData lives under the namespace state directory, one directory per build identity.
    public static let derivedDataDirectory = "derived-data"

    private func spawn(_ body: @escaping @Sendable () -> Void) {
        workers.enter()
        let group = workers
        let thread = Thread {
            body()
            group.leave()
        }
        thread.start()
    }

    /// Foreground mode: start, block until `requestShutdown()` (signal handler), then stop.
    public func run() throws(DaemonStartError) {
        try start()
        shutdownRequested.wait()
        stop()
    }

    public func requestShutdown() {
        let first = stateLock.withLock { () -> Bool in
            if stopping { return false }
            stopping = true
            return true
        }
        if first { shutdownRequested.signal() }
    }

    /// Graceful, bounded stop (F-08):
    /// 1. draining: no new connections, new mutations and sessions refused (`shutting_down`);
    /// 2. in-flight requests get half the grace period to finish;
    /// 3. tracked client sockets are shut down (blocked reads/writes return), workers get the rest;
    /// 4. the authority closes the store (later callbacks get `store_unavailable`, never a closed
    ///    handle); an undrained stop is recorded as unclean;
    /// 5. only our own socket node (same device/inode) is removed; the instance lock is released.
    public func stop() {
        let proceed = stateLock.withLock { () -> Bool in
            stopping = true
            guard lifecycle == .running else { return false }
            lifecycle = .draining
            return true
        }
        guard proceed else { return }
        let (authority, cache, approvals) = stateLock.withLock { (authorityRef, self.cache, approvalsRef) }
        // Approvals are in memory and never survive the daemon (nothing granted outlives a restart).
        approvals?.revokeAll(reason: .shuttingDown)
        authority?.beginShutdown()
        cache?.shutdown()
        let grace = max(configuration.shutdownGraceMilliseconds, 2)
        var drained = workers.wait(timeout: .now() + .milliseconds(grace / 2)) == .success
        if !drained {
            let fds = stateLock.withLock { Array(connectionFDs.values) }
            for fd in fds { _ = Darwin.shutdown(fd, SHUT_RDWR) }
            drained = workers.wait(timeout: .now() + .milliseconds(grace - grace / 2)) == .success
        }
        let (fd, lock, identity) = stateLock.withLock { (listener, instanceLock, socketIdentity) }
        if fd >= 0 { close(fd) }
        authority?.close(recordStop: drained)
        if let identity { try? StaleSocket.clear(path: configuration.socketPath, expected: identity) }
        lock?.release()
        stateLock.withLock {
            listener = -1
            instanceLock = nil
            lifecycle = .stopped
        }
        log("loadviand stopped drained=\(drained)")
    }

    // MARK: - Accept and serve

    private func acceptLoop(_ listenerFD: Int32, router: RequestRouter) {
        while !isStopping {
            let fd: Int32?
            do {
                fd = try UnixSocket.accept(listenerFD, timeoutMilliseconds: 250)
            } catch {
                usleep(50_000)
                continue
            }
            guard let fd else { continue }
            admit(fd, router: router)
        }
    }

    private enum Admission {
        case accepted(Int)
        case rejected(LeaseReasonCode)
    }

    private func admit(_ fd: Int32, router: RequestRouter) {
        guard let peer = UnixSocket.peerCredentials(fd), peerAllowed(peer) else {
            stateLock.withLock { stats.rejectedPeer += 1 }
            reject(fd, router.errorPayload(nil, IPCErrorBody(code: .peerRejected)))
            return
        }
        let key = peer.processKey
        let limits = configuration.ipcLimits
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let admitted = stateLock.withLock { () -> Admission in
            guard !stopping else { return .rejected(.shuttingDown) }
            if peerConnectBuckets.count >= Self.maxTrackedPeers {
                // Bounded map: forget idle peers (no open connection) first.
                peerConnectBuckets = peerConnectBuckets.filter { peerConnections[$0.key, default: 0] > 0 }
            }
            var bucket = peerConnectBuckets[key]
                ?? RateLimiter(ratePerSecond: limits.peerConnectRatePerSecond, burst: limits.peerConnectBurst,
                               nowNanoseconds: now)
            let allowed = bucket.allow(nowNanoseconds: now)
            if peerConnectBuckets.count < Self.maxTrackedPeers || peerConnectBuckets[key] != nil {
                peerConnectBuckets[key] = bucket
            }
            guard allowed else {
                stats.rejectedReconnectRate += 1
                return .rejected(.rateLimited)
            }
            guard activeConnections < limits.maxConnections else {
                stats.rejectedLimit += 1
                return .rejected(.connectionLimit)
            }
            guard peerConnections[key, default: 0] < max(limits.maxConnectionsPerPeer, 1) else {
                stats.rejectedPeerConnections += 1
                return .rejected(.peerConnectionLimit)
            }
            activeConnections += 1
            peerConnections[key, default: 0] += 1
            stats.accepted += 1
            nextConnectionId += 1
            connectionFDs[nextConnectionId] = fd
            return .accepted(nextConnectionId)
        }
        switch admitted {
        case .accepted(let connectionId):
            spawn { [self] in serve(fd, connectionId: connectionId, peer: peer, peerKey: key, router: router) }
        case .rejected(let code):
            reject(fd, router.errorPayload(nil, IPCErrorBody(code: code, retryable: true)))
        }
    }

    /// Rejection never blocks the accept loop (F-09): one non-blocking write attempt, then close.
    private func reject(_ fd: Int32, _ payload: Data) {
        if let frame = try? FrameCodec.encode(payload, limit: configuration.ipcLimits.maxResponseFrameBytes) {
            _ = FrameIO.writeOnce(fd, frame)
        }
        close(fd)
    }

    private func send(_ fd: Int32, _ payload: Data, router: RequestRouter) -> Bool {
        let limit = configuration.ipcLimits.maxResponseFrameBytes
        let frame = (try? FrameCodec.encode(payload, limit: limit))
            ?? (try? FrameCodec.encode(router.errorPayload(nil, IPCErrorBody(code: .responseTooLarge)), limit: limit))
        guard let frame else { return false }
        if case .success = FrameIO.writeAll(fd, frame, timeoutMilliseconds: configuration.ipcLimits.writeTimeoutMilliseconds) {
            return true
        }
        return false
    }

    private func serve(_ fd: Int32, connectionId: Int, peer: PeerCredentials, peerKey: String, router: RequestRouter) {
        let limits = configuration.ipcLimits
        var context = ConnectionContext(id: connectionId, peer: peer)
        var limiter = RateLimiter(ratePerSecond: limits.rateLimitPerSecond, burst: limits.rateLimitBurst,
                                  nowNanoseconds: clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
        let authority = self.authority
        defer {
            if let sid = context.sessionId { authority?.connectionClosed(sessionId: sid) }
            stateLock.withLock {
                activeConnections -= 1
                connectionFDs[connectionId] = nil
                let n = peerConnections[peerKey, default: 1] - 1
                peerConnections[peerKey] = n > 0 ? n : nil
            }
            close(fd)
        }
        while !isStopping {
            let result = FrameIO.readFrame(fd, limit: limits.maxRequestFrameBytes,
                                           idleTimeoutMilliseconds: limits.idleTimeoutMilliseconds,
                                           frameTimeoutMilliseconds: limits.frameTimeoutMilliseconds,
                                           shouldStop: { [self] in isStopping })
            switch result {
            case .success(let data):
                let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                let globalOK = stateLock.withLock { () -> Bool in
                    let ok = globalLimiter.allow(nowNanoseconds: now)
                    if !ok { stats.globalRateLimited += 1 }
                    return ok
                }
                guard globalOK, limiter.allow(nowNanoseconds: now) else {
                    stateLock.withLock { if globalOK { stats.rateLimited += 1 } }
                    guard send(fd, router.errorPayload(nil, IPCErrorBody(code: .rateLimited, retryable: true)),
                               router: router) else { return }
                    continue
                }
                let outcome = router.handle(data, context: &context)
                if outcome.malformed { stateLock.withLock { stats.malformedRequests += 1 } }
                guard send(fd, outcome.payload, router: router) else { return }
            case .failure(.tooLarge(_, let limit)):
                stateLock.withLock { stats.oversizedFrames += 1 }
                // The payload is never read; the stream cannot be resynchronised, so the connection closes.
                _ = send(fd, router.errorPayload(nil, IPCErrorBody(code: .frameTooLarge, args: ["limit": String(limit)])),
                         router: router)
                return
            case .failure(.frameTimeout):
                stateLock.withLock { stats.timeouts += 1 }
                _ = send(fd, router.errorPayload(nil, IPCErrorBody(code: .requestTimeout)), router: router)
                return
            case .failure(.idleTimeout):
                stateLock.withLock { stats.timeouts += 1 }
                return
            case .failure(.empty):
                stateLock.withLock { stats.malformedRequests += 1 }
                _ = send(fd, router.errorPayload(nil, IPCErrorBody(code: .malformedRequest)), router: router)
                return
            case .failure:
                return
            }
        }
    }

    private func tickLoop(_ authority: LeaseAuthority, _ coordinator: WorkloadCoordinator) {
        let interval = max(configuration.tickIntervalMilliseconds, 10)
        var sinceInvariantCheck = 0
        while !isStopping {
            authority.tick()
            coordinator.cleanup?.tick()
            coordinator.tick()
            sinceInvariantCheck += interval
            if sinceInvariantCheck >= 60_000 {
                sinceInvariantCheck = 0
                if authority.recovery == nil, let violations = try? authority.read({ try $0.invariantViolations() }),
                   let first = violations.first {
                    authority.enterRecovery(first.recoveryReason, detail: "\(first.kind.rawValue):\(first.subject)")
                    log("loadviand entered recovery reason=\(first.recoveryReason.rawValue)")
                }
            }
            var waited = 0
            while waited < interval, !isStopping {
                usleep(UInt32(min(50, interval - waited)) * 1_000)
                waited += 50
            }
        }
    }

    // MARK: - Status

    func statusResult() -> DaemonStatusResult {
        guard let authority = stateLock.withLock({ self.authorityRef }) else { return Self.placeholderStatus() }
        let record = try? authority.read { try $0.authority() }
        let recovery = authority.recovery
        let started = authority.startedAt
        let now = clock.now()
        return DaemonStatusResult(
            daemonVersion: SRMIdentity.version, protocolVersion: IPCProtocol.version, instanceId: authority.instanceId,
            startedAt: started.wallClock,
            uptimeSeconds: Double(now.monotonicNanoseconds &- started.monotonicNanoseconds) / 1e9,
            namespaceKind: authority.namespaceKind, namespaceId: record?.namespaceId, epoch: record?.epoch,
            mode: recovery == nil ? .normal : .recovery, recoveryReason: recovery?.reason,
            recoveryDetail: recovery.map { String($0.detail.prefix(200)) }, restart: authority.restart,
            store: try? authority.read { try $0.statistics() }, connections: connectionStatistics,
            activeSessions: authority.activeSessionCount, process: ProcessInfoReader.selfMetrics(),
            clock: authority.clockStatus, limits: configuration.ipcLimits, timing: configuration.timing,
            health: authority.health)
    }

    static func placeholderStatus() -> DaemonStatusResult {
        DaemonStatusResult(daemonVersion: SRMIdentity.version, protocolVersion: IPCProtocol.version, instanceId: "",
                           startedAt: Date(), uptimeSeconds: 0, namespaceKind: nil, namespaceId: nil, epoch: nil,
                           mode: .recovery, recoveryReason: .storeUnavailable, recoveryDetail: nil, restart: nil, store: nil,
                           connections: ConnectionStatistics(), activeSessions: 0,
                           process: ProcessInfoReader.selfMetrics(),
                           clock: ClockStatus(wallClock: Date(), monotonicNanoseconds: 0, wallClockAdjustments: 0,
                                              sleepIntervalsDetected: 0),
                           limits: .standard, timing: .standard)
    }

    /// `kern.bootsessionuuid`: changes on every boot (reboot detection for restart reconciliation).
    public static func bootSessionUUID() -> String? {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 0, size <= 128 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else { return nil }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }
}
