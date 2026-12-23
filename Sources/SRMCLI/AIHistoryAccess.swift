import Darwin
import Foundation
import IPCKit
import LeaseKit
import SRMCore
import StateStore
import StorageKit

// M8-F.2A (D-204, D-205): one interface over the two supported ways to reach AI storage history and the
// project registry. Production uses the running `loadviand` (protocol 6), which owns the authoritative
// store; there is no second database and no direct store access while the service runs. The offline,
// instance-locked session stays for isolated test namespaces (`--test-namespace --state-dir`) and tests.

/// Context key on history errors: what the user can do about it (the app localizes it).
public enum AIHistoryServiceState: String, Sendable, Hashable {
    /// No `loadviand` listens on the socket.
    case notRunning = "not_running"
    /// The running service speaks no protocol with AI history (for example Loadvian 1.1, protocol 5).
    case incompatible
    /// The service refused this client (only Loadvian's app and `loadvian storage` may use history).
    case untrusted
    /// The service is in recovery mode or its store is unavailable.
    case unavailable
    /// The service refused the request itself (validation, limits, duplicate registration).
    case refused
    public static let contextKey = "history_service"
}

/// Uniform access used by the CLI commands and by `AIWorkspaceHistory` (the app).
protocol AIHistoryAccess: AnyObject {
    func snapshots(family: AIProviderFamily?) throws -> (snapshots: [AIFamilySnapshot], undecodable: Int)
    func registeredProjects() throws -> [AIRegisteredProject]
    func save(_ snapshots: [AIFamilySnapshot], now: Date) throws -> (ids: [String], pruned: Int)
    func reset() throws -> Int
    func register(name: String, root: String, provider: AIProviderFamily?, now: Date) throws -> AIProjectResult
    func unregister(id: String, now: Date) throws -> AIProjectResult
    func close()
    /// Where the listed measurements come from (TD-M8F2C-04, D-212): `client_reported_validated` when the service
    /// returned them; `nil` for the offline isolated store, which validates nothing.
    var provenance: AIHistoryProvenance? { get }
}

/// Machine-readable origin of history measurements (additive CLI JSON, D-212). The measurement is always made
/// by a client (the app or the CLI); the service validates structure only and never re-measures.
struct AIHistoryMeasurementOrigin: Encodable, Equatable {
    let provenance: String?
    let measuredBy: String
    let serviceStructuralValidation: Bool
    let serviceMeasured: Bool

    init(_ p: AIHistoryProvenance?) {
        provenance = p?.rawValue
        measuredBy = "client"
        serviceStructuralValidation = p == .clientReportedValidated
        serviceMeasured = false
    }
}

enum AIHistoryAccessFactory {
    /// `testNamespace`: the offline isolated store in `stateDirectory`. Otherwise the service at `socketPath`.
    static func open(testNamespace: Bool, stateDirectory: String?, socketPath: String,
                     now: Date) -> Result<any AIHistoryAccess, DiagnosticError> {
        if testNamespace || stateDirectory != nil {
            return AIHistorySession.open(testNamespace: testNamespace, stateDirectory: stateDirectory, now: now)
                .map { $0 as any AIHistoryAccess }
        }
        return AIHistoryServiceSession.open(socketPath: socketPath).map { $0 as any AIHistoryAccess }
    }

    static func decode(_ payload: String, _ decoder: JSONDecoder) -> AIFamilySnapshot? {
        guard let s = try? decoder.decode(AIFamilySnapshot.self, from: Data(payload.utf8)),
              s.payloadVersion == AIFamilySnapshot.currentPayloadVersion else { return nil }
        return s
    }
}

extension AIHistorySession: AIHistoryAccess {
    /// The offline isolated store validates nothing and has no service provenance.
    var provenance: AIHistoryProvenance? { nil }

    func reset() throws -> Int { try store.resetAIHistory() }

    func register(name: String, root: String, provider: AIProviderFamily?, now: Date) throws -> AIProjectResult {
        let canonical: String
        switch AIProjectRootValidation.canonical(root) {
        case .success(let c): canonical = c
        case .failure(let f): throw DiagnosticError(code: .usage, message: "--root: " + f.rawValue.replacingOccurrences(of: "_", with: " "))
        }
        let r = try store.registerAIProject(displayName: name, rootPath: canonical, provider: provider?.rawValue, now: now)
        return AIProjectResult(id: r.id, displayName: r.displayName, provider: r.provider, state: r.state)
    }

