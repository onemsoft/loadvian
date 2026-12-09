import Foundation
import SRMCore

/// Read-only developer harness. It never boots, creates, erases, deletes or shuts down simulators,
/// never builds, never starts a daemon and never runs a command derived from user input.
public enum SRMCommandLine {
    public enum Command: Equatable, Sendable {
        case help
        case version
        case status
        case devicesList
        case runtimesList
        case resourcesSnapshot

        var name: String {
            switch self {
            case .help: "help"
            case .version: "version"
            case .status: "status"
            case .devicesList: "devices list"
            case .runtimesList: "runtimes list"
            case .resourcesSnapshot: "resources snapshot"
            }
        }
    }

    public struct Invocation: Equatable, Sendable {
        public var command: Command
        public var json: Bool
    }

    public static var helpText: String {
        let n = SRMIdentity.cliName
        return """
        \(n) \(SRMIdentity.version) — \(SRMIdentity.productName) developer harness (Phase 01, read-only)

        USAGE:
          \(n) <command> [--json]

        COMMANDS:
          status               Host, Xcode, simulator and memory-pressure summary
          devices list         Simulator devices (from `xcrun simctl list -j`)
          runtimes list        Simulator runtimes
          resources snapshot   Single-shot host resource snapshot (memory, swap, VM counters, CPU, volume)

        OPTIONS:
          --json               Print one JSON document on stdout (errors also go to stderr)
          -h, --help           Show this help
          --version            Show version

        EXIT CODES:
          0 success, 1 partial data, 64 usage, 65 invalid/empty/truncated data,
          69 Xcode/simctl/CoreSimulator unavailable, 70 internal error, 75 timed out, 130 cancelled

        NOTES:
          Development harness only; not installed globally. All commands are read-only.
          `simctl list` may cause launchd to start CoreSimulatorService on demand; it never boots a device.

        """
    }

    public static func parse(_ arguments: [String]) -> Result<Invocation, DiagnosticError> {
        var json = false
        var words: [String] = []
        for a in arguments {
            switch a {
            case "--json": json = true
            case "-h", "--help": return .success(Invocation(command: .help, json: false))
            case "--version": words.append("--version")
            default:
                if a.hasPrefix("-") {
                    return .failure(DiagnosticError(code: .usage, message: "unknown option '\(DiagnosticSanitizer().sanitize(a))'"))
                }
                words.append(a)
            }
        }
        let command: Command
        switch words {
        case []: command = .help
        case ["--version"], ["version"]: command = .version
        case ["help"]: command = .help
        case ["status"]: command = .status
        case ["devices", "list"]: command = .devicesList
        case ["runtimes", "list"]: command = .runtimesList
        case ["resources", "snapshot"]: command = .resourcesSnapshot
        default:
            let shown = DiagnosticSanitizer(maxCharacters: 80).sanitize(words.joined(separator: " "))
            return .failure(DiagnosticError(code: .usage, message: "unknown command '\(shown)'"))
        }
        return .success(Invocation(command: command, json: json))
    }

    public static func run(_ arguments: [String], dependencies: CLIDependencies) async -> CLIOutput {
        let invocation: Invocation
        switch parse(arguments) {
        case .success(let i): invocation = i
        case .failure(let e):
            return CLIOutput(exitCode: .usage, stderr: Render.errorLine(e) + "Run '\(SRMIdentity.cliName) --help' for usage.\n")
        }
        switch invocation.command {
        case .help:
            return CLIOutput(exitCode: .success, stdout: helpText)
        case .version:
            if invocation.json {
                struct V: Encodable { let version: String }
                let env = Envelope(command: "version", generatedAt: dependencies.clock.now().wallClock, ok: true,
                                   data: V(version: SRMIdentity.version), errors: [])
                return CLIOutput(exitCode: .success, stdout: Render.json(env))
            }
            return CLIOutput(exitCode: .success, stdout: "\(SRMIdentity.cliName) \(SRMIdentity.version)\n")
        case .status:
            return await status(invocation, dependencies)
        case .devicesList:
            return await devices(invocation, dependencies)
        case .runtimesList:
            return await runtimes(invocation, dependencies)
        case .resourcesSnapshot:
            return snapshot(invocation, dependencies)
        }
    }

    // MARK: - Commands

    struct SimulatorSummary: Encodable {
        let runtimeCount: Int
        let deviceTypeCount: Int
        let deviceCount: Int
        let devicesByState: [String: Int]
        let isPartial: Bool
        let issueCount: Int
    }

    struct StatusData: Encodable {
        let host: HostEnvironment
        let xcode: XcodeEnvironment
        let simulators: SimulatorSummary?
        let memoryPressure: MemoryPressureReading
        let swap: Measured<SwapUsage>
    }

