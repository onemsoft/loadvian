import AppKit
import Charts
import SRMAppCore
import SRMCLI
import SRMCore
import StorageKit
import SwiftUI

// M8-E (D-191): one AI Workspace destination with six sub-views. Read-only presentation of the M8-B/C/D
// engines: no deletion control exists anywhere on this page; nothing is selectable for cleanup.

struct AIWorkspaceView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Page(title: L("nav.aiWorkspace"), subtitle: L("ai.subtitle")) {
            if model.isDemo {
                NoticeView(level: .info, title: L("ai.demo.title"), message: L("ai.demo.message"), symbol: "theatermasks")
            } else {
                AIScanBar()
                Picker(L("ai.tabs"), selection: $model.aiTab) {
                    ForEach(AIWorkspaceTab.allCases) { Text(L($0.titleKey)).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel(L("ai.tabs"))
                switch model.aiTab {
                case .overview: AIOverviewSection()
                case .providers: AIProvidersSection()
                case .growth: AIGrowthSection()
                case .projects: AIProjectsSection()
                case .cleanup: AICleanupSection()
                case .compatibility: AICompatibilitySection()
                }
            }
        }
        // Discovery only (no traversal); the scan itself is always a user action.
        .onAppear { model.discoverAIProviders() }
    }
}

// MARK: - Text helpers

@MainActor
enum AIText {
    /// Localized evidence/reason code; an unknown code stays visible as its technical identifier.
    static func code(_ c: String) -> String {
        let key = "ai.code.\(c)"
        let v = L(key)
        return v == key ? c : v
    }

    /// Localized compatibility evidence (D-199); an unmapped description stays visible verbatim.
    static func evidence(_ text: String) -> String {
        let e = AIEvidenceText.make(text)
        let v = e.argument.map { L(e.key, $0) } ?? L(e.key)
        return v == e.key ? text : v
    }

    static func codes(_ cs: [String], limit: Int = 4) -> String {
        cs.prefix(limit).map(code).joined(separator: " · ") + (cs.count > limit ? " · +\(cs.count - limit)" : "")
    }

    static func bytes(_ v: AIByteValue) -> String {
        switch v {
        case .value(let b): Fmt.diskBytes(b)
        case .unavailable: L("ai.value.unavailable")
        }
    }

    static func bytes(_ v: UInt64?) -> String { v.map(Fmt.diskBytes) ?? L("ai.value.unavailable") }

    static func disposition(_ d: AIReviewDisposition) -> String { L("ai.disposition.\(d.rawValue)") }

    static func dispositionLevel(_ d: AIReviewDisposition) -> StatusLevel {
        switch d {
        case .protected: .normal
        case .unknown: .unknown
        case .reviewRequired: .warning
        case .verifiedCleanupCandidate: .info
        }
    }

    static func compat(_ s: AICompatibilityStatus) -> String { L("ai.compat.\(s.rawValue)") }

    static func compatLevel(_ s: AICompatibilityStatus) -> StatusLevel {
        switch s {
        case .verified: .normal
        case .partiallyVerified: .info
        case .untestedVersion: .warning
        case .unsupported, .inaccessible: .critical
        case .notInstalled: .neutral
        }
    }

    static func bucket(_ b: ModificationAgeBucket) -> String { L("ai.age.\(b.rawValue)") }
    static func artifactClass(_ c: AIArtifactClass) -> String { L("ai.class.\(c.rawValue)") }
    static func install(_ s: AIInstallStatus) -> String { L("ai.install.\(s.rawValue)") }
    static func attribution(_ s: AIAttributionState) -> String { L("ai.attribution.\(s.rawValue)") }
    static func estimate(_ s: String) -> String { code("estimate_" + s) }
}

// MARK: - Scan bar

