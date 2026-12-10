import IPCKit
import LeaseKit
import SRMAppCore
import SRMCore
import SwiftUI

struct SimulatorsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Page(title: L("nav.simulators"), subtitle: L("sim.subtitle")) {
            LockedFeatureView(title: L("sim.locked.title"), message: L("sim.locked.message"))
            if model.isDemo || !(model.pool?.devices.isEmpty ?? true) { ManagedPoolCard() }
            DevicesCard()
            RuntimesCard()
            ProviderCard()
        }
        .onAppear { model.refreshSimulators() }
    }
}

/// Devices the daemon manages (synthetic fixtures only in this release).
private struct ManagedPoolCard: View {
    @Environment(AppModel.self) private var model

    struct Row: Identifiable {
        let id: String
        let name: String
        let pool: String
        let availability: DeviceAvailability
        let reason: LeaseReasonCode
        let lease: String
    }

    var body: some View {
        Card {
            CardHeader(title: L("sim.managedPool"), symbol: "square.grid.3x3") {
                ProvenanceBadge(freshness: model.daemonFreshness)
            }
            let rows = (model.pool?.devices ?? []).map {
                Row(id: $0.device.id, name: $0.device.name, pool: $0.device.pool, availability: $0.effectiveAvailability,
                    reason: $0.effectiveReason, lease: $0.activeLeaseId ?? "—")
            }
            if rows.isEmpty {
                EmptyStateView(symbol: "square.grid.3x3", title: L("sim.managedPool.empty"),
                               message: L("sim.managedPool.empty.message"))
            } else {
                Table(rows) {
                    TableColumn(L("col.name")) { Text($0.name) }
                    TableColumn(L("col.pool")) { Text($0.pool).font(DS.Font.mono) }.width(70)
                    TableColumn(L("col.availability")) {
                        StatusPill(level: ReasonText.availabilityLevel($0.availability),
                                   text: ReasonText.availability($0.availability))
                    }.width(min: 110, ideal: 120)
                    TableColumn(L("col.reason")) { Text(ReasonText.lease($0.reason)).lineLimit(2).help($0.reason.rawValue) }
                    TableColumn(L("col.lease")) { Text($0.lease).font(DS.Font.mono).lineLimit(1) }.width(min: 80, ideal: 120)
                }
                .frame(minHeight: CGFloat(60 + rows.count * 26))
            }
        }
    }
}

private struct DevicesCard: View {
    @Environment(AppModel.self) private var model
    @State private var showUnavailable = false

    struct Row: Identifiable {
        let id: String
        let name: String
        let runtime: String
        let state: String
        let booted: Bool
        let available: Bool
        let management: DeviceAvailability
    }

    var body: some View {
        Card {
            CardHeader(title: L("sim.devices.title"), symbol: "iphone") {
                Toggle(L("sim.showUnavailable"), isOn: $showUnavailable).toggleStyle(.checkbox).controlSize(.small)
                if model.simulatorsLoading { ProgressView().controlSize(.small) }
                ProvenanceBadge(freshness: model.simulators == nil ? .unavailable
                    : DataFreshness.evaluate(observedAt: model.simulatorsAt, now: Date(), staleAfterSeconds: 120),
                    source: "simctl")
                Button { model.refreshSimulators(force: true) } label: { Image(systemName: "arrow.clockwise") }.accessibilityLabel(L("action.refresh"))
                    .buttonStyle(.borderless).help(L("action.refresh"))
            }
            if let e = model.simulatorsError, model.simulators == nil {
                NoticeView(level: .critical, title: L("sim.error"), message: e.code.rawValue)
            } else if let inv = model.simulators {
                let runtimeNames = Dictionary(inv.runtimes.map { ($0.identifier, $0.name ?? $0.identifier) },
                                              uniquingKeysWith: { a, _ in a })
                let rows = inv.devices
                    .filter { showUnavailable || $0.availability == .available }
                    .sorted { ($0.state == .booted ? 0 : 1, $0.name) < ($1.state == .booted ? 0 : 1, $1.name) }
                    .map { d in
                        Row(id: d.udid, name: d.name, runtime: runtimeNames[d.runtimeIdentifier] ?? d.runtimeIdentifier,
                            state: d.state.rawValue, booted: d.state == .booted,
                            available: d.availability == .available,
                            management: model.managedAvailability[d.udid] ?? .unmanaged)
                    }
                if rows.isEmpty {
                    EmptyStateView(symbol: "iphone.slash", title: L("sim.devices.empty"), message: L("sim.devices.empty.message"))
                } else {
                    Table(rows) {
                        TableColumn(L("col.name")) { r in
                            HStack(spacing: DS.Space.xs) {
                                if r.booted { StatusDot(level: .normal, size: 6) }
                                Text(r.name)
                            }
                        }
                        TableColumn(L("col.runtime")) { Text($0.runtime).lineLimit(1) }
                        TableColumn(L("col.state")) { r in
                            Text(r.booted ? L("sim.state.booted") : r.state).foregroundStyle(r.booted ? .primary : .secondary)
                        }.width(min: 80, ideal: 100)
                        TableColumn(L("col.availability")) { r in
                            Text(r.available ? L("sim.available") : L("sim.unavailable"))
                                .foregroundStyle(r.available ? .primary : .secondary)
                        }.width(min: 80, ideal: 100)
                        TableColumn(L("col.management")) { r in
                            StatusPill(level: ReasonText.availabilityLevel(r.management),
                                       text: ReasonText.availability(r.management), showsSymbol: false)
                        }.width(min: 100, ideal: 110)
                        TableColumn("UDID") { Text($0.id).font(DS.Font.mono).foregroundStyle(.secondary).lineLimit(1)
                            .textSelection(.enabled) }
                    }
                    .frame(minHeight: min(420, CGFloat(60 + rows.count * 26)))
                }
                if inv.isPartial {
                    NoticeView(level: .warning, title: L("sim.partial"))
                }
                Text(L("sim.devices.note")).font(DS.Font.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                LoadingStateView(text: L("state.loading"))
            }
        }
    }
}

private struct RuntimesCard: View {
    @Environment(AppModel.self) private var model

