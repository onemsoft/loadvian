import Foundation
import HostIntelKit
import ProviderKit
import ResourceKit
import SimulatorKit
import SRMCore

extension SRMCommandLine {
    // MARK: - resources watch

    struct WatchTickData: Encodable {
        let sequence: UInt64
        let collectedAt: MeasurementTimestamp
        let pressure: MemoryPressureReading
        let swap: Measured<SwapUsage>
        let loadAverages: Measured<LoadAverages>
        let rates: HostRates
        let events: [SamplingEvent]
        /// The sampler's own collection time for this tick (overhead).
        let collectionSeconds: Double
        /// Present on attribution ticks only; host measurements above are never mixed with it.
        let attribution: AttributionDigest?
    }

    struct AttributionDigest: Encodable {
        let scanDurationSeconds: Double
        let cpuIntervalSeconds: Double?
        let groups: [GroupSummary]
    }

    struct WatchSummary: Encodable {
        let ticks: Int
        let skippedTicks: Int
        let droppedTicks: Int
        let cancelled: Bool
    }

    static func watch(_ inv: Invocation, _ deps: CLIDependencies) async -> CLIOutput {
        guard let sample = deps.sample else {
            return failure("resources watch", DiagnosticError(code: .measurementUnavailable, message: "host sampling unavailable"), inv, deps)
        }
        let o = inv.options
        let count = o.count ?? (o.duration == nil ? 10 : nil)
        let config = SamplingConfiguration(hostIntervalSeconds: o.interval ?? 5, attributionIntervalSeconds: 10)
        let scanner = o.attribution ? deps.makeScanner?() : nil
        if o.attribution, scanner == nil {
            return failure("resources watch", DiagnosticError(code: .measurementUnavailable, message: "attribution unavailable"), inv, deps)
        }
        let extra: SamplingSession<AttributionDigest?>.ExtraCollect? = scanner.map { s in
            { @Sendable () async -> AttributionDigest? in
                guard case .success(let scan) = await s.scan() else { return nil }
                return AttributionDigest(scanDurationSeconds: scan.scanDurationSeconds,
                                         cpuIntervalSeconds: scan.cpuIntervalSeconds, groups: Array(scan.groups.prefix(8)))
            }
        }
        let session = SamplingSession<AttributionDigest?>(configuration: config, clock: deps.clock, sleeper: deps.sleeper,
                                                          collectHost: sample, collectExtra: extra)
        var ticks = 0
        if !inv.json {
            deps.write("SEQ  PRESSURE  SWAP-IN      SWAP-OUT     PAGE-IN      CPU USR/SYS   DISK R/W                 LOAD1  OVERHEAD\n")
        }
        for await tick in await session.stream(maxTicks: count, maxDurationSeconds: o.duration) {
            ticks += 1
            let data = WatchTickData(sequence: tick.sample.sequence, collectedAt: tick.sample.collectedAt,
                                     pressure: tick.sample.pressure, swap: tick.sample.swap,
                                     loadAverages: tick.sample.loadAverages, rates: tick.rates, events: tick.events,
                                     collectionSeconds: tick.collectionSeconds, attribution: tick.extra ?? nil)
            if inv.json {
                let env = Envelope(command: "resources watch", generatedAt: deps.clock.now().wallClock, ok: true,
                                   data: data, errors: [])
                deps.write(Render.jsonLine(env))
            } else {
                deps.write(Render.watchLine(data))
            }
            if Task.isCancelled { break }
        }
        let skipped = await session.skippedTicks
        let dropped = await session.droppedTicks
        let cancelled = Task.isCancelled
        let summary = WatchSummary(ticks: ticks, skippedTicks: skipped, droppedTicks: dropped, cancelled: cancelled)
        if inv.json {
            let env = Envelope(command: "resources watch summary", generatedAt: deps.clock.now().wallClock,
                               ok: !cancelled, data: summary, errors: [])
            return CLIOutput(exitCode: cancelled ? .cancelled : .success, stdout: Render.jsonLine(env))
        }
        return CLIOutput(exitCode: cancelled ? .cancelled : .success,
                         stdout: "\(ticks) samples, \(skipped) skipped, \(dropped) dropped\(cancelled ? ", cancelled" : "")\n")
    }

    // MARK: - host top

    struct HostTopData: Encodable {
        /// Host-wide measurements (not attributed).
        let host: HostTopHost
        /// Attributed measurements: exclusive application groups.
        let attribution: AttributionScan
    }

    struct HostTopHost: Encodable {
        let pressure: MemoryPressureReading
        let swap: Measured<SwapUsage>
        let physicalBytes: Measured<UInt64>
        let compressorOccupiedBytes: Measured<UInt64>
        let loadAverages: Measured<LoadAverages>?
    }

