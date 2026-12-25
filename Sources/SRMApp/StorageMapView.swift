import AdvisorKit
import AppKit
import ProviderKit
import SRMAppCore
import SRMCLI
import SRMCore
import StorageKit
import SwiftUI

// M21: where the space of this Mac went, and what could bring how much of it back. This page measures and explains; the only
// way to clean something is still Smart Optimize with its own approval.

@MainActor @Observable
final class StorageMapModel {
    var map: StorageMap?
    var running = false
    var entries = 0
    var problem: String?
    /// Free space the user wants, in GB.
    var goalGB = 100.0
    @ObservationIgnored private var task: Task<Void, Never>?

    func start(folders: [String], runtimes: [RuntimeImage]?) {
        guard !running, !Showcase.isActive else { return }
        (running, problem, entries) = (true, nil, 0)
        task = Task {
            let r = await StorageMapRun.run(folders, environment: .live(runner: ProcessCommandRunner()), runtimes: runtimes, now: Date()) { _, n in
                Task { @MainActor [weak self] in self?.entries = n }
            }
            running = false
            switch r {
            case .success(let m): map = m
            case .failure: problem = L("discover.problem.pressure")
            }
        }
    }

    func cancel() { task?.cancel() }
}

struct StorageMapPage: View {
    @Environment(AppModel.self) private var model
    let smart: () -> Void
    let back: () -> Void

    private var images: [RuntimeImage]? { (model.storage?.runtimes).map { $0.runtimes.flatMap(\.images) + $0.unmatchedImages } }

    var body: some View {
        let m = model.storageMap
        Page(title: L("map.title"), subtitle: L("map.subtitle")) {
            Button(action: back) { Label(L("cleanup.back"), systemImage: "chevron.left") }.keyboardShortcut(.cancelAction)
            if m.running {
                ProgressView().controlSize(.small)
                Text(L("map.running", Fmt.count(m.entries))).font(DS.Font.caption).foregroundStyle(.secondary).monospacedDigit()
                Button(L("sim.measure.cancel")) { m.cancel() }
            } else {
                Button(L(m.map == nil ? "map.start" : "map.again")) { m.start(folders: model.discovery.folders, runtimes: images) }
                    .buttonStyle(.borderedProminent).keyboardShortcut("r", modifiers: .command)
            }
        } content: {
            if let p = m.problem { NoticeView(level: .warning, title: p, message: "") }
            if let map = m.map {
                if !map.isComplete {
                    NoticeView(level: .warning, title: L("map.partial"), message: map.stop.map { L("discover.stop.\($0.rawValue)") } ?? L("map.partial.message"))
                }
                VolumesCard(map: map)
                RecoveryCard(map: map, images: images, smart: smart)
                ForEach(StorageMapGroup.allCases, id: \.self) { g in
                    let areas = map.areas.filter { $0.group == g && ($0.state != .complete || ($0.allocatedBytes ?? 0) >= 10_000_000) }
                        .sorted { ($0.allocatedBytes ?? 0, $1.name) > ($1.allocatedBytes ?? 0, $0.name) }
                    if !areas.isEmpty { GroupCard(group: g, bytes: map.bytes(g), atLeast: map.isLowerBound(g), areas: areas) }
                }
            } else if !m.running {
                EmptyStateView(symbol: "square.grid.3x3.topleft.filled", title: L("map.first.title"), message: L("map.first.message")).surface()
            }
        }
    }
}

private struct VolumesCard: View {
    let map: StorageMap

