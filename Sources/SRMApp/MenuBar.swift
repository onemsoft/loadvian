import AppKit
import SRMAppCore
import SRMCore
import SwiftUI

/// Status item label (M4-C). Reads only the menu bar fields the model assigns when they change,
/// so the status item redraws rarely; one template symbol, no animation.
struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        // A plain Image (plus an optional Text) is what the status item renders reliably; an image
        // interpolated into a Text is dropped by the status item.
        HStack(spacing: 3) {
            // The Loadvian glyph in every state, with a shape badge for Warning, Critical and
            // Unavailable (M5-B, D-119); SF Symbols only if the bundled resource is missing.
            if let glyph = BrandImage.menuBarGlyph(model.menuBarLevel) {
                Image(nsImage: glyph)
            } else {
                Image(systemName: MenuBarPresentation.symbol(model.menuBarLevel))
            }
            if let value { Text(value).monospacedDigit() }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("menubar.accessibility", MenuBarPresentation.levelText(model.menuBarLevel)))
        .onAppear {
            // The label exists for the whole life of the status item: the right place to hand the
            // window opener to the model (notifications and the panel navigate through it).
            model.openMainWindow = { openWindow(id: "main") }
        }
    }

    private var value: String? {
        switch model.preferences.menuBarDisplay {
        case .icon: nil
        case .memory: model.menuBarMemoryPercent.map { Fmt.percent(Double($0)) } ?? Fmt.dash
        case .cpu: model.menuBarCPUPercent.map { Fmt.percent(Double($0)) } ?? Fmt.dash
        case .pressure: MenuBarPresentation.pressureShort(model.menuBarPressure)
        }
    }
}

@MainActor
enum MenuBarPresentation {
    static func symbol(_ l: MenuBarLevel) -> String {
        switch l {
        case .normal: "gauge.with.dots.needle.33percent"
        case .warning: "gauge.with.dots.needle.67percent"
        case .critical: "exclamationmark.triangle.fill"
        case .unavailable: "gauge.with.dots.needle.0percent"
        }
    }

    static func status(_ l: MenuBarLevel) -> StatusLevel {
        switch l {
        case .normal: .normal
        case .warning: .warning
        case .critical: .critical
        case .unavailable: .unknown
        }
    }

    static func levelText(_ l: MenuBarLevel) -> String { L("menubar.level.\(l.rawValue)") }

    static func pressureShort(_ p: MemoryPressureState?) -> String {
        switch p {
        case .normal?: L("menubar.pressure.short.normal")
        case .warning?: L("menubar.pressure.short.warning")
        case .critical?: L("menubar.pressure.short.critical")
        case .unknown?, nil: Fmt.dash
        }
    }
}

