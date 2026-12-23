import IPCKit
import LeaseKit
import PolicyKit
import SRMAppCore
import SRMCore
import SwiftUI

/// Shows `content` when daemon data exists (live or stale); otherwise an actionable empty state.
struct DaemonGate<Content: View>: View {
    @Environment(AppModel.self) private var model
    var needsCoordination = true
    @ViewBuilder var content: Content

    var body: some View {
        if model.daemonObservedAt == nil {
            if let m = model.launchMessage { LaunchNotice(message: m) }
            Card {
                if model.connection.canStartService {
                    EmptyStateView(symbol: "bolt.horizontal.circle", title: L("gate.noDaemon.title"),
                                   message: L("gate.noDaemon.message"),
                                   actionTitle: model.startingDaemon ? nil : L("daemon.start")) { model.startDaemon() }
                } else {
                    EmptyStateView(symbol: ConnectionPresentation.level(model.connection) == .unknown ? "hourglass" : "exclamationmark.triangle",
                                   title: ConnectionPresentation.title(model.connection),
                                   message: ConnectionPresentation.detail(model.connection) ?? "")
                }
            }
        } else if needsCoordination && !(model.connection.negotiated?.supportsCoordination ?? (model.policy != nil)) {
            Card {
                EmptyStateView(symbol: "clock.badge.exclamationmark", title: L("gate.v3.title"), message: L("gate.v3.message"))
            }
        } else {
            if !model.connection.isConnected {
                NoticeView(level: .warning, title: L("gate.stale.title"), message: ConnectionPresentation.title(model.connection))
            }
            content
        }
    }
}

/// Production coordination is disabled until the user activates it (M4-B, Q-035); the demo
/// namespace explains its own controls.
struct MutationBoundaryNotice: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.isDemo {
            DemoControls()
        } else if model.production?.activation.enabled == true {
            NoticeView(level: .info, title: L("production.active"), message: L("workloads.production.message"),
                       symbol: "checkmark.shield")
        } else {
            LockedFeatureView(title: L("workloads.locked.title"), message: L("workloads.locked.message"))
        }
    }
}

private struct DemoControls: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card {
            CardHeader(title: L("demo.controls"), symbol: StatusLevel.demo.symbol) {
                StatusPill(level: .demo, text: L("provenance.demo"))
            }
            Text(L("demo.controls.message")).font(DS.Font.body).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: DS.Space.m) {
                if model.demoScenarioRunning {
                    Button(L("demo.scenario.stop")) { model.stopScenario() }
                    Text(L("demo.scenario.submitted", Fmt.count(model.demoSubmitted), Fmt.count(DemoScenario.maxSubmissions)))
                        .font(DS.Font.caption).foregroundStyle(.secondary)
                } else {
                    Button(L("demo.scenario.start")) { model.startScenario() }
                        .disabled(!model.connection.isConnected)
                }
                Spacer()
                Picker(L("demo.condition"), selection: Binding(get: { model.demoCondition },
                                                               set: { model.setDemoCondition($0) })) {
                    ForEach(DemoFixtures.Condition.allCases, id: \.self) { c in
                        Text(L("pressure.\(c.rawValue)")).tag(c)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 320)
            }
        }
    }
}

// MARK: - Work

/// Work Loadvian coordinates, in one page with two views: everything, and what waits and why (the queue).
struct WorkView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Page(title: L("nav.work"), subtitle: model.selection == .queue ? L("queue.subtitle") : L("workloads.subtitle")) {
            Picker(L("nav.work"), selection: $model.selection) {
                Text(L("work.scope.all")).tag(Destination.workloads)
                Text(L("nav.queue")).tag(Destination.queue)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
        } content: {
            MutationBoundaryNotice()
            DaemonGate {
                if let p = model.policy { CapacityCard(policy: p) }
                if model.selection == .queue { QueueList() } else { WorkList() }
            }
        }
    }
}

private struct WorkList: View {
    @Environment(AppModel.self) private var model
    @State private var selected: String?

