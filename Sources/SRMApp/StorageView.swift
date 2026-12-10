import SRMAppCore
import SRMCore
import StorageKit
import SwiftUI

struct StorageView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Page(title: L("nav.storage"), subtitle: L("storage.subtitle")) {
            LockedFeatureView(title: L("storage.locked.title"), message: L("storage.locked.message"))
            VolumeCard()
            if let inv = model.storage {
                ObservationCard(inventory: inv)
                CategoriesCard(inventory: inv)
                DeviceStorageCard(inventory: inv)
            } else if model.storageLoading {
                Card { LoadingStateView(text: L("storage.loading")) }
            } else {
                Card {
                    EmptyStateView(symbol: "internaldrive", title: L("storage.empty"), message: L("storage.empty.message"),
                                   actionTitle: L("storage.collect")) { model.refreshStorage() }
                }
            }
        }
        .onAppear { if model.storage == nil { model.refreshStorage() } }
    }
}

private struct VolumeCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card {
            CardHeader(title: L("storage.volume"), symbol: "internaldrive") {
                ProvenanceBadge(freshness: DataFreshness.evaluate(observedAt: model.volume?.collectedAt, now: Date(),
                                                                  staleAfterSeconds: 90))
            }
            if let v = model.volume, let total = v.totalBytes, let avail = v.availableBytes {
                let used = max(0, total - avail)
                let purgeable = max(0, (v.importantUsageBytes ?? avail) - avail)
                CapacityBar(segments: [
                    .init(id: "used", label: L("storage.used"), value: Double(used), color: DS.Palette.seriesApp),
                    .init(id: "purgeable", label: L("storage.purgeable"), value: Double(purgeable),
                          color: DS.Palette.seriesCached),
                ], total: Double(total), valueText: { Fmt.bytes(Int64($0)) })
                HStack(spacing: DS.Space.xl) {
                    KeyValueRow(key: L("storage.total"), value: Fmt.bytes(total))
                    KeyValueRow(key: L("storage.available"), value: Fmt.bytes(avail))
                    KeyValueRow(key: L("storage.importantUsage"), value: Fmt.bytes(v.importantUsageBytes))
                }
                Text(L("storage.volume.note")).font(DS.Font.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(L("state.unavailable")).font(DS.Font.body).foregroundStyle(.secondary)
            }
        }
    }
}

private struct ObservationCard: View {
    @Environment(AppModel.self) private var model
    let inventory: StorageInventory

    var body: some View {
        Card {
            CardHeader(title: L("storage.observation"), symbol: "eye") {
                ProvenanceBadge(freshness: DataFreshness.evaluate(observedAt: inventory.collectedAt.wallClock, now: Date(),
                                                                  staleAfterSeconds: 600))
                Button(L("storage.recollect")) { model.refreshStorage() }
                    .controlSize(.small).disabled(model.storageLoading)
            }
            HStack {
                Text(L("storage.level")).font(DS.Font.body).foregroundStyle(.secondary)
                Spacer()
                StatusPill(level: inventory.level == .minimal ? .warning : .info,
                           text: ReasonText.observationLevel(inventory.level))
            }
            Text(L("storage.level.\(inventory.level.rawValue).explain")).font(DS.Font.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if inventory.isPartial || !model.storageErrors.isEmpty {
                NoticeView(level: .warning, title: L("storage.partial"),
                           message: model.storageErrors.map(\.code.rawValue).joined(separator: ", "))
            }
            Text(L("storage.semantics")).font(DS.Font.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct CategoriesCard: View {
    let inventory: StorageInventory

    struct Row: Identifiable {
        let id: String
        let name: String
        let items: Int
        let allocated: String
        let reported: String
        let protected: Int
        let review: Int
    }

    var body: some View {
        Card {
            CardHeader(L("storage.categories"), symbol: "folder")
            let rows = inventory.categories.map { c in
                Row(id: c.category.rawValue, name: ReasonText.storageCategory(c.category), items: c.itemCount,
                    allocated: c.allocatedBytes.isValid ? Fmt.diskBytes(c.allocatedBytes.value) : L("storage.notMeasured"),
                    reported: c.reportedBytes.isValid ? Fmt.diskBytes(c.reportedBytes.value) : "—",
                    protected: c.protectedCount, review: c.reviewCount)
            }
            if rows.isEmpty {
                EmptyStateView(symbol: "folder", title: L("storage.categories.empty"), message: L("storage.categories.empty.message"))
            } else {
                Table(rows) {
                    TableColumn(L("col.category")) { Text($0.name) }
                    TableColumn(L("col.items")) { Text(Fmt.count($0.items)).monospacedDigit() }.width(60)
                    TableColumn(L("col.allocated")) { Text($0.allocated).monospacedDigit() }.width(min: 90, ideal: 110)
                    TableColumn(L("col.reported")) { Text($0.reported).monospacedDigit() }.width(min: 90, ideal: 110)
                    TableColumn(L("col.protected")) { Text(Fmt.count($0.protected)).monospacedDigit() }.width(70)
                    TableColumn(L("col.review")) { Text(Fmt.count($0.review)).monospacedDigit() }.width(70)
                }
                .frame(minHeight: CGFloat(60 + rows.count * 26))
            }
            Text(L("storage.reclaimable.note")).font(DS.Font.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct DeviceStorageCard: View {
    let inventory: StorageInventory

    struct Row: Identifiable {
        let id: String
        let name: String
        let runtime: String
        let state: String
        let reported: String
        let management: String
        let protection: ProtectionStatus
    }

    var body: some View {
        Card {
            CardHeader(L("storage.devices"), symbol: "iphone")
            let rows = inventory.devices.map { d in
                Row(id: d.udid, name: d.name, runtime: d.runtimeVersion ?? d.runtimeIdentifier, state: d.state,
                    reported: Fmt.measured(d.reportedBytes) { Fmt.diskBytes($0) }, management: d.management,
                    protection: d.protection.status)
            }
            if rows.isEmpty {
                EmptyStateView(symbol: "iphone.slash", title: L("sim.devices.empty"), message: L("storage.devices.empty.message"))
            } else {
                Table(rows) {
                    TableColumn(L("col.name")) { Text($0.name) }
                    TableColumn(L("col.runtime")) { Text($0.runtime) }.width(70)
                    TableColumn(L("col.state")) { Text($0.state).foregroundStyle(.secondary) }.width(80)
                    TableColumn(L("col.reportedSize")) { Text($0.reported).monospacedDigit() }.width(min: 90, ideal: 110)
                    TableColumn(L("col.management")) { Text($0.management).font(DS.Font.mono).foregroundStyle(.secondary) }
                        .width(90)
                    TableColumn(L("col.protection")) { r in
                        StatusPill(level: r.protection == .protected ? .normal : (r.protection == .requiresReview ? .warning : .neutral),
                                   text: ReasonText.protection(r.protection), showsSymbol: false)
                    }.width(min: 100, ideal: 120)
                }
                .frame(minHeight: min(420, CGFloat(60 + rows.count * 26)))
            }
            Text(L("storage.devices.note")).font(DS.Font.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
