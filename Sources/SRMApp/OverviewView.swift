import IPCKit
import LeaseKit
import PolicyKit
import SRMAppCore
import SRMCore
import SwiftUI

struct OverviewView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Page(title: L("nav.overview"), subtitle: L("overview.subtitle")) {
            if let m = model.launchMessage { LaunchNotice(message: m) }
            ConditionCard()
            MetricGrid()
            HStack(alignment: .top, spacing: DS.Space.l) {
                DaemonCard()
                PolicySummaryCard()
            }
            HStack(alignment: .top, spacing: DS.Space.l) {
                SimulatorSummaryCard()
                WorkloadSummaryCard()
            }
            InsightsCard()
            if !model.isDemo { AIOverviewSummaryCard() }
            TrendCard()
            HardwareCard()
        }
    }
}

/// At-a-glance condition (M5-B). Built only from values the app already observes: the menu bar level
/// (pressure, swap-out rate, free disk), the daemon connection, production activation, the simulator
/// inventory and the workload queue. Nothing here samples anything new; unknown stays "—", never 0.
private struct ConditionCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let level = MenuBarPresentation.status(model.menuBarLevel)
        Card {
            HStack(alignment: .center, spacing: DS.Space.l) {
                Image(systemName: headlineSymbol)
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(level.color)
                    .frame(width: 44, height: 44)
                    .background(level.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: DS.Space.xxs) {
                    Text(L("overview.condition.\(model.hostCondition.rawValue)")).font(DS.Font.sectionHeadline)
                    Text(L("overview.condition.\(model.hostCondition.rawValue).detail")).font(DS.Font.body)
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
            }
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: DS.Space.xl) { facts }
                Grid(alignment: .leading, horizontalSpacing: DS.Space.xl, verticalSpacing: DS.Space.m) {
                    GridRow { daemonFact; productionFact }
                    GridRow { simulatorFact; workloadFact }
                }
            }
        }
    }

    @ViewBuilder private var facts: some View {
        daemonFact
        productionFact
        simulatorFact
        workloadFact
        Spacer(minLength: 0)
    }

    private var headlineSymbol: String {
        switch model.hostCondition {
        case .headroom: "checkmark.seal.fill"
        case .policyConstrained: "hourglass"
        case .warning: "exclamationmark.triangle.fill"
        case .critical: "xmark.octagon.fill"
        case .incomplete, .unavailable: "questionmark.circle"
        }
    }

    private var daemonFact: some View {
        ConditionFact(title: L("overview.fact.daemon"), value: ConnectionPresentation.short(model.connection),
                      level: ConnectionPresentation.level(model.connection), symbol: "server.rack")
    }

    private var productionFact: some View {
        let (value, level): (String, StatusLevel) = {
            guard model.connection.isConnected, let p = model.production else { return (Fmt.dash, .unknown) }
            if model.isDemo || p.namespaceKind == .test { return (L("production.testNamespace"), .demo) }
            return p.activation.enabled ? (L("production.active"), .info) : (L("overview.fact.production.off"), .neutral)
        }()
        return ConditionFact(title: L("overview.fact.production"), value: value, level: level, symbol: "checkmark.shield")
    }

    private var simulatorFact: some View {
        let value: String = {
            guard let inv = model.simulators else { return Fmt.dash }
            return L("overview.fact.simulators.value", Fmt.count(inv.devices.filter { $0.state == .booted }.count),
                     Fmt.count(inv.devices.count))
        }()
        return ConditionFact(title: L("overview.fact.simulators"), value: value,
                             level: model.simulators == nil ? .unknown : .neutral, symbol: "iphone")
    }

    private var workloadFact: some View {
        let value: String = {
            guard model.connection.isConnected, let w = model.workloads else { return Fmt.dash }
            return L("overview.fact.workloads.value", Fmt.count(w.workloads.filter { $0.state.holdsReservation }.count),
                     Fmt.count(w.queueLength))
        }()
        return ConditionFact(title: L("overview.fact.workloads"), value: value,
                             level: model.workloads == nil ? .unknown : .neutral, symbol: "hammer")
    }
}

