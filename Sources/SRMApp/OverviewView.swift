import AdvisorKit
import IPCKit
import LeaseKit
import PolicyKit
import SRMAppCore
import SRMCore
import StorageKit
import SwiftUI

/// Overview (M13): how this Mac is doing, what to do next, and what runs right now. Built only from values the app already
/// holds; nothing here samples anything new, and unknown stays "—", never 0.
struct OverviewView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.xl) {
                if let m = model.launchMessage { LaunchNotice(message: m) }
                ConditionHero()
                NextSteps()
                RightNow()
                ThisMac()
            }
            .padding(.horizontal, DS.Space.xl)
            .padding(.top, DS.Space.s)
            .padding(.bottom, DS.Space.xl)
            .frame(maxWidth: 1180)
            .frame(maxWidth: .infinity)
        }
        .background(DS.Palette.canvas)
    }
}

// MARK: - Condition

/// The one Midnight panel of the app: the condition in words, memory as layers under their ceiling, and the vital signs.
/// Memory pressure leads: free or used memory alone is not a health measure.
private struct ConditionHero: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            HStack(alignment: .top, spacing: DS.Space.xl) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    HStack(spacing: DS.Space.s) {
                        StatusPill(level: MenuBarPresentation.status(model.menuBarLevel), text: MenuBarPresentation.levelText(model.menuBarLevel))
                        ProvenanceBadge(freshness: model.hostFreshness, source: L("source.local"))
                    }
                    Text(L("overview.condition.\(model.hostCondition.rawValue)")).font(DS.Font.hero)
                        .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                    Text(L("overview.condition.\(model.hostCondition.rawValue).detail")).font(DS.Font.body)
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .frame(width: 270, alignment: .leading)
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(L("resources.memory")).font(DS.Font.sectionTitle)
                        Spacer()
                        if let m = model.reading?.memory {
                            Text(L("overview.memory.of", Fmt.bytes(m.usedBytes), Fmt.bytes(m.physicalBytes)))
                                .font(DS.Font.body).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    StrataChart(history: model.history.elements, ceiling: Double(model.reading?.memory?.physicalBytes ?? 0), height: 176)
                    FlowLegend(items: legend)
                }
            }
            Rectangle().fill(DS.Palette.stroke).frame(height: 1)
            VitalStrip()
        }
        .padding(DS.Space.xl)
        .midnight()
    }

    private var legend: [(Color, String)] {
        let m = model.reading?.memory
        return [(DS.Palette.seriesCompressed, "\(L("mem.compressed")) \(Fmt.bytes(m?.compressedBytes))"),
                (DS.Palette.seriesApp, "\(L("mem.app")) \(Fmt.bytes(m?.appBytes))"),
                (DS.Palette.seriesWired, "\(L("mem.wired")) \(Fmt.bytes(m?.wiredBytes))")]
    }
}