private struct AIScanBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card(padding: DS.Space.m) {
            HStack(spacing: DS.Space.m) {
                Button {
                    model.startAIScan()
                } label: {
                    Label(model.aiResult == nil ? L("ai.scan") : L("ai.scan.again"), systemImage: "magnifyingglass")
                }
                .disabled(model.aiPhase.isRunning)
                .help(L("ai.scan.help"))
                providerMenu
                Text(L("ai.scan.threshold", Fmt.count(model.aiThresholdDays))).font(DS.Font.caption).foregroundStyle(.secondary)
                    .lineLimit(1).fixedSize()
                if model.aiPhase == .scanning {
                    ProgressView().controlSize(.small)
                    // Indeterminate progress with real processed-entry counts; no invented percentage.
                    Text(model.aiProgress.map { L("ai.scan.progress", Fmt.count($0.entries)) } ?? L("ai.phase.scanning"))
                        .font(DS.Font.caption).foregroundStyle(.secondary).monospacedDigit()
                    Button(L("sim.measure.cancel")) { model.cancelAIScan() }.controlSize(.small)
                } else {
                    StatusPill(level: level, text: phaseTitle, showsSymbol: false)
                }
                Spacer(minLength: 0)
            }
            // Second line, so the bar fits the minimum window width (M8-F.1).
            if let r = model.aiResult, model.aiPhase != .scanning {
                Text(L("ai.scan.last", Fmt.dateTime(r.completedAt))).font(DS.Font.caption).foregroundStyle(.secondary)
            }
            if let detail = phaseDetail {
                Text(detail).font(DS.Font.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var providerMenu: some View {
        Menu {
            Button(L("ai.filter.allProviders")) { model.aiProviderFilter = [] }
            Divider()
            ForEach(AIProviderFamily.allCases, id: \.self) { f in
                Toggle(f.label, isOn: Binding(get: { model.aiProviderFilter.contains(f) }, set: { on in
                    if on { model.aiProviderFilter.insert(f) } else { model.aiProviderFilter.remove(f) }
                }))
            }
        } label: {
            Text(model.aiProviderFilter.isEmpty ? L("ai.filter.allProviders")
                 : model.aiProviderFilter.sorted().map(\.label).joined(separator: ", "))
        }
        .fixedSize()
        .disabled(model.aiPhase.isRunning)
        .help(L("ai.filter.providers.help"))
    }

    private var level: StatusLevel {
        switch model.aiPhase {
        case .completed: .normal
        case .partial, .cancelled, .busy, .pressureDenied: .warning
        case .permissionDenied, .failed: .critical
        case .idle, .discovering, .scanning: .neutral
        }
    }

    private var denial: AIResourceDenial? {
        guard model.aiPhase == .pressureDenied else { return nil }
        return model.aiProblem.flatMap(AIResourceDenial.classify) ?? .resourcePolicy
    }

    /// Memory pressure, other host thresholds and the resource policy are named separately (D-199).
    private var phaseTitle: String {
        if let denial { return L("ai.phase.pressure_denied.\(denial.rawValue)") }
        return L("ai.phase.\(model.aiPhase.rawValue)")
    }

    private var phaseDetail: String? {
        switch model.aiPhase {
        case .busy:
            model.aiProblem?.context["reason"] == ScanAdmission.Reason.busyOtherProcess.rawValue
                ? L("ai.phase.busy.otherProcess") : L("ai.phase.busy.detail")
        case .pressureDenied: L("ai.phase.pressure_denied.\(denial?.rawValue ?? AIResourceDenial.resourcePolicy.rawValue).detail")
        case .cancelled: L("ai.phase.cancelled.detail")
        case .partial: L("ai.phase.partial.detail")
        case .failed, .permissionDenied: model.aiProblem.map { L("ai.phase.failed.detail", $0.code.rawValue) }
        default: nil
        }
    }
}

// MARK: - Overview

private struct AIOverviewSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let report = model.aiShownReport {
            let s = AIWorkspaceSummary.make(report)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: DS.Space.m, alignment: .top)],
                      alignment: .leading, spacing: DS.Space.m) {
                tile(L("ai.metric.families"), Fmt.count(s.familyCount), L("ai.metric.families.detail"), symbol: "square.stack.3d.up")
                tile(L("ai.metric.variants"), "\(s.installedVariants) / \(s.totalVariants)", L("ai.metric.variants.detail"),
                     symbol: "app.badge")
                tile(L("ai.metric.logical"), scanned(s, s.logical), L("ai.metric.logical.detail"), symbol: "doc")
                tile(L("ai.metric.allocated"), scanned(s, s.allocated), L("ai.metric.allocated.detail"), symbol: "internaldrive")
                tile(L("ai.metric.private"), scanned(s, s.privateBytes), L("ai.metric.private.detail"), symbol: "lock.doc")
                tile(L("ai.metric.protected"), scanned(s, s.protected), L("ai.metric.protected.detail"), level: .normal,
                     symbol: "checkmark.shield")
                tile(L("ai.metric.unknown"), scanned(s, s.unknown), L("ai.metric.unknown.detail"), level: .unknown,
                     symbol: "questionmark.folder")
            }
            if !s.scanned {
                Card {
                    EmptyStateView(symbol: "sparkles.rectangle.stack", title: L("ai.empty.title"), message: L("ai.empty.message"),
                                   actionTitle: model.aiPhase.isRunning ? nil : L("ai.scan"), action: { model.startAIScan() })
                }
            } else {
                StatusCard(report: report, summary: s)
                ProviderStorageCard(report: report)
                if let age = report.totals.age { AgeCard(age: age) }
            }
        } else {
            Card { LoadingStateView(text: L("ai.phase.discovering")) }
        }
    }

    /// Uniform tiles: every tile has a short explanation and the same minimum content height (M8-F.1).
    private func tile(_ title: String, _ value: String, _ detail: String, level: StatusLevel = .neutral,
                      symbol: String) -> some View {
        MetricTile(title: title, value: value, detail: detail, level: level, symbol: symbol,
                   minContentHeight: 104, detailLineLimit: 3)
    }

    private func scanned(_ s: AIWorkspaceSummary, _ v: AIByteValue) -> String {
        s.scanned ? AIText.bytes(v) : L("ai.value.notScanned")
    }
}

private struct StatusCard: View {
    let report: AIStorageReport
    let summary: AIWorkspaceSummary

    var body: some View {
        Card {
            CardHeader(title: L("ai.status.title"), symbol: "checklist") {
                StatusPill(level: summary.completeness.status == .complete ? .normal : .warning,
                           text: L("ai.completeness.\(summary.completeness.status.rawValue)"), showsSymbol: false)
            }
            KeyValueRow(key: L("ai.status.scannedAt"), value: Fmt.dateTime(report.generatedAt))
            KeyValueRow(key: L("ai.status.entries"), value: Fmt.count(report.scan.entries))
            KeyValueRow(key: L("ai.status.duration"), value: Fmt.duration(seconds: report.scan.durationSeconds))
            if !summary.completeness.reasons.isEmpty {
                KeyValueRow(key: L("ai.status.reasons"), value: AIText.codes(summary.completeness.reasons, limit: 6))
            }
            KeyValueRow(key: L("ai.status.cleanup"), value: AIText.estimate(summary.cleanupEvaluation))
            KeyValueRow(key: L("ai.status.sharedRoots"), value: Fmt.count(summary.sharedRoots))
            DisclosureGroup(L("ai.status.limitations")) {
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    Text(L("ai.limit.allocated")).font(DS.Font.caption)
                    Text(L("ai.limit.protected")).font(DS.Font.caption)
                    Text(L("ai.limit.unavailable")).font(DS.Font.caption)
                    Text(L("ai.limit.shared")).font(DS.Font.caption)
                    ForEach(report.uncertainty.prefix(8), id: \.self) { u in
                        Text("• " + AIText.code(u)).font(DS.Font.caption).foregroundStyle(.secondary)
                    }
                }
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .font(DS.Font.body)
        }
    }
}

