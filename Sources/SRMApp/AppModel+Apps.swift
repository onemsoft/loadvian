import AppKit
import SRMAppCore
import SRMCLI
import SRMCore
import SimulatorKit
import StorageKit

// M7-C Simulator App Intelligence (D-144…D-146). Lazy, on-demand and read-only: a one-level presence
// probe for the filters, metadata for the selected device only, and sizes only on request. Demo mode never
// reads the real device set. All filesystem work runs off the main thread at utility priority.
extension AppModel {
    /// One listing per device (no recursion, no subprocess), at most once a minute unless forced.
    func probeAppPresence(force: Bool) {
        guard !Showcase.isActive else { return }
        guard !appPresenceProbing, let inv = simulators else { return }
        guard AppInventoryGate.metadataRefusal(isDemo: isDemo, pressure: reading?.pressure) == nil else { return }
        if !force, let at = appPresence?.probedAt, Date().timeIntervalSince(at) < AppPresenceSnapshot.minimumInterval { return }
        appPresenceProbing = true
        let states = Dictionary(inv.devices.map { ($0.udid.uppercased(), $0.state) }, uniquingKeysWith: { a, _ in a })
        let previous = appPresence
        Task {
            // Shut-down devices whose state did not change keep their previous result (no listing).
            let snapshot = await Task.detached(priority: .utility) {
                AppPresenceSnapshot.probe(states: states, previous: previous, force: force,
                                          collector: SimulatorAppInventoryCollector(resolver: StorageRootResolver()),
                                          now: Date())
            }.value
            self.appPresence = snapshot
            self.appPresenceProbing = false
        }
    }

    /// Reads the installed applications of one device (metadata only). Cached; `force` re-reads.
    func loadApps(udid: String, force: Bool = false) {
        guard !Showcase.isActive else { return }
        let key = udid.uppercased()
        if !force, appInventories.get(key) != nil {
            appInventories.touch(key)
            return
        }
        if appInventoryLoading == key || appInventoryMeasuring == key { return }
        if let gate = AppInventoryGate.metadataRefusal(isDemo: isDemo, pressure: reading?.pressure) {
            appInventoryProblem = (key, gate, nil)
            return
        }
        appInventoryTask?.cancel()
        appInventoryMeasuring = nil
        appInventoryLoading = key
        appInventoryProblem = nil
        appInventoryTask = Task {
            let inner = Task.detached(priority: .utility) {
                SimulatorAppInventoryCollector(resolver: StorageRootResolver()).metadata(udid: key, now: Date())
            }
            let inv = await withTaskCancellationHandler { await inner.value } onCancel: { inner.cancel() }
            guard self.appInventoryLoading == key else { return }
            self.appInventoryLoading = nil
            self.appInventoryTask = nil
            if inv.cancelled {
                self.appInventoryProblem = (key, nil, DiagnosticError(code: .commandCancelled, message: "inventory cancelled"))
            }
            self.appInventories.put(inv)
            if var p = self.appPresence { p.devices[key] = inv.presence; self.appPresence = p }
        }
    }

    /// Measures the selected device's containers with the shared bounded scanner (one scan at a time).
    func measureApps(udid: String) {
        guard !Showcase.isActive else { return }
        let key = udid.uppercased()
        guard appInventoryLoading == nil, appInventoryMeasuring == nil else { return }
        if let gate = AppInventoryGate.measureRefusal(isDemo: isDemo, hostCondition: hostCondition,
                                                      policyConstrained: policy?.constrained,
                                                      otherScanRunning: deviceStorageMeasuring || developerStorageScanning) {
            appInventoryProblem = (key, gate, nil)
            return
        }
        appInventoryMeasuring = key
        appInventoryProblem = nil
        appInventoryTask = Task {
            let inner = Task.detached(priority: .utility) { () -> Result<SimulatorAppInventory, DiagnosticError> in
                let env = StorageEnvironment.live(runner: ProcessCommandRunner())
                let collector = SimulatorAppInventoryCollector(resolver: env.resolver)
                let meta = collector.metadata(udid: key, now: Date())
                if meta.cancelled { return .failure(DiagnosticError(code: .commandCancelled, message: "inventory cancelled")) }
                let scanner = StorageScanner(pressure: env.pressure, monotonicNanoseconds: env.monotonicNanoseconds)
                do throws(DiagnosticError) {
                    return .success(try await collector.measure(
                        meta, resolver: env.resolver, scanner: scanner,
                        budget: ScanBudget(maxDurationSeconds: 45, maxEntries: 400_000, measurePrivateSize: false),
                        now: { Date() }))
                } catch {
                    return .failure(error)
                }
            }
            let result = await withTaskCancellationHandler { await inner.value } onCancel: { inner.cancel() }
            guard self.appInventoryMeasuring == key else { return }
            self.appInventoryMeasuring = nil
            self.appInventoryTask = nil
            switch result {
            case .success(let inv):
                self.appInventories.put(inv)
                if let stop = inv.sizes?.stopReason {
                    self.appInventoryProblem = (key, nil, stop == ScanStopReason.cancelled.rawValue
                        ? DiagnosticError(code: .commandCancelled, message: "measurement cancelled")
                        : DiagnosticError(code: .partialData, message: "scan stopped early", context: ["reason": stop]))
                }
            case .failure(let e):
                self.appInventoryProblem = (key, nil, e)
            }
        }
    }

    func cancelAppInventory() {
        appInventoryTask?.cancel()
    }

    /// Selects the validated device directory in Finder. Creates and modifies nothing.
    @discardableResult
    func revealDeviceDirectory(udid: String) -> Bool {
        guard !isDemo, case .success(let path) = DeviceDirectoryLocator.validated(udid: udid, resolver: StorageRootResolver())
        else { return false }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path, isDirectory: true)])
        return true
    }
}
