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
        }
    }
}

/// The foreground per-user daemon (`srmd run`). No LaunchAgent, no root, no TCP, no restart loop:
/// it runs until SIGINT/SIGTERM or `stop()`, then shuts down gracefully.
public final class DaemonServer: @unchecked Sendable {
    public let configuration: DaemonConfiguration
    private let clock: any SRMClock
    private let probeOverride: (any WorkloadProbe)?
    private let snapshotSources: SnapshotSources
    private let log: @Sendable (String) -> Void
    /// Peer admission rule; the default accepts only the daemon's own effective UID.
    private let peerAllowed: @Sendable (PeerCredentials) -> Bool

    private let stateLock = NSLock()
    private var listener: Int32 = -1
    private var instanceLock: InstanceLock?
    public private(set) var authority: LeaseAuthority?
    private var router: RequestRouter?
    private var cache: SnapshotCache?
    private var stopping = false
    private var stopped = false
    private var started = false
    private var activeConnections = 0
    private var stats = ConnectionStatistics()
    private var nextConnectionId = 0
    private let workers = DispatchGroup()
    private let shutdownRequested = DispatchSemaphore(value: 0)
    public private(set) var startup: (mode: AuthorityMode, reason: LeaseReasonCode?, detail: String?) = (.normal, nil, nil)

    public init(configuration: DaemonConfiguration, clock: any SRMClock = SystemClock(), probe: (any WorkloadProbe)? = nil,
                snapshots: SnapshotSources = .none, log: @escaping @Sendable (String) -> Void = { _ in },
                peerAllowed: (@Sendable (PeerCredentials) -> Bool)? = nil) {
        self.configuration = configuration
        self.clock = clock
        probeOverride = probe
        snapshotSources = snapshots
        self.log = log
        self.peerAllowed = peerAllowed ?? { $0.uid == geteuid() }
    }

    private var isStopping: Bool { stateLock.withLock { stopping } }

    public var connectionStatistics: ConnectionStatistics {
        stateLock.withLock {
            var s = stats
            s.active = activeConnections
            s.maximum = configuration.ipcLimits.maxConnections
            return s
        }
    }

    // MARK: - Lifecycle