    var body: some View {
        let all = (model.workloads?.workloads ?? []).sorted { $0.createdAt > $1.createdAt }
        Card {
            CardHeader(title: L("workloads.managed")) { ProvenanceBadge(freshness: model.daemonFreshness) }
            if all.isEmpty {
                EmptyStateView(symbol: "tray", title: L("workloads.empty"),
                               message: model.isDemo ? L("workloads.empty.demo") : L("workloads.empty.message"))
            } else {
                WorkloadTable(workloads: all, selection: $selected).quietTable().frame(minHeight: tableHeight(all.count, row: 40, max: 420))
            }
        }
        if let id = selected, let w = all.first(where: { $0.id == id }) { WorkloadDetail(workload: w) }
    }
}

private struct QueueList: View {
    @Environment(AppModel.self) private var model
    @State private var selected: String?

    var body: some View {
        let all = model.workloads?.workloads ?? []
        let queued = all.filter { $0.state == .queued }.sorted { ($0.queuePosition ?? .max) < ($1.queuePosition ?? .max) }
        let reserved = all.filter { $0.state.holdsReservation }
        Card {
            CardHeader(title: L("queue.waiting")) { ProvenanceBadge(freshness: model.daemonFreshness) }
            if queued.isEmpty {
                EmptyStateView(symbol: "checkmark", title: L("queue.empty"), message: L("queue.empty.message"))
            } else {
                WorkloadTable(workloads: queued, selection: $selected).quietTable().frame(minHeight: tableHeight(queued.count, row: 40, max: 360))
            }
        }
        if let id = selected, let w = queued.first(where: { $0.id == id }) { WorkloadDetail(workload: w) }
        Card {
            CardHeader(L("queue.reservations"))
            if reserved.isEmpty {
                Text(L("queue.reservations.empty")).font(DS.Font.body).foregroundStyle(.secondary)
            } else {
                WorkloadTable(workloads: reserved, selection: .constant(nil)).quietTable().frame(minHeight: tableHeight(reserved.count, row: 40, max: 300))
            }
        }
    }
}

/// Height that shows every row of a short table without an inner scroll bar.
func tableHeight(_ rows: Int, row: CGFloat = 28, max limit: CGFloat = 400) -> CGFloat { min(limit, 44 + CGFloat(rows) * row) }

struct WorkloadTable: View {
    let workloads: [WorkloadRecord]
    @Binding var selection: String?