/// Live vital signs with their recent course. Also used at the top of Resources.
struct VitalStrip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let r = model.reading, h = model.history.elements
        let pressure = ReasonText.pressure(r?.pressure)
        let disk = model.volume.flatMap { $0.importantUsageBytes ?? $0.availableBytes }
        let swapMax = max(thresholds.swapOutWarnBytesPerSecond, h.compactMap(\.swapOutBytesPerSecond).max() ?? 0)
        HStack(alignment: .top, spacing: DS.Space.l) {
            Vital(title: L("metric.pressure"), value: pressure.1, detail: L("metric.pressure.detail"), level: pressure.0,
                  trail: h.map { $0.pressureLevel.map(Double.init) }, domain: 0.6...3)
            divider
            Vital(title: L("metric.cpu"), value: Fmt.percent(r?.cpuBusyPercent),
                  detail: r?.cpuBusyPercent == nil ? L("metric.needsTwoSamples") : L("metric.cpu.detail", Fmt.number(r?.loadAverage1m)),
                  level: cpuLevel(r?.cpuBusyPercent),
                  trail: h.map { p in p.cpuUserPercent.flatMap { u in p.cpuSystemPercent.map { u + $0 } } }, domain: 0...100)
            divider
            Vital(title: L("metric.swapActivity"), value: Fmt.rate(r?.swapOutBytesPerSecond),
                  detail: r?.swapOutBytesPerSecond == nil ? L("metric.needsTwoSamples")
                      : L("overview.swap.detail", Fmt.bytes(r?.swapUsedBytes)),
                  level: swapLevel(r?.swapOutBytesPerSecond), trail: h.map(\.swapOutBytesPerSecond), domain: 0...swapMax)
            divider
            Vital(title: L("metric.disk"), value: Fmt.bytes(disk),
                  detail: model.volume?.totalBytes.map { L("metric.disk.detail", Fmt.bytes($0)) } ?? L("state.unavailable"),
                  level: disk.map { $0 < thresholds.minFreeDiskBytes ? .warning : .normal } ?? .unknown, share: diskShare(disk))
        }
    }

    private var divider: some View { Rectangle().fill(DS.Palette.stroke).frame(width: 1).frame(maxHeight: 78) }
    private var thresholds: PolicyConfiguration { model.policy?.configuration ?? .standard }

    private func diskShare(_ available: Int64?) -> Double? {
        guard let available, let total = model.volume?.totalBytes, total > 0 else { return nil }
        return 1 - Double(available) / Double(total)
    }

    private func cpuLevel(_ v: Double?) -> StatusLevel {
        guard let v else { return .unknown }
        return v >= thresholds.cpuBusyDeferPercent ? .warning : .normal
    }

    private func swapLevel(_ v: Double?) -> StatusLevel {
        guard let v else { return .unknown }
        if v >= thresholds.swapOutCriticalBytesPerSecond { return .critical }
        return v >= thresholds.swapOutWarnBytesPerSecond ? .warning : .normal
    }
}

private struct Vital: View {
    let title: String
    let value: String
    let detail: String
    let level: StatusLevel
    var trail: [Double?]?
    var domain: ClosedRange<Double> = 0...1
    /// Used share, drawn as a level instead of a course.
    var share: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            HStack(spacing: DS.Space.xs) {
                Text(title).font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(1)
                if level != .normal, level != .neutral {
                    Image(systemName: level.symbol).font(.system(size: 9.5)).foregroundStyle(level.color)
                }
            }
            Text(value).font(DS.Font.metricSmall).lineLimit(1).minimumScaleFactor(0.7).rollingNumber(value)
            if let trail {
                Sparkline(values: trail, domain: domain, color: level == .warning || level == .critical ? level.color : DS.Palette.series1)
            } else {
                GeometryReader { geo in
                    Capsule().fill(DS.Palette.surfaceSunken)
                        .overlay(alignment: .leading) {
                            if let share { Capsule().fill(level == .warning ? level.color : DS.Palette.series1).frame(width: geo.size.width * share) }
                        }
                }
                .frame(height: 6).padding(.vertical, 8)
            }
            Text(detail).font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true).truncationMode(.tail).help(detail)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

// MARK: - Next

/// The first recommendations as things to do. The same report as the Recommendations page.
private struct NextSteps: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            HStack(alignment: .firstTextBaseline) {
                Text(L("overview.next")).font(DS.Font.sectionHeadline).accessibilityAddTraits(.isHeader)
                Spacer()
                if let r = model.advice, !r.recommendations.isEmpty {
                    Button(L("advice.showAll", Fmt.count(r.recommendations.count))) { model.show(.recommendations) }.buttonStyle(.borderless)
                }
            }
            VStack(spacing: 0) {
                if let r = model.advice {
                    if r.recommendations.isEmpty || r.state == .insufficient {
                        AdviceStateRow(report: r)
                    }
                    ForEach(Array(r.recommendations.prefix(3).enumerated()), id: \.element.id) { i, item in
                        if i > 0 || r.state == .insufficient { Divider().padding(.leading, 38) }
                        AdviceRow(item: item)
                    }
                } else {
                    LoadingStateView(text: L("advice.state.insufficient.title"))
                }
            }
            .padding(.horizontal, DS.Space.l)
            .padding(.vertical, DS.Space.xs)
            .surface()
        }
        .onAppear { model.refreshAdvice(force: true) }
    }
}

private struct AdviceStateRow: View {
    let report: AdvisorReport