private struct ConditionFact: View {
    let title: String
    let value: String
    let level: StatusLevel
    let symbol: String

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.s) {
            Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 16)
            VStack(alignment: .leading, spacing: DS.Space.xxs) {
                Text(title).font(DS.Font.label).foregroundStyle(.secondary)
                HStack(spacing: DS.Space.xs) {
                    if level != .neutral { StatusDot(level: level, size: 7) }
                    Text(value).font(DS.Font.body.weight(.semibold)).lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct LaunchNotice: View {
    let message: LaunchMessage
    var body: some View {
        let (level, text) = ConnectionPresentation.launch(message)
        NoticeView(level: level, title: text)
    }
}

private struct HardwareCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card {
            CardHeader(title: L("overview.hardware"), symbol: "laptopcomputer") {
                ProvenanceBadge(freshness: model.environment == nil ? .unavailable : .live, source: L("source.sysctl"))
            }
            if let env = model.environment {
                HStack(alignment: .top, spacing: DS.Space.xl) {
                    item(L("hw.model"), Fmt.measured(env.modelIdentifier) { $0 })
                    item(L("hw.arch"), Fmt.measured(env.architecture) { $0 })
                    item(L("hw.memory"), Fmt.measured(env.physicalMemoryBytes) { Fmt.bytes($0) })
                    item(L("hw.cores"), cores(env.cpu))
                    item(L("hw.os"), "\(Fmt.measured(env.osProductVersion) { $0 }) (\(Fmt.measured(env.osBuildVersion) { $0 }))")
                    if env.runningTranslated.value == true { StatusPill(level: .warning, text: L("hw.translated")) }
                }
            } else {
                LoadingStateView(text: L("state.loading"))
            }
        }
    }

    private func cores(_ c: CPUConfiguration) -> String {
        let total = Fmt.measured(c.logicalCores) { String($0) }
        guard let p = c.performanceCores.value, let e = c.efficiencyCores.value else { return total }
        return L("hw.cores.split", total, String(p), String(e))
    }

    private func item(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.xxs) {
            Text(k).font(DS.Font.label).foregroundStyle(.secondary)
            Text(v).font(DS.Font.metricSmall).textSelection(.enabled)
        }
    }
}

/// Live host metrics. Memory pressure leads: free or used RAM alone is not a health measure.
struct MetricGrid: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let r = model.reading
        let (pLevel, pText) = ReasonText.pressure(r?.pressure)
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack {
                SectionLabel(text: L("overview.live"))
                Spacer()
                ProvenanceBadge(freshness: model.hostFreshness, source: L("source.local"))
            }
            Grid(horizontalSpacing: DS.Space.m, verticalSpacing: DS.Space.m) {
                GridRow {
                    MetricTile(title: L("metric.pressure"), value: pText, detail: L("metric.pressure.detail"),
                               level: pLevel, symbol: "gauge.with.dots.needle.50percent")
                    MetricTile(title: L("metric.memoryUsed"),
                               value: Fmt.bytes(r?.memory?.usedBytes),
                               detail: r?.memory.map {
                                   L("metric.memoryUsed.detail", Fmt.bytes($0.physicalBytes), Fmt.bytes($0.compressedBytes))
                               } ?? L("state.unavailable"),
                               symbol: "memorychip")
                    MetricTile(title: L("metric.cpu"), value: Fmt.percent(r?.cpuBusyPercent),
                               detail: r?.cpuBusyPercent == nil ? L("metric.needsTwoSamples")
                                   : L("metric.cpu.detail", Fmt.number(r?.loadAverage1m)),
                               level: cpuLevel(r?.cpuBusyPercent), symbol: "cpu")
                }
                GridRow {
                    MetricTile(title: L("metric.swapUsed"),
                               value: Fmt.bytes(r?.swapUsedBytes),
                               detail: r?.swapTotalBytes.map { L("metric.swapUsed.detail", Fmt.bytes($0)) }
                                   ?? L("state.unavailable"),
                               symbol: "arrow.left.arrow.right")
                    MetricTile(title: L("metric.swapActivity"),
                               value: Fmt.rate(r?.swapOutBytesPerSecond),
                               detail: r?.swapOutBytesPerSecond == nil ? L("metric.needsTwoSamples")
                                   : L("metric.swapActivity.detail", Fmt.rate(r?.swapInBytesPerSecond)),
                               level: swapLevel(r?.swapOutBytesPerSecond), symbol: "arrow.up.arrow.down")
                    MetricTile(title: L("metric.disk"),
                               value: Fmt.bytes(model.volume?.importantUsageBytes ?? model.volume?.availableBytes),
                               detail: model.volume?.totalBytes.map { L("metric.disk.detail", Fmt.bytes($0)) }
                                   ?? L("state.unavailable"),
                               level: diskLevel, symbol: "internaldrive")
                }
            }
        }
    }

    private var thresholds: PolicyConfiguration { model.policy?.configuration ?? .standard }

    private func cpuLevel(_ v: Double?) -> StatusLevel {
        guard let v else { return .unknown }
        return v >= thresholds.cpuBusyDeferPercent ? .warning : .normal
    }

    private func swapLevel(_ v: Double?) -> StatusLevel {
        guard let v else { return .unknown }
        if v >= thresholds.swapOutCriticalBytesPerSecond { return .critical }
        return v >= thresholds.swapOutWarnBytesPerSecond ? .warning : .normal
    }

    private var diskLevel: StatusLevel {
        guard let v = model.volume?.importantUsageBytes ?? model.volume?.availableBytes else { return .unknown }
        return v < thresholds.minFreeDiskBytes ? .warning : .normal
    }
}