    /// Two scans `interval` apart so CPU percentages are deltas, not lifetime averages.
    static func twoScans(_ scanner: AttributionScanner, booted: Set<String>, interval: Double,
                         deps: CLIDependencies) async -> Result<AttributionScan, DiagnosticError> {
        guard case .success = await scanner.scan(bootedUDIDs: booted) else {
            return .failure(DiagnosticError(code: .measurementUnavailable, message: "process table unavailable"))
        }
        do {
            try await deps.sleeper.sleep(nanoseconds: UInt64(interval * 1e9))
        } catch {
            return .failure(DiagnosticError(code: .commandCancelled, message: "cancelled"))
        }
        switch await scanner.scan(bootedUDIDs: booted) {
        case .success(let s): return .success(s)
        case .failure(let f):
            return .failure(DiagnosticError(code: .measurementUnavailable, message: "process table unavailable",
                                            context: ["detail": f.detail]))
        }
    }

    static func hostTop(_ inv: Invocation, _ deps: CLIDependencies) async -> CLIOutput {
        guard let scanner = deps.makeScanner?() else {
            return failure("host top", DiagnosticError(code: .measurementUnavailable, message: "attribution unavailable"), inv, deps)
        }
        let snap = deps.snapshot()
        let scan: AttributionScan
        switch await twoScans(scanner, booted: [], interval: inv.options.interval ?? 1, deps: deps) {
        case .success(let s): scan = s
        case .failure(let e): return failure("host top", e, inv, deps)
        }
        let limit = inv.options.limit ?? 15
        var limited = scan
        limited.groups = Array(scan.groups.prefix(limit))
        var errors: [DiagnosticError] = []
        if !snap.memory.pressure.state.isKnown {
            errors.append(DiagnosticError(code: .measurementUnavailable, message: "memory pressure is unknown"))
        }
        let exit: ExitCode = errors.isEmpty ? .success : .partial
        let host = HostTopHost(pressure: snap.memory.pressure, swap: snap.memory.swap, physicalBytes: snap.memory.physicalBytes,
                               compressorOccupiedBytes: snap.memory.compressorOccupiedBytes, loadAverages: snap.loadAverages)
        if inv.json {
            let env = Envelope(command: "host top", generatedAt: deps.clock.now().wallClock, ok: errors.isEmpty,
                               data: HostTopData(host: host, attribution: limited), errors: errors)
            return CLIOutput(exitCode: exit, stdout: Render.json(env), stderr: errors.map(Render.errorLine).joined())
        }
        var out = "HOST (not attributed)\n"
        out += "  Pressure \(snap.memory.pressure.state.label), swap \(Render.bytes(snap.memory.swap.value?.usedBytes)) used"
        out += " of \(Render.bytes(snap.memory.swap.value?.totalBytes)), compressor \(Render.bytes(snap.memory.compressorOccupiedBytes.value))"
        out += ", RAM \(Render.bytes(snap.memory.physicalBytes.value))\n\n"
        out += "APPLICATION GROUPS (exclusive; footprint = sum of phys_footprint; RSS shown separately, non-additive)\n"
        let rows = limited.groups.map { g in
            [g.label + (g.key.map { " [\(Render.shortKey($0))]" } ?? ""), String(g.processCount),
             Render.bytes(g.footprintBytes.value) + (g.footprintUnreadableCount > 0 ? "+" : ""),
             Render.bytes(g.residentBytesNonAdditive.value), Render.percent(g.cpuPercent), g.confidence.rawValue]
        }
        out += Render.table(["GROUP", "PROCS", "FOOTPRINT", "RSS", "CPU", "CONFIDENCE"], rows)
        out += "\n\(scan.processesRead) processes read, \(scan.exitedDuringScan) exited during scan, "
        out += String(format: "scan %.0f ms, CPU over %.1f s. '+' = lower bound (unreadable members).\n",
                      scan.scanDurationSeconds * 1000, scan.cpuIntervalSeconds ?? 0)
        return CLIOutput(exitCode: exit, stdout: out, stderr: errors.map(Render.errorLine).joined())
    }

    // MARK: - devices resources

    struct DevicesResourcesData: Encodable {
        let bootedDeviceCount: Int
        let devices: [SimulatorDeviceAttribution]
        /// Shared CoreSimulator services: never divided among devices.
        let sharedServices: GroupSummary?
        let simulatorApp: GroupSummary?
        let unresolvedRuntimeProcesses: GroupSummary?
        let notes: [String]
    }