    var body: some View {
        Card {
            CardHeader(L("map.disk"), symbol: "internaldrive", help: L("map.disk.help"))
            if let c = map.container {
                KeyValueRow(key: L("map.disk.size"), value: Fmt.diskBytes(c.capacityBytes))
                ForEach(c.volumes.filter { $0.usedBytes >= 100_000_000 }.sorted { $0.usedBytes > $1.usedBytes }) { v in
                    KeyValueRow(key: L("map.disk.volume", v.name), value: Fmt.diskBytes(v.usedBytes))
                }
            } else {
                Text(L("map.disk.unknown")).font(DS.Font.body).foregroundStyle(.secondary)
            }
            if let f = map.freeBytes { KeyValueRow(key: L("map.disk.free"), value: Fmt.diskBytes(f)) }
            if let p = map.purgeableBytes { KeyValueRow(key: L("map.disk.purgeable"), value: L("smart.upTo", Fmt.diskBytes(p))) }
            KeyValueRow(key: L("map.disk.measured"), value: map.isLowerBound ? L("map.atLeast", Fmt.diskBytes(map.allocatedBytes)) : Fmt.diskBytes(map.allocatedBytes))
            if let e = map.elsewhere { KeyValueRow(key: L("map.disk.elsewhere"), value: L("map.range", Fmt.diskBytes(e.lowerBound), Fmt.diskBytes(e.upperBound))) }
            Text(L("map.disk.note")).font(DS.Font.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct GroupCard: View {
    let group: StorageMapGroup
    let bytes: UInt64
    let atLeast: Bool
    let areas: [StorageMapArea]

    var body: some View {
        Card {
            CardHeader(L("map.group.\(group.rawValue)"), help: L("map.group.help"))
            if group == .notRead {
                Text(L("map.notRead.note")).font(DS.Font.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(atLeast ? L("map.atLeast", Fmt.diskBytes(bytes)) : Fmt.diskBytes(bytes)).font(DS.Font.bodyStrong).monospacedDigit()
            }
            VStack(spacing: 0) {
                ForEach(areas) { a in
                    HStack(spacing: DS.Space.m) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: DS.Space.s) {
                                Text(a.name).font(DS.Font.body).lineLimit(1)
                                if a.state != .complete { StatusPill(level: a.state == .reported || a.state == .notRead ? .neutral : .warning, text: L("map.state.\(a.state.rawValue)"), showsSymbol: false).fixedSize() }
                            }
                            Text(a.location).font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(a.location)
                        }
                        Spacer(minLength: DS.Space.s)
                        Text(a.allocatedBytes.map { a.state == .partial ? L("map.atLeast", Fmt.diskBytes($0)) : Fmt.diskBytes($0) } ?? "—").font(DS.Font.body).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .padding(.vertical, DS.Space.xs)
                    .accessibilityElement(children: .combine)
                    if a.id != areas.last?.id { Divider() }
                }
            }
        }
    }
}

/// M21-C: a goal for the free space, and every candidate with what is known about it.
private struct RecoveryCard: View {
    @Environment(AppModel.self) private var model
    let map: StorageMap
    let images: [RuntimeImage]?
    let smart: () -> Void

    var body: some View {
        @Bindable var m = model.storageMap
        Card {
            CardHeader(L("recovery.title"), symbol: "target", help: L("recovery.help"))
            HStack(spacing: DS.Space.s) {
                Text(L("recovery.goal")).font(DS.Font.body)
                TextField(L("recovery.goal"), value: $m.goalGB, format: .number.precision(.fractionLength(0))).labelsHidden().frame(width: 70).multilineTextAlignment(.trailing)
                    .accessibilityLabel(L("recovery.goal"))
                Text("GB").font(DS.Font.body)
                Stepper(L("recovery.goal"), value: $m.goalGB, in: 1...8_000, step: 10).labelsHidden()
            }
            if let available = map.availableBytes ?? map.freeBytes {
                let plan = RecoveryPlanner.plan(targetBytes: UInt64(min(max(m.goalGB.isFinite ? m.goalGB : 1, 1), 8_000) * 1e9), availableBytes: available, review: model.cleanupReview, map: map,
                                                runtimes: RuntimeAssessor.assess(inventory: model.simulators, images: images, requiredBuilds: OptimizationCompatibility.requiredBuilds),
                                                discovery: model.discovery.result?.report, now: model.storageNow)
                Text(summary(plan)).font(DS.Font.body).fixedSize(horizontal: false, vertical: true)
                if model.cleanupReview == nil { Text(L("recovery.noReview")).font(DS.Font.caption).foregroundStyle(DS.Palette.warning).fixedSize(horizontal: false, vertical: true) }
                if plan.executableUpperBytes > 0, plan.neededBytes > 0 {
                    Button(L("recovery.openSmart")) {
                        (model.smartChoice, model.smartCustomGigabytes) = (.custom, (Double(plan.neededBytes) / 1e8).rounded(.up) / 10)
                        smart()
                    }
                }
                ForEach(RecoveryKind.allCases, id: \.self) { k in
                    let c = plan.candidates(k)
                    if !c.isEmpty { KindSection(kind: k, items: c) }
                }
            } else {
                Text(L("recovery.noFreeSpace")).font(DS.Font.body).foregroundStyle(.secondary)
            }
        }
    }

    private func summary(_ p: RecoveryPlan) -> String {
        switch p.status {
        case .alreadyFree: L("recovery.status.already_free", Fmt.diskBytes(p.availableBytes))
        case .reachable: L("recovery.status.reachable", Fmt.diskBytes(p.neededBytes), Fmt.diskBytes(p.executableUpperBytes))
        case .withManualSteps: L("recovery.status.with_manual_steps", Fmt.diskBytes(p.neededBytes), Fmt.diskBytes(p.executableUpperBytes), Fmt.diskBytes(p.manualUpperBytes))
        case .notReachable: L("recovery.status.not_reachable", Fmt.diskBytes(p.neededBytes), Fmt.diskBytes(p.shortfallBytes))
        }
    }
}

private struct KindSection: View {
    let kind: RecoveryKind
    let items: [RecoveryCandidate]
    @State private var open: Bool

    init(kind: RecoveryKind, items: [RecoveryCandidate]) {
        (self.kind, self.items) = (kind, items)
        _open = State(initialValue: kind == .executable || kind == .manual)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            VStack(spacing: 0) {
                ForEach(items.prefix(50)) { c in
                    row(c)
                    if c.id != items.prefix(50).last?.id { Divider() }
                }
            }
            if items.count > 50 { Text(L("cleanup.more", Fmt.count(items.count - 50))).font(DS.Font.caption).foregroundStyle(.secondary) }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("recovery.kind.\(kind.rawValue)", Fmt.count(items.count))).font(DS.Font.bodyStrong)
                Text(L("recovery.kind.\(kind.rawValue).help")).font(DS.Font.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func row(_ c: RecoveryCandidate) -> some View {
        HStack(alignment: .top, spacing: DS.Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: DS.Space.s) {
                    Text(c.name).font(DS.Font.body).lineLimit(1).truncationMode(.middle)
                    if c.chosen { StatusPill(level: .normal, text: L("recovery.chosen"), showsSymbol: false).fixedSize() }
                    if c.inUse { StatusPill(level: .warning, text: L("recovery.inUse"), showsSymbol: false).fixedSize() }
                }
                Text(c.location).font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(c.location)
                Text(facts(c)).font(DS.Font.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: DS.Space.s)
            VStack(alignment: .trailing, spacing: 2) {
                Text(c.measuredBytes.map { Fmt.diskBytes($0) } ?? "—").font(DS.Font.body).monospacedDigit()
                if let r = c.recoverableUpperBytes { Text(L("smart.upTo", Fmt.diskBytes(r))).font(DS.Font.caption).monospacedDigit().foregroundStyle(.secondary) }
            }
        }
        .padding(.vertical, DS.Space.xs)
        .accessibilityElement(children: .combine)
    }

    private func facts(_ c: RecoveryCandidate) -> String {
        var out = [L(c.losesData == nil ? "recovery.loss.unknown" : c.losesData! ? "recovery.loss.yes" : "recovery.loss.no")]
        if let r = c.route { out.append(L("recovery.route.\(r.rawValue)")) }
        out += c.limits.map { L("recovery.limit.\($0.rawValue)") }
        return out.joined(separator: " ")
    }
}
