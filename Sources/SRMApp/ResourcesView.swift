import HostIntelKit
import SRMAppCore
import SRMCore
import SwiftUI

struct ResourcesView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let h = model.history.elements
        Page(title: L("nav.resources"), subtitle: L("resources.subtitle")) {
            ProvenanceBadge(freshness: model.hostFreshness, source: L("source.local")).help(L("resources.historyNote", Fmt.count(model.history.capacity)))
        } content: {
            VitalStrip().padding(DS.Space.l).surface()
            MemoryCard(history: h)
            HStack(alignment: .top, spacing: DS.Space.l) {
                Card {
                    CardHeader(L("resources.cpu"))
                    TimeSeriesChart(points: h.series([(L("cpu.user"), { $0.cpuUserPercent }),
                                                      (L("cpu.system"), { $0.cpuSystemPercent })]),
                                    colors: [L("cpu.user"): DS.Palette.seriesUser, L("cpu.system"): DS.Palette.seriesSystem],
                                    style: .area, yLabel: { Fmt.percent($0) }, yDomain: 0...100, height: 130)
                }
                Card {
                    CardHeader(L("resources.pressure"), help: L("resources.pressure.note"))
                    PressureChart(history: h, height: 130)
                }
            }
            SwapCard(history: h)
            if !model.isDemo { OpenAppsCard() }
            AttributionCard()
        }
    }
}

private struct MemoryCard: View {
    @Environment(AppModel.self) private var model
    let history: [HostHistoryPoint]

    var body: some View {
        Card {
            CardHeader(title: L("resources.memory"), help: L("resources.memory.note")) {
                if let m = model.reading?.memory {
                    Text(L("overview.memory.of", Fmt.bytes(m.usedBytes), Fmt.bytes(m.physicalBytes))).font(DS.Font.body).foregroundStyle(.secondary)
                }
            }
            if let m = model.reading?.memory {
                StrataChart(history: history, ceiling: Double(m.physicalBytes), height: 190)
                CapacityBar(segments: [
                    .init(id: "wired", label: L("mem.wired"), value: Double(m.wiredBytes), color: DS.Palette.seriesWired),
                    .init(id: "app", label: L("mem.app"), value: Double(m.appBytes), color: DS.Palette.seriesApp),
                    .init(id: "compressed", label: L("mem.compressed"), value: Double(m.compressedBytes),
                          color: DS.Palette.seriesCompressed),
                    .init(id: "cached", label: L("mem.cached"), value: Double(m.cachedFilesBytes),
                          color: DS.Palette.seriesCached),
                ], total: Double(m.physicalBytes), valueText: { Fmt.bytes(UInt64($0)) })
            } else {
                Text(L("state.unavailable")).font(DS.Font.body).foregroundStyle(.secondary)
            }
        }
    }
}

/// Swap occupancy and swap activity are separate metrics (occupancy alone is not a signal).
private struct SwapCard: View {
    @Environment(AppModel.self) private var model
    let history: [HostHistoryPoint]

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.l) {
            Card {
                CardHeader(L("resources.swapOccupancy"), help: L("resources.swapOccupancy.note"))
                KeyValueRow(key: L("metric.swapUsed"),
                            value: "\(Fmt.bytes(model.reading?.swapUsedBytes)) / \(Fmt.bytes(model.reading?.swapTotalBytes))")
                TimeSeriesChart(points: history.series([(L("swap.used"), { $0.swapUsedBytes.map { Double($0) } })]),
                                colors: [L("swap.used"): DS.Palette.seriesCompressed],
                                yLabel: { Fmt.bytes(UInt64(max(0, $0))) }, height: 100)
            }
            Card {
                CardHeader(L("resources.swapActivity"), symbol: "arrow.up.arrow.down")
                KeyValueRow(key: L("swap.out"), value: Fmt.rate(model.reading?.swapOutBytesPerSecond))
                KeyValueRow(key: L("swap.in"), value: Fmt.rate(model.reading?.swapInBytesPerSecond))
                TimeSeriesChart(points: history.series([(L("swap.out"), { $0.swapOutBytesPerSecond }),
                                                        (L("swap.in"), { $0.swapInBytesPerSecond })]),
                                colors: [L("swap.out"): DS.Palette.seriesSwapOut, L("swap.in"): DS.Palette.seriesSwapIn],
                                yLabel: { Fmt.rate($0) }, height: 100)
                if let issue = model.reading?.intervalIssue {
                    Text(L("resources.intervalIssue", issue)).font(DS.Font.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct AttributionCard: View {
    @Environment(AppModel.self) private var model
    @State private var sort = [KeyPathComparator(\GroupRow.footprint, order: .reverse)]

    struct GroupRow: Identifiable {
        let id: String
        let label: String
        let kind: String
        let processes: Int
        let footprint: UInt64
        let footprintText: String
        let cpu: Double
        let cpuText: String
        let confidence: String
    }

    var body: some View {
        Card {
            CardHeader(title: L("resources.attribution"), help: L("resources.attribution.note")) {
                if let a = model.attribution {
                    Text(L("resources.attribution.meta", Fmt.count(a.processesRead), Fmt.count(a.processesListed)))
                        .font(DS.Font.caption).foregroundStyle(.secondary)
                }
            }
            if let a = model.attribution {
                let rows = a.groups.map { g in
                    GroupRow(id: g.id, label: g.label, kind: L("group.kind.\(g.kind.rawValue)"), processes: g.processCount,
                             footprint: g.footprintBytes.value ?? 0, footprintText: Fmt.measured(g.footprintBytes) { Fmt.bytes($0) },
                             cpu: g.cpuPercent.value ?? -1,
                             cpuText: Fmt.measured(g.cpuPercent) { Fmt.percent($0, digits: 1) },
                             confidence: L("group.confidence.\(g.confidence.rawValue)"))
                }.sorted(using: sort)
                Table(rows, sortOrder: $sort) {
                    TableColumn(L("col.group"), value: \.label) { Text($0.label).lineLimit(1) }
                    TableColumn(L("col.kind"), value: \.kind) { Text($0.kind).lineLimit(1).foregroundStyle(.secondary) }
                        .width(min: 90, ideal: 120)
                    TableColumn(L("col.processes"), value: \.processes) { Text(Fmt.count($0.processes)).monospacedDigit() }
                        .width(70)
                    TableColumn(L("col.footprint"), value: \.footprint) { Text($0.footprintText).monospacedDigit() }
                        .width(min: 90, ideal: 100)
                    TableColumn(L("col.cpu"), value: \.cpu) { Text($0.cpuText).monospacedDigit() }.width(70)
                    TableColumn(L("col.confidence"), value: \.confidence) {
                        Text($0.confidence).foregroundStyle(.secondary)
                    }.width(80)
                }
                .quietTable().frame(minHeight: 260)
            } else if model.attributionUnavailable {
                NoticeView(level: .warning, title: L("resources.attribution.unavailable"))
            } else {
                LoadingStateView(text: L("resources.attribution.scanning"))
            }
        }
    }
}