struct DaemonCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card {
            CardHeader(title: L("overview.daemon"), symbol: "server.rack") {
                ProvenanceBadge(freshness: model.daemonFreshness)
            }
            HStack(spacing: DS.Space.s) {
                StatusPill(level: ConnectionPresentation.level(model.connection),
                           text: ConnectionPresentation.title(model.connection))
                Spacer()
            }
            if let d = ConnectionPresentation.detail(model.connection) {
                Text(d).font(DS.Font.caption).foregroundStyle(.secondary)
            }
            if let s = model.daemonStatus {
                VStack(spacing: DS.Space.xs) {
                    KeyValueRow(key: L("daemon.namespace"),
                                value: s.namespaceKind == .test ? L("daemon.namespace.test") : L("daemon.namespace.default"))
                    KeyValueRow(key: L("daemon.uptime"), value: Fmt.duration(seconds: s.uptimeSeconds))
                    KeyValueRow(key: L("daemon.sessions"), value: Fmt.count(s.activeSessions))
                }
                // Engineering details stay available, one click away from the primary surface (M5-B, D-119).
                DisclosureGroup(L("overview.technical")) {
                    VStack(spacing: DS.Space.xs) {
                        KeyValueRow(key: L("daemon.version"), value: "\(s.daemonVersion) · \(L("daemon.protocol")) \(s.protocolVersion)")
                        KeyValueRow(key: L("daemon.footprint"), value: Fmt.bytes(s.process.physFootprintBytes))
                        if let launched = model.launchedForTarget {
                            KeyValueRow(key: L("daemon.launchedByApp"), value: "PID \(launched.pid)")
                        }
                    }
                    .padding(.top, DS.Space.xs)
                }
                .font(DS.Font.caption)
            } else if !model.connection.isConnected {
                Text(L("daemon.notRunning.explain")).font(DS.Font.body).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(L("daemon.start")) { model.startDaemon() }
                    .disabled(model.startingDaemon)
            }
        }
    }
}

private struct PolicySummaryCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card {
            CardHeader(title: L("overview.policy"), symbol: "checklist") {
                ProvenanceBadge(freshness: model.policy == nil ? .unavailable : model.daemonFreshness)
            }
            if let p = model.policy {
                let (lvl, txt) = ReasonText.pressure(p.observation.signals?.pressure)
                VStack(spacing: DS.Space.xs) {
                    KeyValueRow(key: L("policy.health"), value: L("policy.health.\(p.health.rawValue)"))
                    KeyValueRow(key: L("policy.observation"), value: L("policy.observation.\(p.observation.status.rawValue)"))
                    HStack {
                        Text(L("policy.pressureSignal")).font(DS.Font.body).foregroundStyle(.secondary)
                        Spacer()
                        StatusPill(level: lvl, text: txt)
                    }
                    KeyValueRow(key: L("policy.constrained"), value: p.constrained ? L("common.yes") : L("common.no"))
                    KeyValueRow(key: L("policy.mutations"),
                                value: p.mutationsEnabled ? L("policy.mutations.testOnly") : L("policy.mutations.disabled"))
                }
            } else {
                Text(model.connection.isConnected ? L("policy.unsupported") : L("policy.needsDaemon"))
                    .font(DS.Font.body).foregroundStyle(.secondary)
            }
        }
    }
}

