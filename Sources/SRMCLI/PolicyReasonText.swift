import PolicyKit

/// English fallback text for policy reason codes (D-045: presentation layer only; JSON carries the
/// codes and arguments). Exhaustive: a new code fails to compile until it has text. Turkish follows
/// with the CLI String Catalog (Phase 07 / M3).
enum PolicyReasonText {
    static func english(_ code: PolicyReasonCode) -> String {
        switch code {
        case .engineRecoveryMode: "The daemon is in recovery mode; nothing new is admitted"
        case .engineShuttingDown: "The daemon is shutting down; nothing new is admitted"
        case .invalidRequest: "The request is invalid"
        case .duplicateWorkload: "This session already has a workload with this build identity"
        case .sessionWorkloadLimit: "This session has reached its workload limit"
        case .observationUnavailable: "Host signals are unavailable; waiting fails safe"
        case .observationStale: "Host signals are too old; waiting fails safe"
        case .pressureUnknown: "Memory pressure is unknown"
        case .swapRateUnknown: "Swap activity rate is not known yet (needs two samples)"
        case .diskCapacityUnknown: "Available disk capacity is unknown"
        case .leaseRequired: "Simulator work needs an active device lease held by this session"
        case .leaseInvalid: "The device lease or fence is not valid"
        case .leaseNotAuthorizing: "The device lease is in grace and authorizes no new work"
        case .noManagedDeviceAvailable: "No managed device is available"
        case .simulatorBootNotAuthorized: "Booting or creating simulators is not authorized"
        case .memoryPressureCritical: "Memory pressure is critical"
        case .swapActivityCritical: "Swap-out activity is at the critical limit"
        case .memoryPressureWarning: "Memory pressure is at warning level"
        case .swapActivityHigh: "Swap-out activity is high"
        case .constrainedHysteresis: "Recently constrained; waiting for conditions to stay normal"
        case .startupWarmup: "The daemon just started; resource history is not known yet"
        case .diskBelowFloor: "Available disk space is below the configured floor"
        case .heavySlotsFull: "All build/test slots are reserved"
        case .workloadLimitReached: "The managed workload limit is reached"
        case .projectQuotaReached: "This project's build/test quota is reached"
        case .buildIdentityBusy: "Another workload holds this build identity"
        case .queueHasWaiters: "Earlier requests are waiting (FIFO)"
        case .heavyAdmissionCooldown: "Cooling down after the last build/test admission"
        case .cpuSaturated: "Host CPU is saturated"
        case .admitted: "Admitted"
        case .deviceReused: "Admitted on the already leased device"
        case .cpuUnknown: "CPU utilization is unknown (secondary signal)"
        case .swapOccupancyIgnored: "Swap occupancy is informational only, not an admission signal"
        case .optimizationOpportunity: "An optimization provider could help (described only, never applied)"
        case .workloadCompleted: "Completed"
        case .workloadFailed: "Reported as failed"
        case .workloadCancelled: "Cancelled"
        case .queueWaitExpired: "Expired while waiting in the queue"
        case .admissionStartTimeout: "Admitted but not started in time; reservation released"
        case .runDeadlineExceeded: "Run deadline exceeded; reservation released (the work itself was not touched)"
        case .sessionEnded: "The owning session ended"
        case .leaseLost: "The device lease ended"
        case .deniedOnReevaluation: "Denied when the queue was re-evaluated"
        case .launchUnconfirmed: "Start was authorized but no launched process was found; reservation released"
        case .processExited: "The build process exited (observed)"
        case .survivingWorkload: "A build still running from before a daemon restart; kept accounted until it exits"
        case .userApproved: "Admitted by an explicit user approval"
        case .unrecognized: "Unrecognized reason"
        }
    }
}
