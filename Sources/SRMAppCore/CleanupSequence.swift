/// The order of cleanup work in the app (M10-R1, D-254): one job at a time, in the order asked for. Recovery and
/// acknowledgement tell the service that this app runs no cleanup, so they may never overlap with one.
@MainActor
public final class CleanupSequence {
    private var last: Task<Void, Never>?
    private var cleaning: Task<Void, Never>?

    public init() {}

    /// A cleanup is running or waits for an earlier recovery.
    public var isCleaning: Bool { cleaning != nil }

    /// Waits for earlier recoveries, then runs. False when a cleanup is already on its way.
    /// - Parameter then: runs after the cleanup has ended, when a recovery is allowed again.
    @discardableResult
    public func clean(_ job: @escaping @MainActor () async -> Void, then: @escaping @MainActor () -> Void) -> Bool {
        guard cleaning == nil else { return false }
        let earlier = last
        let task = Task {
            await earlier?.value
            await job()
            cleaning = nil
            then()
        }
        cleaning = task
        last = task
        return true
    }

    /// Runs after earlier recoveries. False while a cleanup is on its way: nothing is recovered then.
    @discardableResult
    public func recover(_ job: @escaping @MainActor () async -> Void) -> Bool {
        guard cleaning == nil else { return false }
        let earlier = last
        last = Task {
            await earlier?.value
            await job()
        }
        return true
    }

    /// Stops the cleanup before its next item, also when it still waits. Recoveries are never cancelled.
    public func cancelCleaning() { cleaning?.cancel() }
}