private struct SimulatorSummaryCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card {
            CardHeader(title: L("overview.simulators"), symbol: "iphone") {
                ProvenanceBadge(freshness: model.simulators == nil ? .unavailable
                    : DataFreshness.evaluate(observedAt: model.simulatorsAt, now: Date(), staleAfterSeconds: 120),
                    source: "simctl")
            }
            if let inv = model.simulators {
                let booted = inv.devices.filter { $0.state == .booted }.count
                // Pool counts come from the daemon: without a connection they are unknown, not zero.
                let managed = model.connection.isConnected ? model.pool?.devices : nil
                HStack(spacing: DS.Space.xl) {
                    stat(L("sim.devices"), inv.devices.count)
                    stat(L("sim.booted"), booted)
                    stat(L("sim.runtimes"), inv.runtimes.count)
                    stat(L("sim.managed"), managed?.count)
                    stat(L("sim.leased"), managed?.filter { $0.effectiveAvailability == .leased }.count)
                    stat(L("sim.quarantined"), managed?.filter { $0.effectiveAvailability == .quarantined }.count)
                }
                Text(model.isDemo ? L("sim.summary.demoNote") : L("sim.summary.note"))
                    .font(DS.Font.caption).foregroundStyle(.secondary)
            } else if model.simulatorsLoading {
                LoadingStateView(text: L("state.loading"))
            } else {
                Text(L("state.unavailable")).font(DS.Font.body).foregroundStyle(.secondary)
            }
        }
    }

    private func stat(_ k: String, _ v: Int?) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.xxs) {
            Text(Fmt.count(v)).font(DS.Font.metricSmall)
            Text(k).font(DS.Font.caption).foregroundStyle(.secondary)
        }
    }
}

private struct WorkloadSummaryCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card {
            CardHeader(title: L("overview.workloads"), symbol: "hammer") {
                ProvenanceBadge(freshness: model.workloads == nil ? .unavailable : model.daemonFreshness)
            }
            if let w = model.workloads {
                let active = w.workloads.filter { $0.state.holdsReservation }.count
                HStack(spacing: DS.Space.xl) {
                    VStack(alignment: .leading) {
                        Text(Fmt.count(active)).font(DS.Font.metricSmall)
                        Text(L("workloads.active")).font(DS.Font.caption).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading) {
                        Text(Fmt.count(w.queueLength)).font(DS.Font.metricSmall)
                        Text(L("workloads.waiting")).font(DS.Font.caption).foregroundStyle(.secondary)
                    }
                }
                Text(model.isDemo ? L("workloads.summary.demoNote") : L("workloads.summary.note"))
                    .font(DS.Font.caption).foregroundStyle(.secondary)
            } else {
                Text(model.connection.isConnected ? L("policy.unsupported") : L("policy.needsDaemon"))
                    .font(DS.Font.body).foregroundStyle(.secondary)
            }
        }
    }
}

struct InsightsCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card {
            CardHeader(title: L("overview.insights"), symbol: "lightbulb") {
                Text(L("insight.adviceOnly")).font(DS.Font.caption).foregroundStyle(.secondary)
            }
            let items = model.insights
            if items.isEmpty {
                Text(L("insight.none")).font(DS.Font.body).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: DS.Space.m) {
                    ForEach(items) { i in
                        let t = ReasonText.insight(i)
                        HStack(alignment: .top, spacing: DS.Space.s) {
                            Image(systemName: StatusLevel(i.severity).symbol)
                                .foregroundStyle(StatusLevel(i.severity).color)
                            VStack(alignment: .leading, spacing: DS.Space.xxs) {
                                Text(t.title).font(DS.Font.body.weight(.semibold))
                                Text(t.body).font(DS.Font.body).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct TrendCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let h = model.history.elements
        HStack(alignment: .top, spacing: DS.Space.l) {
            Card {
                CardHeader(L("overview.trend.pressure"), symbol: "waveform.path.ecg")
                PressureChart(history: h)
            }
            Card {
                CardHeader(L("overview.trend.cpu"), symbol: "cpu")
                TimeSeriesChart(points: h.series([(L("cpu.busy"), { p in
                    guard let u = p.cpuUserPercent, let s = p.cpuSystemPercent else { return nil }
                    return u + s
                })]), colors: [L("cpu.busy"): DS.Palette.seriesUser], yLabel: { Fmt.percent($0) },
                                yDomain: 0...100, height: 70)
            }
        }
    }
}