    static func status(_ inv: Invocation, _ deps: CLIDependencies) async -> CLIOutput {
        let host = deps.host()
        let xcode = await deps.xcode()
        let snap = deps.snapshot()
        var errors: [DiagnosticError] = xcode.issues
        var summary: SimulatorSummary?
        do throws(DiagnosticError) {
            let inventory = try await deps.inventory()
            var byState: [String: Int] = [:]
            for d in inventory.devices { byState[d.state.rawValue, default: 0] += 1 }
            summary = SimulatorSummary(runtimeCount: inventory.runtimes.count, deviceTypeCount: inventory.deviceTypes.count,
                                       deviceCount: inventory.devices.count, devicesByState: byState,
                                       isPartial: inventory.isPartial, issueCount: inventory.issues.count)
            if inventory.isPartial {
                errors.append(DiagnosticError(code: .partialData, message: "simulator inventory is partial"))
            }
        } catch {
            errors.append(error)
        }
        if !snap.memory.pressure.state.isKnown {
            errors.append(DiagnosticError(code: .measurementUnavailable, message: "memory pressure is unknown"))
        }
        let exit: ExitCode = errors.isEmpty ? .success : .partial
        let data = StatusData(host: host, xcode: xcode, simulators: summary,
                              memoryPressure: snap.memory.pressure, swap: snap.memory.swap)
        if inv.json {
            let env = Envelope(command: "status", generatedAt: deps.clock.now().wallClock, ok: errors.isEmpty,
                               data: data, errors: errors)
            return CLIOutput(exitCode: exit, stdout: Render.json(env), stderr: errors.map(Render.errorLine).joined())
        }
        var out = ""
        out += "Host:       \(host.modelIdentifier.value ?? "unknown") \(host.architecture.value ?? "unknown"), "
        out += "macOS \(host.osProductVersion.value ?? "unknown") (\(host.osBuildVersion.value ?? "unknown")), "
        out += "\(Render.bytes(host.physicalMemoryBytes.value)) RAM\n"
        out += "Xcode:      \(xcode.status.rawValue)"
        if let v = xcode.xcodeVersion { out += " \(v)" }
        if let b = xcode.buildVersion { out += " (\(b))" }
        out += "\n"
        if let s = summary {
            let states = s.devicesByState.keys.sorted().map { "\($0)=\(s.devicesByState[$0] ?? 0)" }.joined(separator: ", ")
            out += "Simulators: \(s.deviceCount) devices [\(states)], \(s.runtimeCount) runtimes"
            out += s.isPartial ? " (partial)\n" : "\n"
        } else {
            out += "Simulators: unavailable\n"
        }
        out += "Pressure:   \(snap.memory.pressure.state.label)\n"
        if let sw = snap.memory.swap.value {
            out += "Swap:       \(Render.bytes(sw.usedBytes)) used of \(Render.bytes(sw.totalBytes)) (informational)\n"
        } else {
            out += "Swap:       unknown\n"
        }
        return CLIOutput(exitCode: exit, stdout: out, stderr: errors.map(Render.errorLine).joined())
    }

    struct DevicesData: Encodable {
        let devices: [SimulatorDevice]
        let issues: [InventoryIssue]
        let isPartial: Bool
        let collectedAt: MeasurementTimestamp
    }

    static func devices(_ inv: Invocation, _ deps: CLIDependencies) async -> CLIOutput {
        let inventory: SimulatorInventory
        do throws(DiagnosticError) {
            inventory = try await deps.inventory()
        } catch {
            return failure("devices list", error, inv, deps)
        }
        let errors = inventory.isPartial ? [DiagnosticError(code: .partialData, message: "simulator inventory is partial")] : []
        let exit: ExitCode = errors.isEmpty ? .success : .partial
        if inv.json {
            let data = DevicesData(devices: inventory.devices, issues: inventory.issues,
                                   isPartial: inventory.isPartial, collectedAt: inventory.collectedAt)
            let env = Envelope(command: "devices list", generatedAt: deps.clock.now().wallClock,
                               ok: errors.isEmpty, data: data, errors: errors)
            return CLIOutput(exitCode: exit, stdout: Render.json(env), stderr: errors.map(Render.errorLine).joined())
        }
        let runtimeNames = Dictionary(inventory.runtimes.map { ($0.identifier, $0.name ?? $0.identifier) },
                                      uniquingKeysWith: { a, _ in a })
        let rows = inventory.devices.map { d in
            [d.udid, d.state.rawValue, d.availability.statusString, runtimeNames[d.runtimeIdentifier] ?? d.runtimeIdentifier, d.name]
        }
        var out = Render.table(["UDID", "STATE", "AVAILABILITY", "RUNTIME", "NAME"], rows)
        out += "\(inventory.devices.count) devices"
        if !inventory.issues.isEmpty { out += ", \(inventory.issues.count) issues" }
        out += "\n"
        return CLIOutput(exitCode: exit, stdout: out, stderr: errors.map(Render.errorLine).joined())
    }