/// The menu bar panel: a compact, read-only summary plus navigation. It offers no mutation
/// (no approve, start, stop or cleanup shortcuts); every action opens the main window instead.
struct MenuBarPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            header
            resources
            Divider()
            coordination
            Divider()
            advice
            Divider()
            navigation
            Divider()
            footer
        }
        .padding(DS.Space.m)
        .frame(width: 330)
        .onAppear { model.setPanelOpen(true) }
        .onDisappear { model.setPanelOpen(false) }
    }

    /// Navigates in the main window and closes the panel.
    private func open(_ d: Destination) {
        dismiss()
        model.show(d)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: DS.Space.s) {
            BrandSymbol(size: 18)
            Text(SRMIdentity.productName).font(DS.Font.sectionTitle).lineLimit(1)
            Spacer(minLength: DS.Space.xs)
            StatusPill(level: MenuBarPresentation.status(model.menuBarLevel),
                       text: MenuBarPresentation.levelText(model.menuBarLevel))
        }
    }

    // MARK: Resources

    private var resources: some View {
        let freshness = model.hostFreshness
        let r = freshness == .unavailable ? nil : model.reading
        let pressure = ReasonText.pressure(r?.pressure)
        let mem = MenuBarStatus.memoryPercent(r)
        let disk = model.volume.flatMap { $0.importantUsageBytes ?? $0.availableBytes }
        return VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack {
                SectionCaption(L("menubar.section.resources"))
                Spacer()
                ProvenanceBadge(freshness: freshness)
            }
            Grid(alignment: .leading, horizontalSpacing: DS.Space.s, verticalSpacing: DS.Space.s) {
                GridRow {
                    PanelMetric(title: L("metric.pressure"), value: pressure.1, level: pressure.0)
                    PanelMetric(title: L("menubar.ram"), value: Fmt.percent(mem),
                                detail: r?.memory.map { L("menubar.ofTotal", Fmt.bytes($0.usedBytes), Fmt.bytes($0.physicalBytes)) })
                }
                GridRow {
                    PanelMetric(title: L("metric.cpu"), value: Fmt.percent(r?.cpuBusyPercent),
                                detail: r?.loadAverage1m.map { L("menubar.load", Fmt.number($0)) })
                    PanelMetric(title: L("menubar.swap"), value: Fmt.bytes(r?.swapUsedBytes),
                                detail: swapActivity(r))
                }
                GridRow {
                    PanelMetric(title: L("menubar.disk"), value: Fmt.bytes(disk), detail: L("menubar.disk.available"),
                                level: diskLevel(disk))
                    Color.clear.frame(height: 0)
                }
            }
        }
    }

    private func swapActivity(_ r: HostReading?) -> String {
        guard let r else { return Fmt.dash }
        guard r.swapInBytesPerSecond != nil || r.swapOutBytesPerSecond != nil else { return L("metric.needsTwoSamples") }
        return L("menubar.swap.activity", Fmt.rate(r.swapInBytesPerSecond), Fmt.rate(r.swapOutBytesPerSecond))
    }

    private func diskLevel(_ avail: Int64?) -> StatusLevel {
        guard let avail else { return .neutral }
        let min = (model.policy?.configuration ?? .standard).minFreeDiskBytes
        return avail < min ? .warning : .neutral
    }

    // MARK: Coordination

    private var coordination: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(spacing: DS.Space.s) {
                SectionCaption(L("menubar.section.coordination"))
                Spacer()
                if model.isDemo { StatusPill(level: .demo, text: L("menubar.demo"), showsSymbol: false) }
                StatusDot(level: ConnectionPresentation.level(model.connection))
                Text(ConnectionPresentation.short(model.connection)).font(DS.Font.label).foregroundStyle(.secondary)
            }
            if let s = model.coordinationSummary {
                if let p = model.policy {
                    PanelRow(symbol: "checklist", title: L("menubar.policy"),
                             value: p.constrained ? L("menubar.policy.constrained") : L("policy.health.\(p.health.rawValue)"),
                             level: p.constrained || p.health != .normal ? .warning : .normal) { open(.policies) }
                }
                PanelRow(symbol: "hammer", title: L("menubar.activeWorkloads"), value: Fmt.count(s.activeWorkloads),
                         level: .neutral) { open(.workloads) }
                PanelRow(symbol: "hourglass", title: L("menubar.waitingWorkloads"), value: Fmt.count(s.waitingWorkloads),
                         level: (s.waitingWorkloads ?? 0) > 0 ? .warning : .neutral) { open(.queue) }
                PanelRow(symbol: "lock.iphone", title: L("menubar.activeLeases"), value: Fmt.count(s.activeLeases),
                         level: .neutral) { open(.sessions) }
                PanelRow(symbol: "hand.raised", title: L("menubar.pendingApprovals"), value: Fmt.count(s.pendingApprovals),
                         level: (s.pendingApprovals ?? 0) > 0 ? .warning : .neutral) { open(.production) }
                if let quarantined = s.quarantinedDevices, quarantined > 0 {
                    PanelRow(symbol: "exclamationmark.shield", title: L("menubar.quarantined"),
                             value: Fmt.count(quarantined), level: .critical) { open(.simulators) }
                }
                if let p = model.production, p.namespaceKind == .default {
                    Text(p.activation.enabled ? L("menubar.production.active") : L("menubar.production.inactive"))
                        .font(DS.Font.caption).foregroundStyle(.secondary)
                }
            } else {
                // Not running, incompatible and unreachable are different problems with different answers (M12).
                VStack(alignment: .leading, spacing: 2) {
                    Text(ConnectionPresentation.title(model.connection)).font(DS.Font.body)
                    Text(ConnectionPresentation.panelHint(model.connection)).font(DS.Font.caption).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
        }
    }

    // MARK: Recommendations

    /// The first recommendation of the same report the Recommendations page shows; opens that page.
    @ViewBuilder
    private var advice: some View {
        if let report = model.advice {
            let top = report.recommendations.first
            PanelRow(symbol: "lightbulb", title: top.map { AdviceText.title($0.rule) } ?? L("advice.state.\(report.state.rawValue).title"),
                     value: report.recommendations.isEmpty ? "" : Fmt.count(report.recommendations.count),
                     level: top.map { AdviceText.level($0.priority) } ?? AdviceText.level(report.state)) { open(.recommendations) }
        } else {
            PanelRow(symbol: "lightbulb", title: L("nav.recommendations"), value: Fmt.dash, level: .neutral) { open(.recommendations) }
        }
    }

    // MARK: Navigation and footer

    private var navigation: some View {
        Grid(horizontalSpacing: DS.Space.s, verticalSpacing: DS.Space.s) {
            GridRow {
                NavButton(symbol: "gauge.with.dots.needle.33percent", title: L("menubar.open.dashboard")) { open(.overview) }
                NavButton(symbol: "hammer", title: L("nav.workloads")) { open(.workloads) }
            }
            GridRow {
                NavButton(symbol: Destination.simulators.symbol, title: L("nav.simulators")) { open(.simulators) }
                NavButton(symbol: Destination.storage.symbol, title: L("nav.storage")) { open(.storage) }
            }
            GridRow {
                NavButton(symbol: "checkmark.shield", title: L("menubar.open.approvals")) { open(.production) }
                NavButton(symbol: "puzzlepiece.extension", title: L("nav.integrations")) { open(.integrations) }
            }
        }
    }

    private var footer: some View {
        HStack {
            Button { open(.settings) } label: { Label(L("nav.settings"), systemImage: "gearshape") }
            Button { model.refreshNow() } label: { Label(L("action.refresh"), systemImage: "arrow.clockwise") }
            Spacer()
            Button(L("menubar.quit")) { NSApp.terminate(nil) }
                .keyboardShortcut("q", modifiers: .command)
        }
        .buttonStyle(.borderless)
        .font(DS.Font.body)
    }
}

private struct SectionCaption: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased()).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
    }
}

private struct PanelMetric: View {
    let title: String
    let value: String
    var detail: String?
    var level: StatusLevel = .neutral

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: DS.Space.xs) {
                Text(title).font(DS.Font.label).foregroundStyle(.secondary).lineLimit(1)
                if level != .neutral { StatusDot(level: level, size: 6) }
            }
            Text(value).font(DS.Font.metricSmall).lineLimit(1).minimumScaleFactor(0.7)
                .foregroundStyle(level == .critical ? level.color : .primary)
            if let detail {
                Text(detail).font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DS.Space.s)
        .background(DS.Palette.surface, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

private struct PanelRow: View {
    let symbol: String
    let title: String
    let value: String
    let level: StatusLevel
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Space.s) {
                Image(systemName: symbol).frame(width: 16).foregroundStyle(.secondary)
                Text(title).font(DS.Font.body)
                Spacer()
                if level != .neutral { StatusDot(level: level, size: 6) }
                Text(value).font(DS.Font.body.weight(.semibold)).monospacedDigit()
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}

private struct NavButton: View {
    let symbol: String
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(DS.Font.body).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }
}