    var body: some View {
        HStack(spacing: DS.Space.m) {
            Image(systemName: AdviceText.level(report.state).symbol).font(.system(size: 17)).foregroundStyle(AdviceText.level(report.state).color)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(L("advice.state.\(report.state.rawValue).title")).font(DS.Font.bodyStrong)
                Text(L("advice.state.\(report.state.rawValue).body")).font(DS.Font.body).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, DS.Space.m)
        .accessibilityElement(children: .combine)
    }
}

private struct AdviceRow: View {
    @Environment(AppModel.self) private var model
    let item: Recommendation

    var body: some View {
        let level = AdviceText.level(item.priority)
        HStack(alignment: .center, spacing: DS.Space.m) {
            Image(systemName: AdviceText.symbol(item.category)).font(.system(size: 14, weight: .medium))
                .foregroundStyle(level == .neutral ? .secondary : level.color).frame(width: 26)
                .accessibilityLabel(L("advice.priority.\(item.priority.rawValue)"))
            VStack(alignment: .leading, spacing: 2) {
                Text(AdviceText.title(item.rule)).font(DS.Font.bodyStrong)
                Text(AdviceText.body(item.rule)).font(DS.Font.body).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: DS.Space.m)
            AdviceActionButton(action: item.action, subjects: item.subjects)
        }
        .padding(.vertical, DS.Space.m)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Right now

private struct RightNow: View {
    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            Text(L("overview.now")).font(DS.Font.sectionHeadline).accessibilityAddTraits(.isHeader)
            HStack(alignment: .top, spacing: DS.Space.l) {
                SimulatorsNow()
                WorkNow()
                StorageNow()
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct NowCard<Content: View>: View {
    let title: String
    let page: Destination
    @ViewBuilder var content: Content
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            HStack {
                Text(title).font(DS.Font.sectionTitle).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { model.show(page) } label: { Image(systemName: "arrow.up.forward").font(.system(size: 11, weight: .semibold)) }
                    .buttonStyle(.borderless).help(L("overview.open", L(page.titleKey))).accessibilityLabel(L("overview.open", L(page.titleKey)))
            }
            content
            Spacer(minLength: 0)
        }
        .padding(DS.Space.l)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .surface()
    }
}

private struct SimulatorsNow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NowCard(title: L("nav.simulators"), page: .simulators) {
            if let inv = model.simulators {
                let running = model.simulatorRows.filter(\.isRunning)
                Stat(title: L("overview.sim.running"), value: Fmt.count(running.count), detail: L("overview.sim.installed", Fmt.count(inv.devices.count)),
                     large: true)
                if running.isEmpty {
                    Text(L("overview.sim.none")).font(DS.Font.caption).foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 0) {
                        ForEach(running.prefix(3)) { row in
                            LinkRow(title: row.name, detail: row.lease.map { L("overview.sim.leased", $0.project) } ?? row.runtimeName) {
                                model.simulatorToShow = row.udid.uppercased()
                                model.show(.simulators)
                            } leading: { DeviceGlyph(row: row, size: 26) } trailing: { EmptyView() }
                        }
                    }
                }
            } else if model.simulatorsLoading {
                LoadingStateView(text: L("state.loading"))
            } else {
                Unavailable(text: L("overview.sim.unavailable"))
            }
        }
    }
}

private struct WorkNow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NowCard(title: L("overview.work"), page: .workloads) {
            if model.connection.isConnected, let f = model.coordinationFacts {
                HStack(alignment: .top, spacing: DS.Space.xl) {
                    Stat(title: L("overview.work.running"), value: Fmt.count(f.activeWorkloads), large: true)
                    Stat(title: L("workloads.waiting"), value: Fmt.count(f.queuedWorkloads), level: (f.queuedWorkloads ?? 0) > 0 ? .warning : .neutral,
                         large: true)
                }
                let open = (model.workloads?.workloads ?? []).filter { !$0.state.isTerminal }
                if open.isEmpty {
                    Text(L("overview.work.none")).font(DS.Font.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(spacing: 0) {
                        ForEach(open.prefix(3), id: \.id) { w in
                            LinkRow(title: w.projectId, detail: WorkText.line(w)) { model.show(w.state == .queued ? .queue : .workloads) } leading: {
                                Image(systemName: WorkText.symbol(w.category)).font(.system(size: 13)).foregroundStyle(.secondary).frame(width: 26)
                            } trailing: { StatusDot(level: ReasonText.stateLevel(w.state), size: 7) }
                        }
                    }
                }
                if (f.pendingApprovals ?? 0) > 0 {
                    Button { model.show(.production) } label: {
                        Label(L("overview.work.approvals", Fmt.count(f.pendingApprovals)), systemImage: "hand.raised.fill").font(DS.Font.body)
                    }
                    .buttonStyle(.borderless)
                }
            } else {
                ServiceState()
            }
        }
    }
}