    static func devicesResources(_ inv: Invocation, _ deps: CLIDependencies) async -> CLIOutput {
        let inventory: SimulatorInventory
        do throws(DiagnosticError) {
            inventory = try await deps.inventory()
        } catch {
            return failure("devices resources", error, inv, deps)
        }
        guard let scanner = deps.makeScanner?() else {
            return failure("devices resources", DiagnosticError(code: .measurementUnavailable, message: "attribution unavailable"), inv, deps)
        }
        let booted = Set(inventory.devices.filter { $0.state == .booted }.map { $0.udid.uppercased() })
        let scan: AttributionScan
        switch await twoScans(scanner, booted: booted, interval: inv.options.interval ?? 1, deps: deps) {
        case .success(let s): scan = s
        case .failure(let e): return failure("devices resources", e, inv, deps)
        }
        var notes = ["Passive observation only: no simulator is created, booted or shut down.",
                     "Per-device values rely on the launchd_sim argument hypothesis (S-01), not yet live-verified."]
        if booted.isEmpty { notes.append("No booted simulator: per-device attribution cannot be measured.") }
        var errors: [DiagnosticError] = []
        if inventory.isPartial { errors.append(DiagnosticError(code: .partialData, message: "simulator inventory is partial")) }
        if scan.simulatorDevices.contains(where: { $0.status != .matchedPartial }) {
            errors.append(DiagnosticError(code: .partialData, message: "some booted devices could not be attributed"))
        }
        let data = DevicesResourcesData(
            bootedDeviceCount: booted.count, devices: scan.simulatorDevices,
            sharedServices: scan.groups.first { $0.kind == .coreSimulatorServices },
            simulatorApp: scan.groups.first { $0.kind == .simulatorApp },
            unresolvedRuntimeProcesses: scan.groups.first { $0.kind == .simulatorUnresolved }, notes: notes)
        let exit: ExitCode = errors.isEmpty ? .success : .partial
        if inv.json {
            let env = Envelope(command: "devices resources", generatedAt: deps.clock.now().wallClock, ok: errors.isEmpty,
                               data: data, errors: errors)
            return CLIOutput(exitCode: exit, stdout: Render.json(env), stderr: errors.map(Render.errorLine).joined())
        }
        let names = Dictionary(inventory.devices.map { ($0.udid.uppercased(), $0.name) }, uniquingKeysWith: { a, _ in a })
        var out = ""
        if data.devices.isEmpty {
            out += "No booted simulator.\n"
        } else {
            let rows = data.devices.map { d in
                [d.udid, names[d.udid] ?? "?", d.status.rawValue, String(d.processCount), Render.bytes(d.footprintBytes.value),
                 Render.percent(d.cpuPercent)]
            }
            out += Render.table(["UDID", "NAME", "STATUS", "PROCS", "FOOTPRINT", "CPU"], rows)
        }
        func line(_ label: String, _ g: GroupSummary?) -> String {
            guard let g else { return "\(label): none\n" }
            return "\(label): \(g.processCount) processes, \(Render.bytes(g.footprintBytes.value)), CPU \(Render.percent(g.cpuPercent))\n"
        }
        out += line("Shared CoreSimulator services (not divided)", data.sharedServices)
        out += line("Simulator.app", data.simulatorApp)
        if let u = data.unresolvedRuntimeProcesses { out += line("Runtime processes, device unresolved", u) }
        out += notes.map { "note: \($0)\n" }.joined()
        return CLIOutput(exitCode: exit, stdout: out, stderr: errors.map(Render.errorLine).joined())
    }

    // MARK: - providers

    struct ProvidersListData: Encodable {
        let providers: [ProviderStatus]
    }

    static func providersList(_ inv: Invocation, _ deps: CLIDependencies) async -> CLIOutput {
        var statuses: [ProviderStatus] = []
        for p in deps.providers() { statuses.append(await p.status(includeCatalog: false)) }
        if inv.json {
            let env = Envelope(command: "providers list", generatedAt: deps.clock.now().wallClock, ok: true,
                               data: ProvidersListData(providers: statuses), errors: [])
            return CLIOutput(exitCode: .success, stdout: Render.json(env))
        }
        let rows = statuses.map { s in
            [s.providerID, s.availability.rawValue, s.version ?? "-", s.compatibility.rawValue, s.readOnly ? "read-only" : "-"]
        }
        var out = Render.table(["PROVIDER", "AVAILABILITY", "VERSION", "COMPATIBILITY", "MODE"], rows)
        if statuses.isEmpty { out += "No providers configured.\n" }
        out += "Providers are optional. loadvian never installs them.\n"
        return CLIOutput(exitCode: .success, stdout: out)
    }

    struct SimSlimStatusData: Encodable {
        let status: ProviderStatus
        let compatibilityProfiles: [CompatibilityProfile]
    }