    struct Row: Identifiable {
        let id: String
        let name: String
        let platform: String
        let version: String
        let build: String
        let available: Bool
        let devices: Int
    }

    var body: some View {
        Card {
            CardHeader(L("sim.runtimes.title"), symbol: "shippingbox")
            if let inv = model.simulators {
                let rows = inv.runtimes.map { r in
                    Row(id: r.identifier, name: r.name ?? r.identifier, platform: r.platform ?? "—",
                        version: r.version ?? "—", build: r.buildVersion ?? "—", available: r.availability == .available,
                        devices: inv.devices.filter { $0.runtimeIdentifier == r.identifier }.count)
                }
                if rows.isEmpty {
                    EmptyStateView(symbol: "shippingbox", title: L("sim.runtimes.empty"), message: L("sim.runtimes.empty.message"))
                } else {
                    Table(rows) {
                        TableColumn(L("col.name")) { Text($0.name) }
                        TableColumn(L("col.platform")) { Text($0.platform) }.width(80)
                        TableColumn(L("col.version")) { Text($0.version).monospacedDigit() }.width(70)
                        TableColumn(L("col.build")) { Text($0.build).font(DS.Font.mono) }.width(80)
                        TableColumn(L("col.devices")) { Text(Fmt.count($0.devices)).monospacedDigit() }.width(60)
                        TableColumn(L("col.availability")) { r in
                            StatusPill(level: r.available ? .normal : .critical,
                                       text: r.available ? L("sim.available") : L("sim.unavailable"), showsSymbol: false)
                        }.width(min: 90, ideal: 100)
                    }
                    .frame(minHeight: CGFloat(60 + rows.count * 26))
                }
            } else {
                LoadingStateView(text: L("state.loading"))
            }
        }
    }
}

/// Optional optimization provider (SimSlim). Status only: optimize/restore are not available.
private struct ProviderCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card {
            CardHeader(L("sim.provider.title"), symbol: "wand.and.stars")
            if let p = model.provider {
                KeyValueRow(key: L("sim.provider.name"), value: p.displayName)
                HStack {
                    Text(L("sim.provider.availability")).font(DS.Font.body).foregroundStyle(.secondary)
                    Spacer()
                    StatusPill(level: p.availability == .available ? .normal : (p.availability == .notInstalled ? .neutral : .warning),
                               text: L("provider.availability.\(p.availability.rawValue)"))
                }
                if let v = p.version {
                    KeyValueRow(key: L("daemon.version"), value: "\(v) · \(L("provider.compat.\(p.compatibility.rawValue)"))")
                }
                Text(L("sim.provider.note")).font(DS.Font.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                LoadingStateView(text: L("state.loading"))
            }
        }
    }
}