/// Connection state in words, with the one step that helps. Starting is offered only when no service runs (M12).
struct ServiceState: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(spacing: DS.Space.s) {
                StatusDot(level: ConnectionPresentation.level(model.connection))
                Text(ConnectionPresentation.short(model.connection)).font(DS.Font.bodyStrong)
            }
            Text(model.connection.canStartService ? L("overview.service.off") : ConnectionPresentation.panelHint(model.connection))
                .font(DS.Font.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if model.connection.canStartService {
                Button(L("daemon.start")) { model.startDaemon() }.disabled(model.startingDaemon)
            }
        }
    }
}

private struct StorageNow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NowCard(title: L("nav.storage"), page: .storage) {
            if let inv = model.shownDeveloperStorage {
                let d = StorageDashboard.make(inv, review: nil)
                Stat(title: L(d.distributionScope.isPartial ? "overview.storage.partial" : "overview.storage.measured"),
                     value: d.measuredBytes.map { Fmt.diskBytes($0) } ?? L("storage.notMeasured"),
                     detail: L("storage.scan.last", Fmt.relative(inv.collectedAt.wallClock)), large: true)
                let groups = d.measuredGroups
                CapacityBar(segments: groups.map { .init(id: $0.group.rawValue, label: StorageText.group($0.group), value: Double($0.allocatedBytes ?? 0),
                                                         color: StorageText.color($0.group)) },
                            total: Double(d.measuredBytes ?? 0), height: 10, showsLegend: false) { Fmt.diskBytes(UInt64($0)) }
                FlowLegend(items: groups.prefix(3).map { (StorageText.color($0.group), StorageText.group($0.group)) })
            } else {
                Unavailable(text: L("overview.storage.none"))
                Button(L("overview.storage.scan")) { model.show(.storage) }
            }
            if !model.isDemo, let r = model.aiShownReport, let ai = AIWorkspaceSummary.make(r).allocated.bytes {
                Divider()
                LinkRow(title: L("nav.aiWorkspace"), detail: L("overview.ai.size", Fmt.diskBytes(ai))) {
                    model.show(.aiWorkspace)
                } leading: { Image(systemName: Destination.aiWorkspace.symbol).foregroundStyle(.secondary).frame(width: 26) } trailing: { EmptyView() }
            }
        }
    }
}

struct Unavailable: View {
    let text: String
    var body: some View {
        Text(text).font(DS.Font.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - This Mac

private struct ThisMac: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let env = model.environment {
            Flow(spacing: DS.Space.l) {
                Text(L("overview.hardware")).font(DS.Font.label)
                item(Fmt.measured(env.modelIdentifier) { $0 } + " · " + Fmt.measured(env.architecture) { $0 })
                item(Fmt.measured(env.physicalMemoryBytes) { Fmt.bytes($0) })
                item(cores(env.cpu))
                item("macOS \(Fmt.measured(env.osProductVersion) { $0 }) (\(Fmt.measured(env.osBuildVersion) { $0 }))")
                if env.runningTranslated.value == true { StatusPill(level: .warning, text: L("hw.translated")) }
            }
            .padding(.horizontal, DS.Space.xs)
        }
    }

    private func item(_ s: String) -> some View { Text(s).font(DS.Font.caption).foregroundStyle(.secondary).textSelection(.enabled) }

    private func cores(_ c: CPUConfiguration) -> String {
        let total = Fmt.measured(c.logicalCores) { String($0) }
        guard let p = c.performanceCores.value, let e = c.efficiencyCores.value else { return L("overview.cores", total) }
        return L("hw.cores.split", total, String(p), String(e))
    }
}