    struct RuntimesData: Encodable {
        let runtimes: [SimulatorRuntime]
        let issues: [InventoryIssue]
        let isPartial: Bool
        let collectedAt: MeasurementTimestamp
    }

    static func runtimes(_ inv: Invocation, _ deps: CLIDependencies) async -> CLIOutput {
        let inventory: SimulatorInventory
        do throws(DiagnosticError) {
            inventory = try await deps.inventory()
        } catch {
            return failure("runtimes list", error, inv, deps)
        }
        let errors = inventory.isPartial ? [DiagnosticError(code: .partialData, message: "simulator inventory is partial")] : []
        let exit: ExitCode = errors.isEmpty ? .success : .partial
        if inv.json {
            let data = RuntimesData(runtimes: inventory.runtimes, issues: inventory.issues,
                                    isPartial: inventory.isPartial, collectedAt: inventory.collectedAt)
            let env = Envelope(command: "runtimes list", generatedAt: deps.clock.now().wallClock,
                               ok: errors.isEmpty, data: data, errors: errors)
            return CLIOutput(exitCode: exit, stdout: Render.json(env), stderr: errors.map(Render.errorLine).joined())
        }
        let counts = Dictionary(grouping: inventory.devices, by: \.runtimeIdentifier).mapValues(\.count)
        let rows = inventory.runtimes.map { r in
            [r.name ?? "unknown", r.version ?? "unknown", r.buildVersion ?? "unknown",
             r.availability.statusString, String(counts[r.identifier] ?? 0), r.identifier]
        }
        var out = Render.table(["NAME", "VERSION", "BUILD", "AVAILABILITY", "DEVICES", "IDENTIFIER"], rows)
        out += "\(inventory.runtimes.count) runtimes\n"
        return CLIOutput(exitCode: exit, stdout: out, stderr: errors.map(Render.errorLine).joined())
    }

    static func snapshot(_ inv: Invocation, _ deps: CLIDependencies) -> CLIOutput {
        let snap = deps.snapshot()
        var errors: [DiagnosticError] = []
        if !snap.memory.pressure.state.isKnown {
            errors.append(DiagnosticError(code: .measurementUnavailable, message: "memory pressure is unknown"))
        }
        if snap.memory.swap.validity != .valid {
            errors.append(DiagnosticError(code: .measurementUnavailable, message: "swap usage is unavailable"))
        }
        if snap.memory.vmCounters.validity != .valid {
            errors.append(DiagnosticError(code: .measurementUnavailable, message: "VM counters are unavailable"))
        }
        let exit: ExitCode = errors.isEmpty ? .success : .partial
        if inv.json {
            let env = Envelope(command: "resources snapshot", generatedAt: deps.clock.now().wallClock,
                               ok: errors.isEmpty, data: snap, errors: errors)
            return CLIOutput(exitCode: exit, stdout: Render.json(env), stderr: errors.map(Render.errorLine).joined())
        }
        let m = snap.memory
        var out = ""
        out += "Physical memory:      \(Render.bytes(m.physicalBytes.value))\n"
        out += "Memory pressure:      \(m.pressure.state.label) (raw level \(m.pressure.level.value.map(String.init) ?? "unknown"))\n"
        if let s = m.swap.value {
            out += "Swap (informational): \(Render.bytes(s.usedBytes)) used of \(Render.bytes(s.totalBytes))\n"
        } else {
            out += "Swap (informational): unknown\n"
        }
        out += "Compressor occupied:  \(Render.bytes(m.compressorOccupiedBytes.value)) (derived)\n"
        out += "Wired:                \(Render.bytes(m.wiredBytes.value)) (derived)\n"
        if let c = m.vmCounters.value {
            out += "Cumulative swapouts:  \(c.cumulativeSwapouts) pages since boot\n"
        }
        let cpu = snap.cpu
        out += "CPU cores:            \(cpu.logicalCores.value.map(String.init) ?? "unknown") logical "
        out += "(\(cpu.performanceCores.value.map(String.init) ?? "?")P + \(cpu.efficiencyCores.value.map(String.init) ?? "?")E)\n"
        out += "Volume (\(snap.volume.pathLabel)):          \(Render.bytes(snap.volume.availableBytes.value)) available of "
        out += "\(Render.bytes(snap.volume.totalBytes.value))\n"
        return CLIOutput(exitCode: exit, stdout: out, stderr: errors.map(Render.errorLine).joined())
    }

    static func failure(_ command: String, _ error: DiagnosticError, _ inv: Invocation, _ deps: CLIDependencies) -> CLIOutput {
        let exit = ExitCode.forDiagnostic(error.code)
        if inv.json {
            let env = Envelope<String>(command: command, generatedAt: deps.clock.now().wallClock, ok: false,
                                       data: nil, errors: [error])
            return CLIOutput(exitCode: exit, stdout: Render.json(env), stderr: Render.errorLine(error))
        }
        return CLIOutput(exitCode: exit, stderr: Render.errorLine(error))
    }
}