    func unregister(id: String, now: Date) throws -> AIProjectResult {
        let r = try store.unregisterAIProject(id: id, now: now)
        return AIProjectResult(id: r.id, displayName: r.displayName, provider: r.provider, state: r.state)
    }
}

/// The supported production path: requests to the running service over the versioned socket.
public final class AIHistoryServiceSession: AIHistoryAccess {
    static let requiredProtocol = 6
    /// `ai_history.summary` (M12).
    static let summaryProtocol = 8
    static let maxPagesPerFamily = 20
    private let client: IPCClient
    private(set) var provenance: AIHistoryProvenance?

    private init(client: IPCClient) { self.client = client }

    static func failure(_ state: AIHistoryServiceState, _ message: String, code: DiagnosticCode = .operationDisabled)
        -> DiagnosticError {
        DiagnosticError(code: code, message: message, context: [AIHistoryServiceState.contextKey: state.rawValue])
    }

    /// Connects and checks with `daemon.hello` that the service speaks protocol 6; nothing else is sent to
    /// an older service, so a mismatch never executes anything.
    static func open(socketPath: String, timeoutMilliseconds: Int = 10_000, protocol required: Int = requiredProtocol)
        -> Result<AIHistoryServiceSession, DiagnosticError> {
        let client: IPCClient
        do { client = try IPCClient(socketPath: socketPath, timeoutMilliseconds: timeoutMilliseconds) } catch {
            if case .daemonNotRunning = error {
                return .failure(failure(.notRunning, "the Loadvian service is not running; AI history is kept by the service",
                                        code: .measurementUnavailable))
            }
            return .failure(failure(.unavailable, "the Loadvian service could not be reached", code: .measurementUnavailable))
        }
        let hello: HelloResult
        do {
            switch try client.call(.daemonHello, EmptyParams(), as: HelloResult.self, version: IPCProtocol.minimumSupportedVersion) {
            case .success(let h): hello = h
            case .failure: return .failure(failure(.unavailable, "the Loadvian service did not answer", code: .measurementUnavailable))
            }
        } catch {
            return .failure(failure(.unavailable, "the Loadvian service did not answer", code: .measurementUnavailable))
        }
        guard hello.maximumSupportedVersion >= required, IPCProtocol.supports(required) else {
            client.close()
            return .failure(failure(.incompatible, "the running Loadvian service \(hello.daemonVersion) speaks protocol "
                                    + "\(hello.maximumSupportedVersion); AI history needs protocol \(required). Nothing was sent."))
        }
        return .success(AIHistoryServiceSession(client: client))
    }

    func close() { client.close() }

    private func call<P: Encodable, R: Decodable>(_ method: IPCMethod, _ params: P, _: R.Type, version: Int = requiredProtocol) throws -> R {
        let result: Result<R, IPCErrorBody>
        do { result = try client.call(method, params, as: R.self, version: version) } catch {
            throw Self.failure(.unavailable, "the connection to the Loadvian service failed", code: .measurementUnavailable)
        }
        switch result {
        case .success(let r): return r
        case .failure(let e): throw Self.map(e)
        }
    }

    static func map(_ e: IPCErrorBody) -> DiagnosticError {
        switch e.code {
        case .untrustedApprovalSurface:
            return failure(.untrusted, "the service accepts AI history requests only from Loadvian's app and 'loadvian storage' commands")
        case .recoveryMode, .storeUnavailable, .storeBusy, .persistenceFailure, .shuttingDown:
            return failure(.unavailable, "the service store is unavailable (\(e.code.rawValue)); nothing was changed",
                           code: .measurementUnavailable)
        case .unsupportedProtocolVersion, .methodRequiresNewerProtocol, .unknownMethod:
            return failure(.incompatible, "the service does not support AI history (\(e.code.rawValue))")
        default:
            let reason = e.args["reason"].map { " (\(DiagnosticSanitizer(maxCharacters: 60).sanitize($0)))" } ?? ""
            return failure(.refused, "the service refused the request: \(e.code.rawValue)\(reason)", code: .usage)
        }
    }

