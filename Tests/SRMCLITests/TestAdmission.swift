@testable import StorageKit

extension ScanAdmission {
    /// In-process admission for unit tests (no contention between parallel test workers on the real
    /// per-user lock). Cross-process behaviour is covered by `StorageKitTests.ScanAdmissionTests`.
    static func isolateForUnitTests() {
        if shared.lockDirectory != nil { shared = ScanAdmission(lockDirectory: nil) }
    }
}
