import Darwin
import Foundation
import XCTest
import IPCKit
import LeaseKit
import SRMCore
import StateStore
@testable import SRMDaemon

/// Isolated, short (<104-byte socket path) state and runtime directories under /tmp. Test-owned.
final class DaemonDirs {
    let root: String
    var state: String { root + "/state" }
    var runtime: String { root + "/run" }
    var socket: String { runtime + "/" + SRMPaths.socketFileName }
    var database: String { state + "/" + SRMPaths.databaseFileName }

    init() {
        var template = Array("/tmp/srmd.XXXXXX".utf8CString)
        let p = template.withUnsafeMutableBufferPointer { mkdtemp($0.baseAddress!) }
        root = p.map { String(cString: $0) } ?? "/tmp/srmd.fallback.\(getpid())"
    }

    deinit { try? FileManager.default.removeItem(atPath: root) }
}

enum Fixtures {
    static func pool(_ count: Int = 2, pool: String = "p", workload: WorkloadObservation? = nil) -> PoolFixture {
        PoolFixture(devices: (0..<count).map {
            PoolFixture.Device(id: "synthetic-\($0)", name: "Synthetic \($0)", pool: pool, workload: workload)
        })
    }
}

extension XCTestCase {
    /// Unwraps a protocol result or fails with the error code.
    func ok<R>(_ r: Result<R, IPCErrorBody>, file: StaticString = #filePath, line: UInt = #line) throws -> R {
        switch r {
        case .success(let v): return v
        case .failure(let e):
            XCTFail("unexpected error \(e.code.rawValue) \(e.args)", file: file, line: line)
            throw e
        }
    }

    func errorCode<R>(_ r: Result<R, IPCErrorBody>) -> LeaseReasonCode? {
        if case .failure(let e) = r { return e.code }
        return nil
    }

    func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            usleep(20_000)
        }
        return condition()
    }
}

extension Result {
    var failureValue: Failure? {
        if case .failure(let f) = self { return f }
        return nil
    }
}

/// Lock-protected mutable value for counters shared with `concurrentPerform` closures (Swift 6).
final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func mutate(_ body: (inout Value) -> Void) { lock.withLock { body(&value) } }
    var current: Value { lock.withLock { value } }
}
