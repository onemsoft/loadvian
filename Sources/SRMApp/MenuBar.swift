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
            condition
            advice
            Divider()
            coordination
            Divider()
            footer
        }
        .padding(DS.Space.m)
        .frame(width: 344)
        .background(DS.Palette.canvas)
        .onAppear { model.setPanelOpen(true) }
        .onDisappear { model.setPanelOpen(false) }
    }

    /// Navigates in the main window and closes the panel.
    private func open(_ d: Destination) {
        dismiss()
        model.show(d)
    }

    // MARK: Condition

    /// The same condition the Overview leads with, then memory as layers and the vital signs.
    private var condition: some View {
        let freshness = model.hostFreshness
        let r = freshness == .unavailable ? nil : model.reading
        let pressure = ReasonText.pressure(r?.pressure)
        let disk = model.volume.flatMap { $0.importantUsageBytes ?? $0.availableBytes }
        return VStack(alignment: .leading, spacing: DS.Space.m) {
            HStack(spacing: DS.Space.s) {
                BrandSymbol(size: 18)
                Text(SRMIdentity.productName).font(DS.Font.label)
                Spacer(minLength: DS.Space.xs)
                ProvenanceBadge(freshness: freshness)
            }
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                Image(systemName: MenuBarPresentation.status(model.menuBarLevel).symbol)
                    .foregroundStyle(MenuBarPresentation.status(model.menuBarLevel).color)
                    .accessibilityLabel(MenuBarPresentation.levelText(model.menuBarLevel))
                Text(L("overview.condition.\(model.hostCondition.rawValue)")).font(.system(size: 16, weight: .bold).width(.expanded))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let m = r?.memory {
                VStack(alignment: .leading, spacing: DS.Space.xs + 2) {
                    CapacityBar(segments: [
                        .init(id: "wired", label: L("mem.wired"), value: Double(m.wiredBytes), color: DS.Palette.seriesWired),
                        .init(id: "app", label: L("mem.app"), value: Double(m.appBytes), color: DS.Palette.seriesApp),
                        .init(id: "compressed", label: L("mem.compressed"), value: Double(m.compressedBytes), color: DS.Palette.seriesCompressed),
                    ], total: Double(m.physicalBytes), height: 12, showsLegend: false) { Fmt.bytes(UInt64($0)) }
                    Text(L("overview.memory.of", Fmt.bytes(m.usedBytes), Fmt.bytes(m.physicalBytes))).font(DS.Font.caption).foregroundStyle(.secondary)
                }
            }
            Grid(alignment: .topLeading, horizontalSpacing: DS.Space.l, verticalSpacing: DS.Space.m) {
                GridRow {
                    metric(L("metric.pressure"), pressure.1, nil, pressure.0)
                    metric(L("metric.cpu"), Fmt.percent(r?.cpuBusyPercent), r?.loadAverage1m.map { L("menubar.load", Fmt.number($0)) }, .neutral)
                }
                GridRow {
                    metric(L("menubar.swap"), Fmt.bytes(r?.swapUsedBytes), swapActivity(r), .neutral)
                    metric(L("menubar.disk"), Fmt.bytes(disk), L("menubar.disk.available"), diskLevel(disk))
                }
            }
        }
        .padding(DS.Space.l)
        .midnight(DS.Radius.card)
    }

    private func metric(_ title: String, _ value: String, _ detail: String?, _ level: StatusLevel) -> some View {
        Stat(title: title, value: value, detail: detail, level: level).frame(maxWidth: .infinity, alignment: .leading)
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
        VStack(alignment: .leading, spacing: DS.Space.xs) {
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

    // MARK: Footer

    private var footer: some View {
        VStack(spacing: DS.Space.s) {
            HStack(spacing: DS.Space.s) {
                Button { open(.overview) } label: { Text(L("menubar.open")).frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent)
                shortcut(.simulators)
                shortcut(.storage)
                shortcut(.aiWorkspace)
            }
            .controlSize(.large)
            HStack {
                Button(L("nav.settings")) { open(.settings) }
                Button(L("action.refresh")) { model.refreshNow() }
                Spacer()
                Button(L("menubar.quit")) { NSApp.terminate(nil) }.keyboardShortcut("q", modifiers: .command)
            }
            .buttonStyle(.borderless)
            .font(DS.Font.body)
        }
    }

    private func shortcut(_ d: Destination) -> some View {
        Button { open(d) } label: { Image(systemName: d.symbol) }.help(L(d.titleKey)).accessibilityLabel(L(d.titleKey))
    }
}

private struct SectionCaption: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(DS.Font.label).foregroundStyle(.secondary)
    }
}

private struct PanelRow: View {
    let symbol: String
    let title: String
    let value: String
    let level: StatusLevel
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Space.s) {
                Image(systemName: symbol).frame(width: 18).foregroundStyle(.secondary)
                Text(title).font(DS.Font.body).lineLimit(1)
                Spacer()
                if level != .neutral { StatusDot(level: level, size: 6) }
                Text(value).font(DS.Font.body.weight(.semibold)).monospacedDigit()
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, DS.Space.s).padding(.vertical, 5)
            .background(hovered ? DS.Palette.surfaceSunken : .clear, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -DS.Space.s)
        .onHover { hovered = $0 }
        .accessibilityElement(children: .combine)
    }
}