    var body: some View {
        Table(workloads, selection: $selection) {
            TableColumn(L("col.workload")) { w in
                VStack(alignment: .leading, spacing: 0) {
                    Text(w.label ?? w.id).lineLimit(1)
                    Text(w.id).font(DS.Font.mono).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            TableColumn(L("col.category")) { Text(ReasonText.category($0.category)) }.width(min: 100, ideal: 130)
            TableColumn(L("col.project")) { Text($0.projectId).lineLimit(1) }.width(min: 80, ideal: 110)
            TableColumn(L("col.state")) { w in
                StatusPill(level: ReasonText.stateLevel(w.state), text: ReasonText.workloadState(w.state), showsSymbol: false)
            }.width(min: 90, ideal: 100)
            TableColumn(L("col.decision")) { w in
                Text(ReasonText.decision(w.lastEvaluation.decision))
                    .foregroundStyle(ReasonText.decisionLevel(w.lastEvaluation.decision).color)
            }.width(min: 80, ideal: 100)
            TableColumn(L("col.reason")) { w in
                Text(w.endReason.map(ReasonText.policy) ?? w.lastEvaluation.reasons.first.map { ReasonText.policy($0.code) } ?? "—")
                    .lineLimit(2).foregroundStyle(.secondary)
            }
            TableColumn(L("col.position")) { w in Text(w.queuePosition.map { "#\($0)" } ?? "—").monospacedDigit() }.width(60)
            TableColumn(L("col.created")) { Text(Fmt.time($0.createdAt)).monospacedDigit() }.width(min: 70, ideal: 80)
        }
    }
}

struct WorkloadDetail: View {
    let workload: WorkloadRecord

    var body: some View {
        Card {
            CardHeader(title: workload.label ?? workload.id, symbol: "doc.text.magnifyingglass") {
                StatusPill(level: ReasonText.stateLevel(workload.state), text: ReasonText.workloadState(workload.state))
            }
            HStack(alignment: .top, spacing: DS.Space.xl) {
                VStack(spacing: DS.Space.xs) {
                    KeyValueRow(key: L("col.category"), value: ReasonText.category(workload.category))
                    KeyValueRow(key: L("col.project"), value: workload.projectId)
                    KeyValueRow(key: L("workload.buildIdentity"), value: workload.buildIdentity ?? "—", mono: true)
                    KeyValueRow(key: L("workload.device"), value: workload.deviceId ?? "—", mono: true)
                    KeyValueRow(key: L("workload.evaluations"), value: Fmt.count(workload.evaluationCount))
                }
                VStack(spacing: DS.Space.xs) {
                    KeyValueRow(key: L("col.created"), value: Fmt.dateTime(workload.createdAt))
                    KeyValueRow(key: L("workload.admitted"), value: Fmt.dateTime(workload.admittedAt))
                    KeyValueRow(key: L("workload.started"), value: Fmt.dateTime(workload.startedAt))
                    KeyValueRow(key: L("workload.ended"), value: Fmt.dateTime(workload.endedAt))
                    if let e = workload.endReason { KeyValueRow(key: L("workload.endReason"), value: ReasonText.policy(e)) }
                }
            }
            if let e = workload.execution {
                VStack(spacing: DS.Space.xs) {
                    KeyValueRow(key: L("execution.container"), value: e.request.containerPath, mono: true)
                    KeyValueRow(key: L("execution.target"),
                                value: "\(e.request.scheme) · \(e.request.configuration) · \(e.request.action.rawValue)")
                    KeyValueRow(key: L("execution.phase"), value: L("execution.phase.\(e.phase.rawValue)"))
                    KeyValueRow(key: L("execution.pid"), value: e.pid.map { String($0) } ?? "—", mono: true)
                    KeyValueRow(key: L("execution.derivedData"), value: e.derivedDataPath, mono: true)
                    if let r = e.orphanReason { KeyValueRow(key: L("execution.orphanReason"), value: ReasonText.policy(r)) }
                    if let x = e.exitStatus { KeyValueRow(key: L("execution.exitStatus"), value: String(x), mono: true) }
                }
            }
            EvaluationView(evaluation: workload.lastEvaluation)
        }
    }
}

/// An explainable policy decision: deciding reason first, then blockers, then notes.
struct EvaluationView: View {
    let evaluation: PolicyEvaluation

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(spacing: DS.Space.s) {
                SectionLabel(text: L("policy.decision"))
                StatusPill(level: ReasonText.decisionLevel(evaluation.decision), text: ReasonText.decision(evaluation.decision))
                if let retry = evaluation.retryAfterMilliseconds {
                    Text(L("policy.retryAfter", Fmt.milliseconds(retry))).font(DS.Font.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if evaluation.constrained { StatusPill(level: .warning, text: L("policy.constrained"), showsSymbol: false) }
            }
            ForEach(Array(evaluation.reasons.enumerated()), id: \.offset) { _, r in
                HStack(alignment: .top, spacing: DS.Space.s) {
                    Image(systemName: r.blocking ? "hand.raised.fill" : "text.bubble")
                        .foregroundStyle(r.blocking ? DS.Palette.warning : Color.secondary)
                        .frame(width: 14)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(ReasonText.policy(r.code)).font(DS.Font.body)
                        Text(([r.code.rawValue] + r.args.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" })
                            .joined(separator: " · "))
                            .font(DS.Font.mono).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }
            if let s = evaluation.signals { SignalsRow(signals: s, ageMilliseconds: evaluation.observationAgeMilliseconds) }
        }
    }
}

struct SignalsRow: View {
    let signals: HostSignals
    var ageMilliseconds: Int64?

    var body: some View {
        let (lvl, txt) = ReasonText.pressure(signals.pressure)
        HStack(spacing: DS.Space.l) {
            SectionLabel(text: L("policy.signals"))
            StatusPill(level: lvl, text: txt, showsSymbol: false)
            Text("\(L("swap.out")) \(Fmt.rate(signals.swapOutBytesPerSecond))").font(DS.Font.caption)
            Text("\(L("metric.cpu")) \(Fmt.percent(signals.cpuBusyPercent))").font(DS.Font.caption)
            Text("\(L("metric.disk")) \(Fmt.bytes(signals.diskAvailableBytes))").font(DS.Font.caption)
            if let a = ageMilliseconds {
                Text(L("policy.signalsAge", Fmt.milliseconds(a))).font(DS.Font.caption).foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.secondary)
    }
}

/// Reserved slots against the configured limits (hypotheses, S-1506).
private struct CapacityCard: View {
    let policy: PolicyStatusResult

    var body: some View {
        let c = policy.configuration
        let heavy = (policy.reserved[WorkloadCategory.build.rawValue] ?? 0) + (policy.reserved[WorkloadCategory.test.rawValue] ?? 0)
        let total = policy.reserved.values.reduce(0, +)
        Card {
            CardHeader(L("queue.capacity"), help: L("queue.capacity.note"))
            HStack(alignment: .top, spacing: DS.Space.xl) {
                gauge(L("queue.heavySlots"), heavy, c.maxConcurrentHeavyWorkloads)
                gauge(L("queue.allSlots"), total, c.maxConcurrentWorkloads)
                gauge(L("queue.length"), policy.queueLength, policy.limits.maxQueueLength)
            }
        }
    }

    /// Slots as blocks up to eight, a level above that.
    private func gauge(_ title: String, _ value: Int, _ max: Int) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            Text(title).font(DS.Font.caption).foregroundStyle(.secondary)
            Text("\(Fmt.count(value)) / \(Fmt.count(max))").font(DS.Font.metricSmall).rollingNumber(value)
            let full = value >= max
            if max <= 8 {
                HStack(spacing: 3) {
                    ForEach(0..<Swift.max(1, max), id: \.self) { i in
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(i < value ? (full ? DS.Palette.warning : DS.Palette.series1) : DS.Palette.surfaceSunken).frame(height: 10)
                    }
                }
            } else {
                GeometryReader { geo in
                    Capsule().fill(DS.Palette.surfaceSunken).overlay(alignment: .leading) {
                        Capsule().fill(full ? DS.Palette.warning : DS.Palette.series1).frame(width: geo.size.width * CGFloat(min(value, max)) / CGFloat(max))
                    }
                }
                .frame(height: 10)
            }
        }
        .frame(maxWidth: 260, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Policies

struct PoliciesView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Page(title: L("nav.policies"), subtitle: L("policies.subtitle")) {
            DaemonGate {
                if let p = model.policy {
                    PolicyStatusCard(policy: p)
                    DryRunCard()
                    ConfigurationCard(configuration: p.configuration, limits: p.limits)
                }
            }
        }
    }
}

private struct PolicyStatusCard: View {
    @Environment(AppModel.self) private var model
    let policy: PolicyStatusResult

    var body: some View {
        Card {
            CardHeader(title: L("policies.status"), symbol: "checklist") {
                ProvenanceBadge(freshness: model.daemonFreshness)
            }
            HStack(alignment: .top, spacing: DS.Space.xl) {
                VStack(spacing: DS.Space.xs) {
                    KeyValueRow(key: L("policy.health"), value: L("policy.health.\(policy.health.rawValue)"))
                    KeyValueRow(key: L("policy.observation"), value: L("policy.observation.\(policy.observation.status.rawValue)"))
                    KeyValueRow(key: L("policy.constrained"), value: policy.constrained ? L("common.yes") : L("common.no"))
                }
                VStack(spacing: DS.Space.xs) {
                    KeyValueRow(key: L("queue.length"), value: Fmt.count(policy.queueLength))
                    KeyValueRow(key: L("policy.lastHeavy"), value: policy.lastHeavyAdmissionAgoMilliseconds
                        .map { L("policy.ago", Fmt.milliseconds($0)) } ?? "—")
                    KeyValueRow(key: L("policy.mutations"),
                                value: policy.mutationsEnabled ? L("policy.mutations.testOnly") : L("policy.mutations.disabled"))
                }
            }
            if let s = policy.observation.signals {
                SignalsRow(signals: s, ageMilliseconds: policy.observation.ageMilliseconds)
            }
        }
    }
}

/// `policy.evaluate`: a dry run against the current observation and load. Creates nothing.
private struct DryRunCard: View {
    @Environment(AppModel.self) private var model
    @State private var category: WorkloadCategory = .build
    @State private var project = "MyApp"
    @State private var result: PolicyEvaluation?
    @State private var failure: String?
    @State private var running = false

    var body: some View {
        Card {
            CardHeader(title: L("policies.dryRun"), symbol: "testtube.2") {
                StatusPill(level: .info, text: L("policies.dryRun.badge"), showsSymbol: false)
            }
            Text(L("policies.dryRun.message")).font(DS.Font.body).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: DS.Space.m) {
                Picker(L("col.category"), selection: $category) {
                    ForEach(WorkloadCategory.allCases, id: \.self) { Text(ReasonText.category($0)).tag($0) }
                }
                .frame(maxWidth: 280)
                TextField(L("col.project"), text: $project).textFieldStyle(.roundedBorder).frame(maxWidth: 200)
                    .accessibilityLabel(L("col.project"))
                Button(L("policies.dryRun.evaluate")) { run() }
                    .disabled(running || !model.connection.isConnected || !Self.valid(project))
                    .keyboardShortcut(.return, modifiers: .command)
                if running { ProgressView().controlSize(.small) }
            }
            if let failure { NoticeView(level: .critical, title: failure) }
            if let result { EvaluationView(evaluation: result) }
        }
    }

    static func valid(_ p: String) -> Bool {
        !p.isEmpty && p.count <= 64 && p.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._:-".contains($0)) }
    }

    private func run() {
        running = true
        failure = nil
        Task {
            switch await model.evaluate(category: category, project: project) {
            case .success(let r): result = r.evaluation
            case .failure(.protocolError(let b)): failure = ReasonText.lease(b.code)
            case .failure: failure = L("conn.short.unreachable")
            }
            running = false
        }
    }
}

private struct ConfigurationCard: View {
    let configuration: PolicyConfiguration
    let limits: CoordinatorLimits

    var body: some View {
        Card {
            CardHeader(title: L("policies.configuration"), help: L("policies.configuration.note")) {
                StatusPill(level: .warning, text: L("policies.uncalibrated"), showsSymbol: false)
            }
            let c = configuration
            Grid(alignment: .leading, horizontalSpacing: DS.Space.xl, verticalSpacing: DS.Space.xs) {
                row(L("cfg.maxHeavy"), Fmt.count(c.maxConcurrentHeavyWorkloads), L("cfg.maxAll"), Fmt.count(c.maxConcurrentWorkloads))
                row(L("cfg.perProject"), Fmt.count(c.maxHeavyWorkloadsPerProject), L("cfg.perSession"),
                    Fmt.count(c.maxNonTerminalWorkloadsPerSession))
                row(L("cfg.swapWarn"), Fmt.rate(c.swapOutWarnBytesPerSecond), L("cfg.swapCritical"),
                    Fmt.rate(c.swapOutCriticalBytesPerSecond))
                row(L("cfg.diskFloor"), Fmt.bytes(c.minFreeDiskBytes), L("cfg.cpuDefer"), Fmt.percent(c.cpuBusyDeferPercent))
                row(L("cfg.cooldown"), Fmt.milliseconds(c.heavyAdmissionCooldownMilliseconds), L("cfg.hold"),
                    Fmt.milliseconds(c.constrainedExitHoldMilliseconds))
                row(L("cfg.warmup"), Fmt.milliseconds(c.startupWarmupMilliseconds), L("cfg.maxAge"),
                    Fmt.milliseconds(c.maxObservationAgeMilliseconds))
                row(L("cfg.queueMax"), Fmt.count(limits.maxQueueLength), L("cfg.maxWait"), Fmt.milliseconds(limits.maxWaitMilliseconds))
            }
        }
    }

    private func row(_ k1: String, _ v1: String, _ k2: String, _ v2: String) -> some View {
        GridRow {
            Text(k1).font(DS.Font.body).foregroundStyle(.secondary)
            Text(v1).font(DS.Font.body).monospacedDigit()
            Text(k2).font(DS.Font.body).foregroundStyle(.secondary)
            Text(v2).font(DS.Font.body).monospacedDigit()
        }
    }
}

// MARK: - Sessions

struct SessionsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Page(title: L("nav.sessions"), subtitle: L("sessions.subtitle")) {
            DaemonGate(needsCoordination: false) {
                Card {
                    CardHeader(title: L("sessions.title"), symbol: "person.2") {
                        ProvenanceBadge(freshness: model.daemonFreshness)
                    }
                    if model.sessions.isEmpty {
                        EmptyStateView(symbol: "person.2.slash", title: L("sessions.empty"), message: L("sessions.empty.message"))
                    } else {
                        Table(model.sessions) {
                            TableColumn(L("col.label")) { s in
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(s.label ?? "—")
                                    Text(s.id).font(DS.Font.mono).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            TableColumn(L("col.client")) { Text($0.clientKind).font(DS.Font.mono) }.width(min: 80, ideal: 110)
                            TableColumn(L("col.state")) { s in
                                StatusPill(level: s.state == .active ? .normal : .neutral, text: ReasonText.sessionState(s.state),
                                           showsSymbol: false)
                            }.width(min: 90, ideal: 100)
                            TableColumn(L("col.bound")) { Text($0.boundToConnection ? L("common.yes") : L("common.no")) }.width(60)
                            TableColumn(L("col.lastSeen")) { Text(Fmt.time($0.lastSeenAt)).monospacedDigit() }.width(80)
                            TableColumn("PID") { Text($0.peerPID.map(String.init) ?? "—").monospacedDigit() }.width(60)
                        }
                        .quietTable().frame(minHeight: tableHeight(model.sessions.count, row: 38, max: 380))
                    }
                }
                Card {
                    CardHeader(L("sessions.leases"), help: L("sessions.note"))
                    if model.leases.isEmpty {
                        EmptyStateView(symbol: "key", title: L("sessions.leases.empty"), message: L("sessions.leases.empty.message"))
                    } else {
                        Table(model.leases) {
                            TableColumn(L("col.lease")) { Text($0.id).font(DS.Font.mono).lineLimit(1) }
                            TableColumn(L("col.device")) { Text($0.deviceId).font(DS.Font.mono).lineLimit(1) }
                            TableColumn(L("col.project")) { Text($0.project) }.width(min: 80, ideal: 100)
                            TableColumn(L("col.state")) { l in
                                StatusPill(level: l.state == .active ? .info : .neutral,
                                           text: L("lease.state.\(l.state.rawValue)"), showsSymbol: false)
                            }.width(80)
                            TableColumn(L("col.expires")) { Text(Fmt.time($0.expiresAt)).monospacedDigit() }.width(80)
                            TableColumn(L("col.reason")) { Text($0.endReason.map(ReasonText.lease) ?? "—").lineLimit(1) }
                        }
                        .quietTable().frame(minHeight: tableHeight(model.leases.count, max: 320))
                    }
                }
            }
        }
    }
}