    public func start() throws(DaemonStartError) {
        let cfg = configuration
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
                               options: .init(limits: cfg.leaseLimits, faults: cfg.storeFaults)) {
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
        let probe: any WorkloadProbe = probeOverride
            ?? (cfg.fixture.map { FixtureWorkloadProbe(fixture: $0) } ?? UnverifiedWorkloadProbe())
        let authority = LeaseAuthority(store: store, recovery: recovery, clock: clock, timing: cfg.timing,
                                       namespaceKind: cfg.namespaceKind, probe: probe, instanceId: instanceId,
                                       restart: restart)
        let cache = SnapshotCache(sources: snapshotSources, clock: clock)
        let router = RequestRouter(authority: authority, snapshots: cache, limits: cfg.ipcLimits,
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
        stateLock.withLock {
            listener = fd
            instanceLock = lock
            self.authority = authority
            self.router = router
            self.cache = cache
            started = true
            startup = (authority.recovery == nil ? .normal : .recovery, authority.recovery?.reason,
                       authority.recovery?.detail)
        }
        log("srmd started instance=\(instanceId) namespace=\(cfg.namespaceKind.rawValue) "
            + "mode=\(authority.recovery == nil ? "normal" : "recovery")"
            + (authority.recovery.map { " reason=\($0.reason.rawValue)" } ?? ""))
        spawn { [self] in acceptLoop(fd) }
        spawn { [self] in tickLoop(authority) }
    }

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

    /// Graceful stop: no new connections, connections finish their current request, bounded wait,
    /// clean-shutdown record, own socket node removed, instance lock released.
    public func stop() {
        let proceed = stateLock.withLock { () -> Bool in
            stopping = true
            if stopped || !started { return false }
            stopped = true
            return true
        }
        guard proceed else { return }
        let grace = DispatchTime.now() + .milliseconds(configuration.shutdownGraceMilliseconds)
        let drained = workers.wait(timeout: grace) == .success
        let (fd, authority, lock) = stateLock.withLock { (listener, self.authority, instanceLock) }
        if fd >= 0 { close(fd) }
        if let store = authority?.store {
            if let id = authority?.instanceId, authority?.recovery == nil {
                try? store.markInstanceStopped(id: id, clean: drained, now: clock.now().wallClock)
            }
            store.close()
        }
        try? StaleSocket.clear(path: configuration.socketPath)
        lock?.release()
        stateLock.withLock {
            listener = -1
            instanceLock = nil
        }
        log("srmd stopped drained=\(drained)")
    }

    // MARK: - Accept and serve

    private func acceptLoop(_ listenerFD: Int32) {
        while !isStopping {
            let fd: Int32?
            do {
                fd = try UnixSocket.accept(listenerFD, timeoutMilliseconds: 250)
            } catch {
                usleep(50_000)
                continue
            }
            guard let fd else { continue }
            admit(fd)
        }
    }

    private func admit(_ fd: Int32) {
        guard let router else {
            close(fd)
            return
        }
        guard let peer = UnixSocket.peerCredentials(fd), peerAllowed(peer) else {
            stateLock.withLock { stats.rejectedPeer += 1 }
            reject(fd, router.errorPayload(nil, IPCErrorBody(code: .peerRejected)))
            return
        }
        let admitted = stateLock.withLock { () -> Int? in
            guard !stopping else { return nil }
            guard activeConnections < configuration.ipcLimits.maxConnections else {
                stats.rejectedLimit += 1
                return nil
            }
            activeConnections += 1
            stats.accepted += 1
            nextConnectionId += 1
            return nextConnectionId
        }
        guard let connectionId = admitted else {
            let code: LeaseReasonCode = isStopping ? .shuttingDown : .connectionLimit
            reject(fd, router.errorPayload(nil, IPCErrorBody(code: code, retryable: true)))
            return
        }
        spawn { [self] in serve(fd, connectionId: connectionId, peer: peer, router: router) }
    }

    private func reject(_ fd: Int32, _ payload: Data) {
        if let frame = try? FrameCodec.encode(payload, limit: configuration.ipcLimits.maxResponseFrameBytes) {
            _ = FrameIO.writeAll(fd, frame, timeoutMilliseconds: 500)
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

    private func serve(_ fd: Int32, connectionId: Int, peer: PeerCredentials, router: RequestRouter) {
        let limits = configuration.ipcLimits
        var context = ConnectionContext(id: connectionId, peer: peer)
        var limiter = RateLimiter(ratePerSecond: limits.rateLimitPerSecond, burst: limits.rateLimitBurst,
                                  nowNanoseconds: clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
        defer {
            close(fd)
            stateLock.withLock { activeConnections -= 1 }
            if let sid = context.sessionId { authority?.connectionClosed(sessionId: sid) }
        }
        while !isStopping {
            let result = FrameIO.readFrame(fd, limit: limits.maxRequestFrameBytes,
                                           idleTimeoutMilliseconds: limits.idleTimeoutMilliseconds,
                                           frameTimeoutMilliseconds: limits.frameTimeoutMilliseconds,
                                           shouldStop: { [self] in isStopping })
            switch result {
            case .success(let data):
                guard limiter.allow(nowNanoseconds: clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) else {
                    stateLock.withLock { stats.rateLimited += 1 }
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

    private func tickLoop(_ authority: LeaseAuthority) {
        let interval = max(configuration.tickIntervalMilliseconds, 10)
        var sinceInvariantCheck = 0
        while !isStopping {
            authority.tick()
            sinceInvariantCheck += interval
            if sinceInvariantCheck >= 60_000 {
                sinceInvariantCheck = 0
                if authority.recovery == nil, let store = authority.store,
                   let violations = try? store.invariantViolations(), let first = violations.first {
                    authority.enterRecovery(first.recoveryReason, detail: "\(first.kind.rawValue):\(first.subject)")
                    log("srmd entered recovery reason=\(first.recoveryReason.rawValue)")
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
        guard let authority = stateLock.withLock({ self.authority }) else { return Self.placeholderStatus() }
        let store = authority.store
        let record = try? store?.authority()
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
            store: try? store?.statistics(), connections: connectionStatistics,
            activeSessions: authority.activeSessionCount, process: ProcessInfoReader.selfMetrics(),
            clock: authority.clockStatus, limits: configuration.ipcLimits, timing: configuration.timing)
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
