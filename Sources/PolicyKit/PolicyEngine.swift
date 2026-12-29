/// Deterministic admission policy (`docs/resource-policy.md` §5). A pure function of its inputs:
/// the same request, observation, load, state and configuration always give the same evaluation.
///
/// Evaluation order (hard gates first; nothing later can bypass an earlier gate):
/// 1. engine health, 2. request validity and duplicates, 3. observation validity (fail safe),
/// 4. device certainty (lease), 5. critical pressure / swap storm, 6. disk floor,
/// 7. hard concurrency limits and FIFO order, 8. constrained state (warning, hysteresis, warm-up),
/// 9. pacing (cooldown, CPU), 10. reuse of a leased device, 11. allow.
/// The first failing gate decides (a DENY gate always dominates); every other failing gate is still
/// reported (explainability).
/// The engine only admits or refuses *new* work: it never asks to stop, suspend or reassign
/// existing work, whatever the pressure.
public enum PolicyEngine {
    struct Gate {
        var decision: PolicyDecision
        var reason: PolicyReason
        var retryAfter: Int64?
    }

    public static func evaluate(_ request: WorkloadRequest, observation: PolicyObservation, load: CoordinatorLoad,
                                state: PolicyEngineState, configuration c: PolicyConfiguration = .standard,
                                optimizationProviderAvailable: Bool = false) -> PolicyEvaluation {
        var gates: [Gate] = []
        var notes: [PolicyReason] = []
        func block(_ d: PolicyDecision, _ code: PolicyReasonCode, _ args: [String: String] = [:], retry: Int64? = nil) {
            gates.append(Gate(decision: d, reason: PolicyReason(code, args), retryAfter: retry))
        }
        let category = request.category
        let heavy = category.isHeavy

        // 1. Engine health.
        switch state.health {
        case .shuttingDown: block(.deny, .engineShuttingDown)
        case .recovery: block(.wait, .engineRecoveryMode)
        case .normal: break
        }

        // 2. Request validity and duplicates.
        if request.projectId.isEmpty { block(.deny, .invalidRequest, ["field": "project"]) }
        if let identity = request.buildIdentity {
            if load.ownBuildIdentities.contains(identity) {
                block(.deny, .duplicateWorkload, ["build_identity": identity])
            }
        }
        if load.sessionNonTerminal >= c.maxNonTerminalWorkloadsPerSession {
            block(.deny, .sessionWorkloadLimit, ["limit": String(c.maxNonTerminalWorkloadsPerSession)])
        }

        // 3. Observation validity: unknown or stale critical observations fail safe (WAIT).
        let signals: HostSignals?
        switch observation.status {
        case .fresh, .stale:
            if let age = observation.ageMilliseconds, age <= c.maxObservationAgeMilliseconds, observation.signals != nil {
                signals = observation.signals
            } else if observation.signals != nil {
                signals = nil
                block(.wait, .observationStale, ["age_ms": observation.ageMilliseconds.map(String.init) ?? "unknown",
                                                 "max_age_ms": String(c.maxObservationAgeMilliseconds)])
            } else {
                signals = nil
                block(.wait, .observationUnavailable, ["status": observation.status.rawValue])
            }
        case .unavailable, .disabled:
            signals = nil
            block(.wait, .observationUnavailable, ["status": observation.status.rawValue])
        }
        if let s = signals {
            if s.pressure == .unknown { block(.wait, .pressureUnknown) }
            if s.swapOutBytesPerSecond == nil, !category.isLight { block(.wait, .swapRateUnknown) }
            if s.swapUsedBytes != nil { notes.append(PolicyReason(.swapOccupancyIgnored, blocking: false)) }
        }

        // 4. Device certainty: simulator work needs an authorizing lease held by the same session.
        //    The engine never boots, creates or adopts a device.
        if category.requiresDeviceLease {
            switch request.lease {
            case .none:
                var args: [String: String] = [:]
                if let n = load.availableManagedDevices { args["available_devices"] = String(n) }
                block(.defer, .leaseRequired, args, retry: c.defaultRetryAfterMilliseconds)
                if load.availableManagedDevices == 0 {
                    notes.append(PolicyReason(.noManagedDeviceAvailable, blocking: false))
                    notes.append(PolicyReason(.simulatorBootNotAuthorized, blocking: false))
                }
            case .grace(let device):
                block(.deny, .leaseNotAuthorizing, ["device_id": device, "phase": "grace"])
            case .invalid(let code):
                block(.deny, .leaseInvalid, ["lease_reason": code])
            case .active:
                break
            }
        }

        // 5. Critical pressure or swap storm: no new work of any category.
        if let s = signals {
            if s.pressure == .critical { block(.wait, .memoryPressureCritical) }
            if let rate = s.swapOutBytesPerSecond, rate >= c.swapOutCriticalBytesPerSecond {
                block(.wait, .swapActivityCritical, ["rate_bps": String(Int64(rate)),
                                                     "limit_bps": String(Int64(c.swapOutCriticalBytesPerSecond))])
            }
        }

        // 6. Disk floor for work that writes build products or app data.
        if !category.isLight, let s = signals {
            if let available = s.diskAvailableBytes {
                if available < c.minFreeDiskBytes {
                    block(.wait, .diskBelowFloor, ["available_bytes": String(available),
                                                   "floor_bytes": String(c.minFreeDiskBytes)])
                }
            } else {
                block(.wait, .diskCapacityUnknown)
            }
        }

        // 7. Hard concurrency limits (reservations) and FIFO order.
        // A second build beside one whose measured size was small. Every other gate still counts, so only at normal pressure.
        let beside = category == .build && load.reservedHeavy >= c.maxConcurrentHeavyWorkloads
            && load.reservedHeavy == load.reserved[.build, default: 0] && load.reservedHeavy < c.smallBuilds?.maxBuilds ?? 0
            && c.smallBuilds?.admits(running: state.runningBuild, available: signals?.memoryAvailableBytes) == true
        if heavy, load.reservedHeavy >= c.maxConcurrentHeavyWorkloads, !beside {
            block(.wait, .heavySlotsFull, ["reserved": String(load.reservedHeavy),
                                           "limit": String(c.maxConcurrentHeavyWorkloads)])
        }
        if load.reservedTotal >= c.maxConcurrentWorkloads {
            block(.wait, .workloadLimitReached, ["reserved": String(load.reservedTotal),
                                                 "limit": String(c.maxConcurrentWorkloads)])
        }
        if heavy, (load.reservedHeavyByProject[request.projectId] ?? 0) >= c.maxHeavyWorkloadsPerProject {
            block(.wait, .projectQuotaReached, ["project": request.projectId,
                                                "limit": String(c.maxHeavyWorkloadsPerProject)])
        }
        if let identity = request.buildIdentity, load.busyBuildIdentities.contains(identity) {
            block(.wait, .buildIdentityBusy, ["build_identity": identity])
        }
        if load.queuedAhead > 0 { block(.wait, .queueHasWaiters, ["ahead": String(load.queuedAhead)]) }

        // 8. Constrained state: warning pressure, high swap activity, hysteresis, start-up warm-up.
        let constrained = isConstrained(signals: signals, state: state, configuration: c)
        if !category.isLight, let s = signals {
            var constrainedReason: PolicyReason?
            if s.pressure == .warning {
                constrainedReason = PolicyReason(.memoryPressureWarning)
            } else if let rate = s.swapOutBytesPerSecond, rate >= c.swapOutWarnBytesPerSecond {
                constrainedReason = PolicyReason(.swapActivityHigh, ["rate_bps": String(Int64(rate)),
                                                                     "limit_bps": String(Int64(c.swapOutWarnBytesPerSecond))])
            } else if state.nowMilliseconds - state.startedMilliseconds < c.startupWarmupMilliseconds {
                constrainedReason = PolicyReason(.startupWarmup, ["remaining_ms": String(
                    c.startupWarmupMilliseconds - (state.nowMilliseconds - state.startedMilliseconds))])
            } else if constrained {
                let since = state.nowMilliseconds - (state.lastConstrainedMilliseconds ?? state.nowMilliseconds)
                constrainedReason = PolicyReason(.constrainedHysteresis, ["remaining_ms": String(
                    max(c.constrainedExitHoldMilliseconds - since, 0))])
            }
            if let r = constrainedReason {
                if heavy {
                    gates.append(Gate(decision: .wait, reason: r))
                } else if c.warnDeviceWork == .requestUserApproval {
                    gates.append(Gate(decision: .requestUserApproval, reason: r))
                } else {
                    gates.append(Gate(decision: .wait, reason: r))
                }
                if category.requiresDeviceLease, optimizationProviderAvailable {
                    notes.append(PolicyReason(.optimizationOpportunity, ["provider": "simslim", "action": "describe_only"],
                                              blocking: false))
                }
            }
        } else if category.isLight, let s = signals, s.pressure == .warning {
            notes.append(PolicyReason(.memoryPressureWarning, blocking: false))
        }

        // 9. Pacing for heavy work: cooldown after a heavy admission (pressure readings lag the ramp),
        //    then CPU saturation (secondary signal).
        if heavy {
            // The cooldown waits for what the last build takes; `beside` has measured that.
            if !beside, let last = state.lastHeavyAdmissionMilliseconds,
               state.nowMilliseconds - last < c.heavyAdmissionCooldownMilliseconds {
                let remaining = c.heavyAdmissionCooldownMilliseconds - (state.nowMilliseconds - last)
                block(.defer, .heavyAdmissionCooldown, ["remaining_ms": String(remaining)], retry: remaining)
            }
            if let s = signals {
                if let cpu = s.cpuBusyPercent {
                    if cpu >= c.cpuBusyDeferPercent {
                        block(.defer, .cpuSaturated, ["busy_percent": String(Int(cpu.rounded())),
                                                      "limit_percent": String(Int(c.cpuBusyDeferPercent))],
                              retry: c.defaultRetryAfterMilliseconds)
                    }
                } else {
                    notes.append(PolicyReason(.cpuUnknown, blocking: false))
                }
            }
        }

        let observationAge = observation.ageMilliseconds
        // A DENY gate dominates: a request that can never be admitted as submitted is not queued.
        if let index = gates.firstIndex(where: { $0.decision == .deny }) ?? (gates.isEmpty ? nil : 0) {
            let first = gates[index]
            var rest = gates
            rest.remove(at: index)
            let reasons = [first.reason] + rest.map(\.reason) + notes
            let retry = first.decision == .defer ? (first.retryAfter ?? c.defaultRetryAfterMilliseconds) : nil
            return PolicyEvaluation(decision: first.decision, reasons: reasons, retryAfterMilliseconds: retry,
                                    signals: signals ?? observation.signals, observationAgeMilliseconds: observationAge,
                                    constrained: constrained)
        }
        // 10. Reuse an already leased, authorized managed device instead of booting another one.
        if category.requiresDeviceLease, case .active(let device) = request.lease {
            return PolicyEvaluation(decision: .reuse, reasons: [PolicyReason(.deviceReused, ["device_id": device],
                                                                             blocking: false)] + notes,
                                    signals: signals, observationAgeMilliseconds: observationAge, constrained: constrained)
        }
        // 11. Allow.
        return PolicyEvaluation(decision: .allow, reasons: [PolicyReason(.admitted, blocking: false)] + notes,
                                signals: signals, observationAgeMilliseconds: observationAge, constrained: constrained)
    }

    /// Hysteresis (`resource-policy.md` §6, conservative simplification): the host is constrained
    /// while signals are missing or non-normal, during the start-up warm-up, and until
    /// `constrainedExitHoldMilliseconds` have passed since the last non-normal observation.
    public static func isConstrained(signals: HostSignals?, state: PolicyEngineState,
                                     configuration c: PolicyConfiguration) -> Bool {
        guard let s = signals, s.pressure == .normal else { return true }
        if let rate = s.swapOutBytesPerSecond, rate >= c.swapOutWarnBytesPerSecond { return true }
        if state.nowMilliseconds - state.startedMilliseconds < c.startupWarmupMilliseconds { return true }
        if let last = state.lastConstrainedMilliseconds, state.nowMilliseconds - last < c.constrainedExitHoldMilliseconds {
            return true
        }
        return false
    }

    /// Whether an observation counts as non-normal for the hysteresis memory.
    public static func isNonNormal(_ signals: HostSignals?, configuration c: PolicyConfiguration) -> Bool {
        guard let s = signals, s.pressure == .normal else { return true }
        if let rate = s.swapOutBytesPerSecond, rate >= c.swapOutWarnBytesPerSecond { return true }
        return false
    }
}