    func snapshots(family: AIProviderFamily?) throws -> (snapshots: [AIFamilySnapshot], undecodable: Int) {
        let decoder = AIHistorySession.payloadDecoder()
        var out: [AIFamilySnapshot] = []
        var bad = 0
        for f in family.map({ [$0] }) ?? AIProviderFamily.allCases {
            var cursor: AIHistoryCursor?
            for _ in 0..<Self.maxPagesPerFamily {
                let page = try call(.aiHistoryList, AIHistoryListParams(family: f.rawValue, limit: AIHistoryLimits.maxListLimit,
                                                                        before: cursor), AIHistoryListResult.self)
                provenance = page.provenance
                for row in page.rows {
                    if let s = AIHistoryAccessFactory.decode(row.payload, decoder), s.family == f { out.append(s) } else { bad += 1 }
                }
                guard let next = page.next else { break }
                cursor = next
            }
        }
        return (out.sorted { $0.completedAt > $1.completedAt }, bad)
    }

    /// Totals without paths (M12, D-269): also for `loadvian recommendations` and `loadvian mcp`.
    public static func summary(socketPath: String) -> Result<AIHistorySummary, DiagnosticError> {
        open(socketPath: socketPath, protocol: summaryProtocol).flatMap { s in
            defer { s.close() }
            do {
                let r = try s.call(.aiHistorySummary, EmptyParams(), AIHistorySummaryResult.self, version: summaryProtocol)
                return .success(try AIHistorySession.payloadDecoder().decode(AIHistorySummary.self, from: Data(r.summary.utf8)))
            } catch let e as DiagnosticError {
                return .failure(e)
            } catch {
                return .failure(failure(.unavailable, "the service answered in an unknown form", code: .invalidOutput))
            }
        }
    }

    func registeredProjects() throws -> [AIRegisteredProject] {
        try call(.aiProjectsList, EmptyParams(), AIProjectsListResult.self).projects.map { e in
            AIRegisteredProject(id: e.id, displayName: e.displayName, provider: e.provider.flatMap(AIProviderFamily.init(rawValue:)),
                                registeredAt: Date(milliseconds: e.registeredAtMs), rootPath: e.rootPath,
                                rootAvailability: AIProjectRootAvailability.observe(e.rootPath))
        }
    }

    func save(_ snapshots: [AIFamilySnapshot], now _: Date) throws -> (ids: [String], pruned: Int) {
        guard let scanID = snapshots.first?.scanID else { return ([], 0) }
        let encoder = AIHistorySession.payloadEncoder()
        var payloads: [String] = []
        for s in snapshots {
            let data = try encoder.encode(s)
            guard data.count <= AIHistoryLimits.maxPayloadBytes else { throw AIHistoryStoreError.payloadTooLarge(data.count) }
            payloads.append(String(decoding: data, as: UTF8.self))
        }
        let r = try call(.aiHistorySave, AIHistorySaveParams(scanId: scanID, snapshots: payloads), AIHistorySaveResult.self)
        return (r.snapshotIds, r.prunedSnapshots)
    }

    func reset() throws -> Int {
        try call(.aiHistoryReset, AIHistoryResetParams(confirm: true), AIHistoryResetResult.self).deletedSnapshots
    }

    func register(name: String, root: String, provider: AIProviderFamily?, now _: Date) throws -> AIProjectResult {
        // Early feedback only; the service checks the root again itself.
        if case .failure(let f) = AIProjectRootValidation.canonical(root) {
            throw DiagnosticError(code: .usage, message: "--root: " + f.rawValue.replacingOccurrences(of: "_", with: " "))
        }
        return try call(.aiProjectRegister, AIProjectRegisterParams(displayName: name, root: root, provider: provider?.rawValue),
                        AIProjectResult.self)
    }

    func unregister(id: String, now _: Date) throws -> AIProjectResult {
        try call(.aiProjectUnregister, AIProjectUnregisterParams(projectId: id), AIProjectResult.self)
    }
}