    static func simslimStatus(_ inv: Invocation, _ deps: CLIDependencies) async -> CLIOutput {
        guard let provider = deps.providers().first(where: { $0.providerID == "simslim" }) else {
            return failure("providers simslim status",
                           DiagnosticError(code: .providerUnavailable, message: "SimSlim provider not configured"), inv, deps)
        }
        let status = await provider.status(includeCatalog: inv.options.catalog)
        // Absent or incompatible is a valid answer, not a failure of loadvian.
        let exit: ExitCode = status.availability == .error ? .partial : .success
        if inv.json {
            let env = Envelope(command: "providers simslim status", generatedAt: deps.clock.now().wallClock,
                               ok: status.availability == .available,
                               data: SimSlimStatusData(status: status, compatibilityProfiles: CompatibilityProfiles.all),
                               errors: status.errors)
            return CLIOutput(exitCode: exit, stdout: Render.json(env), stderr: status.errors.map(Render.errorLine).joined())
        }
        var out = "SimSlim:        \(status.availability.rawValue)\n"
        out += "Executable:     \(status.executable ?? "-")\n"
        out += "Version:        \(status.version ?? "-") (tested \(status.testedVersionRange): \(status.compatibility.rawValue))\n"
        out += "Mode:           read-only (mutations disabled in Phase 02)\n"
        let enabled = status.capabilities.filter(\.enabled).map(\.operation.rawValue)
        out += "Enabled ops:    \(enabled.isEmpty ? "none" : enabled.joined(separator: ", "))\n"
        if let c = status.categories { out += "Categories:     \(c.map(\.id).joined(separator: ", "))\n" }
        if let f = status.features { out += "Features:       \(f.count)\n" }
        if status.availability == .notInstalled {
            out += "Not installed. Installation requires Product Owner approval (Q-005); loadvian never installs it.\n"
        }
        return CLIOutput(exitCode: exit, stdout: out, stderr: status.errors.map(Render.errorLine).joined())
    }
}

extension Render {
    static func jsonLine<P: Encodable>(_ envelope: Envelope<P>) -> String {
        do {
            let data = try SRMJSON.encoder(pretty: false).encode(envelope)
            return String(decoding: data, as: UTF8.self) + "\n"
        } catch {
            return "{\"ok\":false,\"errors\":[{\"code\":\"internal_error\",\"message\":\"encoding failed\",\"context\":{}}]}\n"
        }
    }

    static func rate(_ m: Measured<Double>) -> String {
        guard let v = m.value else { return "n/a" }
        let n: Int64 = v.isFinite && v >= 0 && v < 9e18 ? Int64(v.rounded()) : Int64.max
        return "\(formatted(n, .memory))/s"
    }

    /// "a/b", or a single "n/a" when both sides are missing.
    static func pair(_ a: String, _ b: String) -> String {
        a == "n/a" && b == "n/a" ? "n/a" : "\(a)/\(b)"
    }

    static func percent(_ m: Measured<Double>) -> String {
        guard let v = m.value else { return "n/a" }
        return String(format: "%.1f%%", v)
    }

    static func shortKey(_ key: String) -> String {
        key.count == 36 ? String(key.prefix(8)) : key
    }

    static func pad(_ s: String, _ n: Int) -> String {
        s.count >= n ? s + " " : s.padding(toLength: n, withPad: " ", startingAt: 0)
    }

    static func watchLine(_ d: SRMCommandLine.WatchTickData) -> String {
        let r = d.rates
        var line = pad(String(d.sequence), 5) + pad(d.pressure.state.label, 10)
        line += pad(rate(r.swapInBytesPerSecond), 13) + pad(rate(r.swapOutBytesPerSecond), 13)
        line += pad(rate(r.pageInBytesPerSecond), 13)
        line += pad(pair(percent(r.cpuUserPercent), percent(r.cpuSystemPercent)), 14)
        line += pad(pair(rate(r.diskReadBytesPerSecond), rate(r.diskWriteBytesPerSecond)), 25)
        line += pad(d.loadAverages.value.map { String(format: "%.2f", $0.oneMinute) } ?? "n/a", 7)
        line += String(format: "%.1f ms", d.collectionSeconds * 1000)
        if let issue = r.intervalIssue { line += "  (\(issue))" }
        for e in d.events {
            switch e {
            case .pressureChanged(let from, let to): line += "  [pressure \(from)->\(to)]"
            case .ticksSkipped(let n): line += "  [skipped \(n)]"
            case .ticksDropped(let n): line += "  [dropped \(n)]"
            case .attributionDeferred: line += "  [attribution deferred]"
            }
        }
        line += "\n"
        if let a = d.attribution {
            for g in a.groups.prefix(5) {
                line += "      \(pad(g.label, 34))\(pad(bytes(g.footprintBytes.value), 10))\(percent(g.cpuPercent)) \(g.confidence.rawValue)\n"
            }
        }
        return line
    }
}