private struct ProviderStorageCard: View {
    let report: AIStorageReport

    var body: some View {
        let rows = AIWorkspaceSummary.byFamily(report)
        Card {
            CardHeader(L("ai.byProvider.title"), symbol: "chart.bar")
            let measured = rows.compactMap { r in r.allocated.bytes.map { (r.family, $0) } }
            if !measured.isEmpty {
                Chart(measured, id: \.0) { f, b in
                    BarMark(x: .value(L("ai.metric.allocated"), Double(b)), y: .value("provider", f.label))
                        .foregroundStyle(DS.Palette.seriesApp)
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 3)) { v in
                        AxisGridLine().foregroundStyle(DS.Palette.stroke.opacity(0.5))
                        AxisValueLabel { if let d = v.as(Double.self) { Text(Fmt.diskBytes(UInt64(max(0, d)))).font(DS.Font.caption) } }
                    }
                }
                .frame(height: CGFloat(40 + 28 * measured.count))
                .transaction { $0.animation = nil }
                .accessibilityLabel(L("ai.byProvider.title"))
            }
            ForEach(rows, id: \.family) { r in
                KeyValueRow(key: r.family.label, value: AIText.bytes(r.allocated))
            }
            Text(L("ai.byProvider.note")).font(DS.Font.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct AgeCard: View {
    let age: AIAgeDistribution

    var body: some View {
        Card {
            CardHeader(title: L("ai.age.title"), symbol: "calendar") {
                if !age.complete { StatusPill(level: .warning, text: L("ai.completeness.partial"), showsSymbol: false) }
            }
            Chart(age.buckets, id: \.bucket) { b in
                BarMark(x: .value("age", AIText.bucket(b.bucket)), y: .value(L("ai.metric.allocated"), Double(b.allocatedBytes)))
                    .foregroundStyle(b.bucket == .unknown ? DS.Palette.unknown : DS.Palette.seriesCached)
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { v in
                    AxisGridLine().foregroundStyle(DS.Palette.stroke.opacity(0.5))
                    AxisValueLabel { if let d = v.as(Double.self) { Text(Fmt.diskBytes(UInt64(max(0, d)))).font(DS.Font.caption) } }
                }
            }
            .frame(height: 150)
            .transaction { $0.animation = nil }
            .accessibilityLabel(L("ai.age.title"))
            HStack(spacing: DS.Space.l) {
                ForEach(age.buckets, id: \.bucket) { b in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(AIText.bucket(b.bucket)).font(DS.Font.label).foregroundStyle(.secondary)
                        Text(Fmt.count(b.files)).font(DS.Font.caption).monospacedDigit()
                    }
                }
            }
            if age.futureDatedFiles > 0 {
                Text(L("ai.age.future", Fmt.count(age.futureDatedFiles))).font(DS.Font.caption).foregroundStyle(DS.Palette.warning)
            }
            Text(L("ai.age.note", Fmt.dateTime(age.reference))).font(DS.Font.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Providers

private struct AIProvidersSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let report = model.aiShownReport {
            ForEach(report.providers, id: \.discovery.variant) { p in
                ProviderCard(provider: p, report: report)
            }
            Text(L("ai.providers.note")).font(DS.Font.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Card { LoadingStateView(text: L("ai.phase.discovering")) }
        }
    }
}

private struct ProviderCard: View {
    let provider: AIProviderReport
    let report: AIStorageReport
    @State private var expanded = false

    var body: some View {
        let d = provider.discovery
        let roots = report.roots.filter { $0.owners.contains(d.variant) }
        let categories = report.categories.filter { $0.owners.contains(d.variant) }
        Card {
            CardHeader(title: d.variant.label, symbol: "app.dashed") {
                StatusPill(level: d.status == .notInstalled ? .neutral : .normal, text: AIText.install(d.status), showsSymbol: false)
            }
            KeyValueRow(key: L("ai.provider.family"), value: d.family.label)
            KeyValueRow(key: L("ai.provider.version"),
                        value: d.installations.compactMap(\.version).joined(separator: ", ").nonEmpty ?? L("ai.value.unknown"))
            let runtimes = d.installations.flatMap(\.embeddedRuntimeVersions)
            if !runtimes.isEmpty { KeyValueRow(key: L("ai.provider.runtimes"), value: runtimes.joined(separator: ", ")) }
            KeyValueRow(key: L("ai.provider.versionEvidence"),
                        value: d.installations.map(\.versionSource).joined(separator: ", ").nonEmpty ?? L("ai.value.none"))
            KeyValueRow(key: L("ai.provider.validated"), value: provider.compatibility.validationDate ?? L("ai.value.never"))
            KeyValueRow(key: L("ai.provider.configuration"), value: AIText.code("config_" + provider.assumedConfiguration))
            Text(L("ai.provider.configuration.note")).font(DS.Font.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    SectionLabel(text: L("ai.provider.roots"))
                    ForEach(roots, id: \.id) { r in
                        HStack(alignment: .firstTextBaseline) {
                            Text(AIPrivacy.displayLocation(r.location)).font(DS.Font.mono).lineLimit(1).truncationMode(.middle)
                            if r.shared {
                                StatusPill(level: .info, text: L("ai.root.shared"), showsSymbol: false)
                                    .help(L("ai.root.shared.help", r.owners.map(\.label).joined(separator: ", ")))
                            }
                            if r.duplicateOf != nil || !r.nestedIn.isEmpty {
                                StatusPill(level: .neutral, text: L("ai.root.countedOnce"), showsSymbol: false)
                            }
                            Spacer()
                            Text(r.resolution == .resolved ? AIText.bytes(AIByteValue(r.measurement.allocatedBytes))
                                 : AIText.code("resolution_" + r.resolution.rawValue))
                                .font(DS.Font.caption).foregroundStyle(.secondary)
                        }
                    }
                    if !categories.isEmpty {
                        SectionLabel(text: L("ai.provider.categories"))
                        ForEach(categories, id: \.id) { c in
                            HStack {
                                Text(c.id).font(DS.Font.mono).lineLimit(1)
                                Text(AIText.artifactClass(c.artifactClass)).font(DS.Font.caption).foregroundStyle(.secondary)
                                Spacer()
                                Text(AIText.bytes(AIByteValue(c.measurement.allocatedBytes))).font(DS.Font.caption)
                                StatusPill(level: c.artifactClass == .px ? .unknown : .normal,
                                           text: L(c.artifactClass == .px ? "ai.disposition.unknown" : "ai.disposition.protected"),
                                           showsSymbol: false)
                            }
                        }
                    }
                    if !provider.compatibility.knownLimitations.isEmpty {
                        SectionLabel(text: L("ai.provider.coverage"))
                        ForEach(provider.compatibility.knownLimitations, id: \.self) { l in
                            Text("• " + AIText.evidence(l)).font(DS.Font.caption).foregroundStyle(.secondary).help(l)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text(L("ai.evidenceText.note")).font(DS.Font.caption).foregroundStyle(.tertiary)
                    }
                }
                .padding(.top, DS.Space.xs)
            } label: {
                Text(L("ai.provider.details")).font(DS.Font.body)
            }
        }
    }
}

// MARK: - Growth

private struct HistoryUnavailableNotice: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.aiHistoryAvailability {
        case .service:
            // Explicit service states (not running, older service, store unavailable); nothing is fabricated.
            if let e = model.aiHistoryProblem, let state = e.context[AIHistoryServiceState.contextKey], state != "refused" {
                NoticeView(level: .warning, title: L("ai.history.service.\(state).title"),
                           message: L("ai.history.service.\(state).message"), symbol: "exclamationmark.triangle")
            }
        case .demo:
            LockedFeatureView(title: L("ai.history.unavailable.title"), message: L("ai.demo.message"))
        case .isolatedDevelopment:
            NoticeView(level: .demo, title: L("ai.history.dev.title"), message: L("ai.history.dev.message"), symbol: "flask")
        }
    }
}

private struct AIGrowthSection: View {
    @Environment(AppModel.self) private var model
    @State private var confirmReset = false

    var body: some View {
        HistoryUnavailableNotice()
        if model.aiHistoryAvailability.isAvailable {
            Card(padding: DS.Space.m) {
                HStack(spacing: DS.Space.m) {
                    Button(L("ai.history.save")) { model.saveAISnapshot() }
                        .disabled(model.aiResult == nil || model.aiHistoryBusy || model.aiSaveStatus?.saved == true)
                        .help(L("ai.history.save.help"))
                    Button(L("ai.history.reload")) { model.loadAIHistory() }.disabled(model.aiHistoryBusy)
                    if model.aiHistoryBusy { ProgressView().controlSize(.small) }
                    if let s = model.aiSaveStatus, s.saved {
                        Text(L("ai.history.saved", Fmt.count(s.snapshotIDs.count))).font(DS.Font.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L("ai.history.reset"), role: .destructive) { confirmReset = true }
                        .disabled(model.aiHistoryBusy || (model.aiHistory?.savedMeasurements ?? 0) == 0)
                }
                if let e = model.aiHistoryProblem {
                    Text(L("ai.history.problem", AIText.code(e.code.rawValue))).font(DS.Font.caption).foregroundStyle(DS.Palette.warning)
                }
                Text(L("ai.history.retention")).font(DS.Font.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(L("ai.history.provenance")).font(DS.Font.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .confirmationDialog(L("ai.history.reset.confirm"), isPresented: $confirmReset) {
                Button(L("ai.history.reset.action"), role: .destructive) { model.resetAIHistory() }
            } message: {
                Text(L("ai.history.reset.message", Fmt.count(model.aiHistory?.savedMeasurements)))
            }
            if let h = model.aiHistory {
                HistoryChartCard(history: h)
                ForEach(AIProviderFamily.allCases, id: \.self) { f in
                    GrowthCard(family: f, results: h.growth[f] ?? [])
                }
                if !h.versionEvents.isEmpty { VersionEventsCard(events: h.versionEvents) }
            } else if model.aiHistoryBusy {
                Card { LoadingStateView(text: L("ai.history.loading")) }
            }
        }
        Text(L("ai.growth.caveat")).font(DS.Font.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .onAppear { if model.aiHistory == nil { model.loadAIHistory() } }
    }
}

private struct HistoryChartCard: View {
    let history: AIWorkspaceHistoryState

    var body: some View {
        let points = AIHistoryPoint.points(history.snapshots)
        Card {
            CardHeader(L("ai.history.chart"), symbol: "chart.dots.scatter")
            if points.isEmpty {
                Text(L("ai.history.empty")).font(DS.Font.body).foregroundStyle(.secondary)
            } else {
                // Saved snapshots only, as points: no interpolation, no trend line.
                Chart(points) { p in
                    PointMark(x: .value("t", p.at), y: .value(L("ai.metric.allocated"), Double(p.allocatedBytes)))
                        .foregroundStyle(by: .value("provider", p.family.label))
                        .symbol(by: .value("state", p.complete ? L("ai.completeness.complete") : L("ai.completeness.partial")))
                }
                .chartYAxis {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { v in
                        AxisGridLine().foregroundStyle(DS.Palette.stroke.opacity(0.5))
                        AxisValueLabel { if let d = v.as(Double.self) { Text(Fmt.diskBytes(UInt64(max(0, d)))).font(DS.Font.caption) } }
                    }
                }
                .chartLegend(position: .top, alignment: .leading)
                .frame(height: 170)
                .transaction { $0.animation = nil }
                .accessibilityLabel(L("ai.history.chart"))
            }
            Text(L("ai.history.count", Fmt.count(history.snapshots.values.reduce(0) { $0 + $1.count }), Fmt.dateTime(history.loadedAt)))
                .font(DS.Font.caption).foregroundStyle(.secondary)
        }
    }
}

private struct GrowthCard: View {
    let family: AIProviderFamily
    let results: [AIGrowthResult]

    var body: some View {
        Card {
            CardHeader(family.label, symbol: "arrow.up.right")
            ForEach(Array(results.enumerated()), id: \.offset) { _, r in
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    HStack {
                        Text(r.windowDays.map { L("ai.growth.window", Fmt.count($0)) } ?? L("ai.growth.latest")).font(DS.Font.body.weight(.medium))
                        StatusPill(level: r.status == .comparable ? .normal : .neutral, text: L("ai.growth.\(r.status.rawValue)"),
                                   showsSymbol: false)
                        Spacer()
                        Text(L("ai.growth.dates", Fmt.dateTime(r.baselineAt), Fmt.dateTime(r.currentAt)))
                            .font(DS.Font.caption).foregroundStyle(.secondary)
                    }
                    if !r.reasons.isEmpty {
                        Text(AIText.codes(r.reasons.map { "noncomparable_" + $0.rawValue }, limit: 5))
                            .font(DS.Font.caption).foregroundStyle(.secondary)
                    }
                    if r.status == .comparable {
                        ForEach(r.scopes.prefix(12), id: \.scope) { g in
                            HStack {
                                Text(g.scope).font(DS.Font.mono).lineLimit(1)
                                Spacer()
                                Text(signed(g.allocated.deltaBytes)).font(DS.Font.caption).monospacedDigit()
                                Text(g.allocated.percent.map { String(format: "%+.1f%%", $0) } ?? L("ai.value.notApplicable"))
                                    .font(DS.Font.caption).foregroundStyle(.secondary).frame(width: 70, alignment: .trailing)
                            }
                        }
                    }
                }
                Divider()
            }
        }
    }

    private func signed(_ v: Int64?) -> String {
        guard let v else { return L("ai.value.unavailable") }
        return (v < 0 ? "−" : "+") + Fmt.diskBytes(v.magnitude)
    }
}

private struct VersionEventsCard: View {
    let events: [AIVersionEvent]

    var body: some View {
        Card {
            CardHeader(L("ai.history.events"), symbol: "arrow.triangle.2.circlepath")
            ForEach(Array(events.prefix(20).enumerated()), id: \.offset) { _, e in
                HStack {
                    Text(Fmt.dateTime(e.at)).font(DS.Font.caption).foregroundStyle(.secondary)
                    Text(e.variant?.label ?? e.family.label).font(DS.Font.body)
                    Text(AIText.code("event_" + e.kind.rawValue)).font(DS.Font.caption)
                    Spacer()
                    Text(e.from.joined(separator: ",") + " → " + e.to.joined(separator: ",")).font(DS.Font.mono).lineLimit(1)
                }
            }
            Text(L("ai.history.events.note")).font(DS.Font.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Projects

private struct AIProjectsSection: View {
    @Environment(AppModel.self) private var model
    @State private var name = ""
    @State private var root: String?
    @State private var provider: AIProviderFamily?
    @State private var removing: AIRegisteredProject?

    var body: some View {
        HistoryUnavailableNotice()
        NoticeView(level: .info, title: L("ai.projects.attribution.title"), message: L("ai.projects.attribution.message"))
        if model.aiHistoryAvailability.isAvailable {
            Card {
                CardHeader(L("ai.projects.add"), symbol: "folder.badge.plus")
                TextField(L("ai.projects.name"), text: $name).textFieldStyle(.roundedBorder).frame(maxWidth: 320)
                HStack {
                    Button(L("ai.projects.chooseFolder")) { chooseFolder() }
                    // Explicit local project-management context: the folder name only, never listed or read.
                    Text(root.map { ($0 as NSString).lastPathComponent } ?? L("ai.projects.noFolder"))
                        .font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Picker(L("ai.projects.provider"), selection: $provider) {
                    Text(L("ai.projects.provider.none")).tag(AIProviderFamily?.none)
                    ForEach(AIProviderFamily.allCases, id: \.self) { Text($0.label).tag(AIProviderFamily?.some($0)) }
                }
                .frame(maxWidth: 320)
                Button(L("ai.projects.register")) {
                    if let root { model.registerAIProject(name: name, root: root, provider: provider) }
                    name = ""; root = nil; provider = nil
                }
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || root == nil || model.aiHistoryBusy)
                Text(L("ai.projects.register.note")).font(DS.Font.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Card {
                CardHeader(L("ai.projects.list"), symbol: "list.bullet")
                let projects = model.aiHistory?.projects ?? []
                if projects.isEmpty {
                    Text(L("ai.projects.empty")).font(DS.Font.body).foregroundStyle(.secondary)
                }
                ForEach(projects, id: \.id) { p in
                    let attr = model.aiResult?.report.attribution?.projects.first { $0.projectID == p.id }
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(p.displayName).font(DS.Font.body)
                            Text([p.provider?.label ?? L("ai.projects.provider.none"), L("ai.root.\(p.rootAvailability.rawValue)"),
                                  Fmt.dateTime(p.registeredAt)].joined(separator: " · "))
                                .font(DS.Font.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        StatusPill(level: attr?.state == .probable ? .info : .neutral,
                                   text: AIText.attribution(attr?.state ?? .unattributed), showsSymbol: false)
                            .help(attr?.confidenceLimitation ?? L("ai.projects.attribution.help"))
                        Text(attr.map { Fmt.diskBytes($0.amount.allocatedBytes) } ?? L("ai.value.notScanned"))
                            .font(DS.Font.caption).frame(width: 90, alignment: .trailing)
                        Button(L("ai.projects.remove")) { removing = p }.controlSize(.small)
                    }
                }
                if let a = model.aiResult?.report.attribution {
                    Divider()
                    ForEach(a.families, id: \.family) { f in
                        HStack {
                            Text(f.family.label).font(DS.Font.body)
                            Spacer()
                            ForEach(f.states, id: \.state) { s in
                                Text(AIText.attribution(s.state) + " " + Fmt.diskBytes(s.amount.allocatedBytes))
                                    .font(DS.Font.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .confirmationDialog(L("ai.projects.remove.confirm"), isPresented: Binding(get: { removing != nil },
                                                                                   set: { if !$0 { removing = nil } })) {
                Button(L("ai.projects.remove"), role: .destructive) {
                    if let r = removing { model.unregisterAIProject(r.id) }
                    removing = nil
                }
            } message: {
                Text(L("ai.projects.remove.message"))
            }
            // TD-M8F2C-03 (D-212): opening Projects reloads the authoritative registry from the service once,
            // so a registration made through `loadvian storage ai projects` appears. One request per open; no polling.
            .onAppear { model.loadAIHistory() }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = L("ai.projects.chooseFolder")
        if panel.runModal() == .OK { root = panel.url?.path }
    }
}

// MARK: - Cleanup review

private struct AICleanupSection: View {
    @Environment(AppModel.self) private var model
    @State private var custom = 90

    var body: some View {
        @Bindable var model = model
        let review = model.aiResult?.review
        Card {
            CardHeader(L("ai.cleanup.threshold"), symbol: "calendar.badge.clock")
            HStack(spacing: DS.Space.s) {
                ForEach(AIAgeThreshold.presets, id: \.self) { d in
                    Button(L("ai.cleanup.days", Fmt.count(d))) { model.aiThresholdDays = d }
                        .buttonStyle(.bordered).tint(model.aiThresholdDays == d ? DS.Palette.accent : nil)
                        .disabled(model.aiPhase.isRunning)
                }
                Stepper(value: $custom, in: AIAgeThreshold.range) {
                    Text(L("ai.cleanup.custom", Fmt.count(custom))).font(DS.Font.caption).monospacedDigit()
                }
                .fixedSize()
                Button(L("ai.cleanup.useCustom")) { model.aiThresholdDays = custom }.disabled(model.aiPhase.isRunning)
            }
            switch AIThresholdState.evaluate(selected: model.aiThresholdDays, review: review) {
            case .exact(let days, let ref):
                Text(L("ai.cleanup.exact", Fmt.count(days), Fmt.dateTime(ref))).font(DS.Font.caption).foregroundStyle(.secondary)
            case .rescanRequired(let selected, let scanned):
                HStack {
                    Text(L("ai.cleanup.rescan", Fmt.count(scanned), Fmt.count(selected))).font(DS.Font.caption)
                        .foregroundStyle(DS.Palette.warning)
                    Button(L("ai.cleanup.rescan.action", Fmt.count(selected))) { model.startAIScan() }
                        .disabled(model.aiPhase.isRunning)
                }
            case .notScanned(let selected):
                Text(L("ai.cleanup.notScanned", Fmt.count(selected))).font(DS.Font.caption).foregroundStyle(.secondary)
            case .invalid:
                Text(L("ai.cleanup.invalid")).font(DS.Font.caption).foregroundStyle(DS.Palette.critical)
            }
            Text(L("ai.cleanup.ageNote")).font(DS.Font.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let review, let preview = model.aiResult?.preview {
            ReviewCountsCard(review: review)
            ReviewListCard(review: review)
            PreviewCard(preview: preview, review: review)
        } else {
            Card {
                EmptyStateView(symbol: "checklist", title: L("ai.cleanup.empty.title"), message: L("ai.cleanup.empty.message"),
                               actionTitle: model.aiPhase.isRunning ? nil : L("ai.scan"), action: { model.startAIScan() })
            }
        }
    }
}

private struct ReviewCountsCard: View {
    let review: AICleanupReviewReport

    var body: some View {
        let c = review.counts
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: DS.Space.m)], spacing: DS.Space.m) {
            MetricTile(title: AIText.disposition(.verifiedCleanupCandidate), value: Fmt.count(c.verifiedCandidates), level: .info)
            MetricTile(title: AIText.disposition(.reviewRequired), value: Fmt.count(c.reviewRequired), level: .warning)
            MetricTile(title: AIText.disposition(.protected), value: Fmt.count(c.protected), level: .normal)
            MetricTile(title: AIText.disposition(.unknown), value: Fmt.count(c.unknown), level: .unknown)
        }
        if c.verifiedCandidates == 0 {
            NoticeView(level: .info, title: L("ai.cleanup.noCandidates.title"), message: L("ai.cleanup.noCandidates.message"))
        }
    }
}

private struct ReviewListCard: View {
    @Environment(AppModel.self) private var model
    let review: AICleanupReviewReport

    var body: some View {
        @Bindable var model = model
        let items = model.aiReviewFilter.apply(review.artifacts)
        Card {
            CardHeader(title: L("ai.cleanup.observations"), symbol: "list.bullet.rectangle") {
                Text(L("ai.cleanup.shown", Fmt.count(items.count), Fmt.count(review.artifacts.count)))
                    .font(DS.Font.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: DS.Space.s) {
                filterMenu(L("ai.filter.provider"), AIProviderFamily.allCases, \.families) { $0.label }
                filterMenu(L("ai.filter.disposition"), AIReviewDisposition.allCases, \.dispositions) { AIText.disposition($0) }
                filterMenu(L("ai.filter.class"), AIArtifactClass.allCases, \.classes) { AIText.artifactClass($0) }
                Toggle(L("ai.filter.olderOnly"), isOn: $model.aiReviewFilter.olderOnly).toggleStyle(.checkbox)
                Spacer()
            }
            if review.truncated {
                Text(L("ai.cleanup.truncated", Fmt.count(review.maxObservations))).font(DS.Font.caption).foregroundStyle(DS.Palette.warning)
            }
            // Bounded: the engine caps observations at 512; aggregate scopes only, never per-file rows.
            ForEach(items.prefix(200), id: \.id) { a in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(a.family.label).font(DS.Font.body.weight(.medium))
                        Text(a.categoryID).font(DS.Font.mono).lineLimit(1)
                        Text(AIText.artifactClass(a.artifactClass)).font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Text(AIText.bytes(a.allocatedBytes)).font(DS.Font.caption).monospacedDigit()
                        // Status label only: no checkbox, nothing here is selectable for deletion.
                        StatusPill(level: AIText.dispositionLevel(a.disposition), text: AIText.disposition(a.disposition),
                                   showsSymbol: false)
                    }
                    HStack(spacing: DS.Space.s) {
                        Text(AIPrivacy.displayLocation(a.rootLocation)).font(DS.Font.caption).foregroundStyle(.secondary)
                        if let age = a.age {
                            Text(L("ai.cleanup.older", Fmt.count(age.olderFiles),
                                   Fmt.count(age.olderFiles + age.notOlderFiles + age.uncertainFiles), Fmt.count(age.thresholdDays)))
                                .font(DS.Font.caption).foregroundStyle(.secondary)
                        }
                    }
                    Text(AIText.codes(a.reasons + a.findings, limit: 4)).font(DS.Font.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                Divider()
            }
            if !review.runtimes.isEmpty {
                DisclosureGroup(L("ai.cleanup.runtimes")) {
                    ForEach(Array(review.runtimes.enumerated()), id: \.offset) { _, r in
                        HStack {
                            Text(r.variant.label).font(DS.Font.body)
                            Text(r.version).font(DS.Font.mono)
                            Text(r.modificationAge.map(AIText.bucket) ?? L("ai.value.unknown")).font(DS.Font.caption)
                            Spacer()
                            StatusPill(level: AIText.dispositionLevel(r.disposition), text: AIText.disposition(r.disposition),
                                       showsSymbol: false)
                        }
                        Text(AIText.codes(r.reasons + r.findings)).font(DS.Font.caption).foregroundStyle(.secondary)
                    }
                    Text(L("ai.cleanup.runtimes.note")).font(DS.Font.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            DisclosureGroup(L("ai.cleanup.presence")) {
                ForEach(review.providers, id: \.variant) { p in
                    HStack {
                        Text(p.variant.label).font(DS.Font.body)
                        Text(AIText.code(p.installation)).font(DS.Font.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text(p.dataPresent ? AIText.bytes(p.allocatedBytes) : L("ai.value.none")).font(DS.Font.caption)
                        StatusPill(level: AIText.dispositionLevel(p.disposition), text: AIText.disposition(p.disposition),
                                   showsSymbol: false)
                    }
                    if !p.findings.isEmpty {
                        Text(AIText.codes(p.findings + p.reasons)).font(DS.Font.caption).foregroundStyle(.secondary)
                    }
                }
                Text(L("ai.cleanup.presence.note")).font(DS.Font.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !review.workspaces.isEmpty {
                DisclosureGroup(L("ai.cleanup.workspaces")) {
                    ForEach(Array(review.workspaces.prefix(50).enumerated()), id: \.offset) { _, w in
                        HStack {
                            Text(w.displayName ?? w.family?.label ?? w.kind).font(DS.Font.body)
                            Text(AIText.attribution(w.attribution)).font(DS.Font.caption).foregroundStyle(.secondary)
                            Spacer()
                            Text(Fmt.diskBytes(w.allocatedBytes)).font(DS.Font.caption)
                            StatusPill(level: AIText.dispositionLevel(w.disposition), text: AIText.disposition(w.disposition),
                                       showsSymbol: false)
                        }
                    }
                    Text(L("ai.cleanup.workspaces.note")).font(DS.Font.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func filterMenu<T: Hashable>(_ title: String, _ all: [T], _ path: WritableKeyPath<AIReviewFilter, Set<T>>,
                                         _ label: @escaping (T) -> String) -> some View {
        Menu {
            Button(L("ai.filter.all")) { model.aiReviewFilter[keyPath: path] = [] }
            Divider()
            ForEach(all, id: \.self) { v in
                Toggle(label(v), isOn: Binding(get: { model.aiReviewFilter[keyPath: path].contains(v) }, set: { on in
                    if on { model.aiReviewFilter[keyPath: path].insert(v) } else { model.aiReviewFilter[keyPath: path].remove(v) }
                }))
            }
        } label: {
            Text(model.aiReviewFilter[keyPath: path].isEmpty ? title : title + " (\(model.aiReviewFilter[keyPath: path].count))")
        }
        .fixedSize()
    }
}

private struct PreviewCard: View {
    let preview: AICleanupPlanPreview
    let review: AICleanupReviewReport

    var body: some View {
        let p = AIPreviewPresentation.make(preview, review: review)
        Card {
            CardHeader(title: L("ai.preview.title"), symbol: "doc.text.magnifyingglass") {
                StatusPill(level: .neutral, text: L("ai.preview.notExecutable"), showsSymbol: true)
            }
            KeyValueRow(key: L("ai.preview.evaluation"), value: AIText.estimate(p.evaluationStatus))
            KeyValueRow(key: L("ai.preview.candidates"), value: Fmt.count(p.candidateCount))
            KeyValueRow(key: L("ai.metric.allocated"), value: p.zeroIsNotAFinding ? L("ai.value.notEvaluated") : AIText.bytes(p.allocated))
            KeyValueRow(key: L("ai.metric.logical"), value: p.zeroIsNotAFinding ? L("ai.value.notEvaluated") : AIText.bytes(p.logical))
            KeyValueRow(key: L("ai.preview.exclusions"),
                        value: L("ai.preview.exclusions.value", Fmt.count(preview.exclusions.reviewRequired),
                                 Fmt.count(preview.exclusions.protected), Fmt.count(preview.exclusions.unknown)))
            KeyValueRow(key: L("ai.preview.execution"), value: AIText.code("execution_" + p.executionCapability))
            KeyValueRow(key: L("ai.preview.created"), value: Fmt.dateTime(preview.createdAt))
            KeyValueRow(key: L("ai.preview.expires"), value: Fmt.dateTime(preview.expiresAt))
            if p.zeroIsNotAFinding {
                Text(L("ai.preview.zeroNote")).font(DS.Font.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !preview.measurementUncertainty.isEmpty {
                Text(AIText.codes(preview.measurementUncertainty, limit: 6)).font(DS.Font.caption).foregroundStyle(.secondary)
            }
            Text(L("ai.preview.note")).font(DS.Font.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Compatibility

private struct AICompatibilitySection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let report = model.aiShownReport {
            ForEach(report.providers, id: \.discovery.variant) { p in
                let c = p.compatibility
                Card {
                    CardHeader(title: c.variant.label, symbol: "checkmark.seal") {
                        StatusPill(level: c.versionMatched ? .normal : .warning,
                                   text: c.versionMatched ? L("ai.compat.versionMatched") : L("ai.compat.versionNotMatched"),
                                   showsSymbol: false)
                    }
                    KeyValueRow(key: L("ai.compat.installed"), value: c.installedVersions.joined(separator: ", ").nonEmpty ?? L("ai.value.none"))
                    KeyValueRow(key: L("ai.compat.validated"), value: c.validatedVersions.joined(separator: ", ").nonEmpty ?? L("ai.value.none"))
                    KeyValueRow(key: L("ai.compat.validationDate"), value: c.validationDate ?? L("ai.value.never"))
                    Grid(alignment: .leading, horizontalSpacing: DS.Space.l, verticalSpacing: DS.Space.xs) {
                        ForEach(AICapability.allCases, id: \.self) { cap in
                            let ev = c.capabilities.first { $0.capability == cap }
                            let status = c.status(cap)
                            GridRow {
                                Text(L("ai.capability.\(cap.rawValue)")).font(DS.Font.body)
                                StatusPill(level: AIText.compatLevel(status), text: AIText.compat(status), showsSymbol: false)
                                VStack(alignment: .leading, spacing: 2) {
                                    if let ev {
                                        Text(AIText.evidence(ev.method)).font(DS.Font.caption).foregroundStyle(.secondary)
                                            .help(ev.method)
                                        if let lim = ev.limitation {
                                            Text(L("ai.evidence.limitation", AIText.evidence(lim))).font(DS.Font.caption)
                                                .foregroundStyle(.tertiary).help(lim)
                                        }
                                    } else {
                                        Text("—").font(DS.Font.caption).foregroundStyle(.secondary)
                                    }
                                }
                                .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        GridRow {
                            Text(L("ai.capability.execution")).font(DS.Font.body)
                            StatusPill(level: .neutral, text: L("ai.compat.disabled"), showsSymbol: false)
                            Text(L("ai.compat.execution.note")).font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    if !c.versionMatched && p.discovery.status != .notInstalled {
                        NoticeView(level: .warning, title: L("ai.compat.changed.title"), message: L("ai.compat.changed.message"))
                    }
                }
            }
            Text(L("ai.compat.note")).font(DS.Font.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Card { LoadingStateView(text: L("ai.phase.discovering")) }
        }
    }
}

/// Compact AI storage summary for the Overview page: the last in-memory scan only, with a link.
struct AIOverviewSummaryCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card {
            CardHeader(title: L("ai.summary.title"), symbol: "sparkles.rectangle.stack") {
                Button(L("ai.summary.open")) { model.show(.aiWorkspace) }.controlSize(.small)
            }
            if let r = model.aiResult {
                let s = AIWorkspaceSummary.make(r.report)
                HStack(spacing: DS.Space.xl) {
                    KeyValueRow(key: L("ai.metric.allocated"), value: AIText.bytes(s.allocated))
                    KeyValueRow(key: L("ai.metric.protected"), value: AIText.bytes(s.protected))
                    KeyValueRow(key: L("ai.status.scannedAt"), value: Fmt.relative(r.completedAt))
                }
            } else {
                Text(L("ai.summary.notScanned")).font(DS.Font.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
