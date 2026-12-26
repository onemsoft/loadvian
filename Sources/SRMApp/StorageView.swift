import AdvisorKit
import SRMAppCore
import SRMCLI
import SRMCore
import StorageKit
import SwiftUI

struct StorageView: View {
    @Environment(AppModel.self) private var model
    /// The Storage page, one of its two ways to a cleanup, or the folders the user added.
    private enum Mode { case overview, smart, review, discover, map }
    @State private var mode = Mode.overview

    var body: some View {
        Group {
            if mode == .smart, let review = model.cleanupReview {
                SmartOptimizePage(review: review) { mode = .overview }
            } else if mode == .review, let review = model.cleanupReview {
                CleanupReviewPage(review: review) { mode = .overview }
            } else if mode == .discover {
                DiscoveryPage { mode = .overview }
            } else if mode == .map {
                StorageMapPage(smart: { mode = .smart }) { mode = .overview }
            } else {
                overview
            }
        }
        .onAppear {
            if model.storage == nil && !model.isDemo { model.refreshStorage() }
            model.reconcileCleanupOperations()
            open()
        }
        .onChange(of: model.cleanupReviewRequested) { _, asked in
            if asked { open() }
        }
        .onChange(of: model.discoveryRequested || model.mapRequested) { _, asked in
            if asked { open() }
        }
        .onChange(of: model.smartOptimizeRequested) { _, asked in
            if asked { open() }
        }
    }

    private func open() {
        if model.smartOptimizeRequested { mode = .smart } else if model.cleanupReviewRequested { mode = .review }
        if model.discoveryRequested { mode = .discover }
        if model.mapRequested { mode = .map }
        (model.discoveryRequested, model.mapRequested) = (false, false)
        model.smartOptimizeRequested = false
        model.cleanupReviewRequested = false
    }

    private var overview: some View {
        Page(title: L("nav.storage"), subtitle: L("storage.subtitle")) { ScanBar() } content: {
            if model.isDemo {
                NoticeView(level: .info, title: L("storage.demo.title"), message: L("storage.demo.message"),
                           symbol: "theatermasks")
            }
            // Anything unresolved comes first: it can hold work back.
            if !model.isDemo && !(model.cleanupLeftovers.isEmpty && model.cleanupUnrecognized.isEmpty && model.artifactLeftovers.isEmpty) { LeftoverCard() }
            if !model.isDemo && (!model.cleanupUnresolved.isEmpty || !model.cleanupPreserved.isEmpty
                                 || !model.cleanupAttention.isEmpty || model.cleanupLedgerUnavailable) {
                UnresolvedCleanupCard()
            }
            if let inv = model.shownDeveloperStorage {
                let review = model.cleanupReview
                let dashboard = StorageDashboard.make(inv, review: review)
                DashboardCard(inventory: inv, dashboard: dashboard)
                ReviewEntry(review: review, smart: { mode = .smart }) { mode = .review }
                VolumeCard()
                if !model.isDemo { mapLink }
                if !model.isDemo { aiLink }
                if !model.isDemo { StorageGrowthCard(growth: model.storageGrowth) }
                PackageCachesCard(inventory: inv)
                if !model.isDemo { discoverLink }
                LargestCard(dashboard: dashboard)
            } else {
                VolumeCard()
                if !model.isDemo && !model.developerStorageScanning {
                    EmptyStateView(symbol: "internaldrive", title: L("storage.first.title"), message: L("storage.first.message"),
                                   actionTitle: L("storage.scan")) { model.scanDeveloperStorage() }.surface()
                }
                if !model.isDemo {
                    mapLink
                    discoverLink
                    aiLink
                }
                if let inv = model.storage {
                    CategoriesCard(inventory: inv)
                } else if model.storageLoading {
                    Card { LoadingStateView(text: L("storage.loading")) }
                }
            }
            GuidedCleanupCard()
            // Live results only: demo mode never shows (or produces) real cleanup results.
            if !model.isDemo && !model.cleanupResults.isEmpty {
                ResultsCard(title: L("cleanup.results"), results: model.cleanupResults.map(OperationHistory.Entry.init))
            }
            if !model.isDemo && (!model.cleanupHistory.isEmpty || model.cleanupHistoryUnreadable + model.cleanupHistoryUnreadableFolders > 0) {
                ResultsCard(title: L("cleanup.history"), results: Array(model.cleanupHistory.prefix(10)),
                            unreadable: model.cleanupHistoryUnreadable, unreadableFolders: model.cleanupHistoryUnreadableFolders, retention: model.cleanupExecutionEnabled)
            }
        }
    }

    private var mapLink: some View {
        LinkRow(title: L("map.title"), detail: L("map.link")) { mode = .map } leading: {
            Image(systemName: "square.grid.3x3.topleft.filled").font(.system(size: 15)).foregroundStyle(DS.Palette.accent).frame(width: 28)
        } trailing: { EmptyView() }
        .padding(.horizontal, DS.Space.l).padding(.vertical, DS.Space.xs)
        .surface()
    }

    private var discoverLink: some View {
        LinkRow(title: L("discover.title"), detail: L("discover.link")) { mode = .discover } leading: {
            Image(systemName: "folder.badge.questionmark").font(.system(size: 15)).foregroundStyle(DS.Palette.accent).frame(width: 28)
        } trailing: { EmptyView() }
        .padding(.horizontal, DS.Space.l).padding(.vertical, DS.Space.xs)
        .surface()
    }

    /// M8-E: AI provider storage lives in its own destination; only a link here (no duplicate view).
    private var aiLink: some View {
        LinkRow(title: L("ai.storageLink.title"), detail: L("ai.storageLink.message")) { model.show(.aiWorkspace) } leading: {
            Image(systemName: Destination.aiWorkspace.symbol).font(.system(size: 15)).foregroundStyle(DS.Palette.accent).frame(width: 28)
        } trailing: { EmptyView() }
        .padding(.horizontal, DS.Space.l).padding(.vertical, DS.Space.xs)
        .surface()
    }
}

/// The way into Smart Optimize and the list of all items, with what the proposal could free at most.
private struct ReviewEntry: View {
    @Environment(AppModel.self) private var model
    let review: CleanupReview?
    let smart: () -> Void
    let open: () -> Void

    var body: some View {
        let plan = review.map { SpaceGoalPlanner.plan($0, goal: .recommended, now: model.storageNow) }
        HStack(spacing: DS.Space.l) {
            Image(systemName: "sparkles").font(.system(size: 18, weight: .medium)).foregroundStyle(DS.Palette.accent)
                .frame(width: 40, height: 40)
                .background(DS.Palette.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: DS.Space.s) {
                    Text(L("smart.title")).font(DS.Font.sectionTitle).accessibilityAddTraits(.isHeader)
                    CleanupGatePill()
                }
                Text(plan.map { $0.picks.isEmpty ? L("smart.entry.none") : L("smart.entry", Fmt.count($0.picks.count), Fmt.diskBytes($0.pickedUpperBytes)) } ?? L("smart.entry.none"))
                    .font(DS.Font.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: DS.Space.m)
            Button(L("smart.entry.all"), action: open).disabled(review == nil)
            Button(L("smart.entry.open"), action: smart).buttonStyle(.borderedProminent).disabled(review == nil)
        }
        .padding(DS.Space.l)
        .surface()
    }
}

/// What cleanup may do in this build: plan only, read-only, or development execution.
struct CleanupGatePill: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // Nothing to point out once cleanup is released (D-290).
        if !model.cleanupExecutionEnabled || AppModel.cleanupTestHome != nil {
            StatusPill(level: model.cleanupExecutionEnabled ? .warning : .neutral,
                       text: model.cleanupExecutionEnabled ? L("cleanup.gate.dev")
                           : model.cleanupPlanningOnly ? L("cleanup.gate.plan") : L("cleanup.gate.readOnly"),
                       showsSymbol: false)
                .help(model.cleanupPlanningOnly ? L("cleanup.gate.help.plan") : L("cleanup.gate.help"))
        }
    }
}

/// M10: what interrupted removals left. It frees its space only after a new approval.
private struct LeftoverCard: View {
    @Environment(AppModel.self) private var model
    @State private var confirming: CleanupCandidate?

    var body: some View {
        Card {
            CardHeader(L("cleanup.leftover.title"), symbol: "exclamationmark.triangle")
            Text(L("cleanup.leftover.message")).font(DS.Font.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(model.cleanupUnrecognized, id: \.self) { path in
                Text(L("cleanup.leftover.unrecognized", path)).font(DS.Font.caption).foregroundStyle(DS.Palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(model.cleanupLeftovers) { c in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(c.label).font(DS.Font.body).lineLimit(1).truncationMode(.middle)
                        Text(impactText(c)).font(DS.Font.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L("cleanup.leftover.finish")) { confirming = c }
                        .disabled(!model.cleanupExecutionEnabled || model.cleanupExecuting)
                }
            }
            ForEach(model.artifactLeftovers) { l in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(l.target.path).font(DS.Font.body).lineLimit(1).truncationMode(.middle).help(l.target.path)
                        Text(l.now == nil ? L("cleanup.leftover.unrecognized", l.location) : L("cleanup.unresolved.preserved", l.location))
                            .font(DS.Font.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if l.now != nil, model.artifactOffer.permits(l.target) {
                        Button(L("cleanup.leftover.finish")) { model.approving = .leftover(id: l.id) }.disabled(model.cleanupExecuting)
                    }
                }
            }
        }
        .sheet(item: $confirming) { c in
            if case .buildLeftover(let id, _) = c.target {
                ConfirmCleanupSheet(planID: CleanupCandidate.leftoverPlanID(id), selected: [c])
            }
        }
    }
}

/// M7-B.1: started operations whose outcome is not established keep blocking conflicting participating work
/// until reconciled; Loadvian never deletes what it preserved.
private struct UnresolvedCleanupCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card {
            CardHeader(L("cleanup.unresolved.title"), symbol: "exclamationmark.arrow.triangle.2.circlepath")
            Text(L("cleanup.unresolved.message")).font(DS.Font.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if model.cleanupLedgerUnavailable {
                Text(L("cleanup.ledger.unavailable")).font(DS.Font.caption).foregroundStyle(DS.Palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(model.cleanupUnresolved, id: \.id) { op in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(op.target).font(DS.Font.body).lineLimit(1).truncationMode(.middle)
                        Text(op.uncertainReason ?? op.state.rawValue).font(DS.Font.caption).foregroundStyle(.secondary)
                        if let code = model.cleanupAttention[op.id] {
                            Text(L("cleanup.reconcile.\(code)")).font(DS.Font.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer()
                    Button(L("cleanup.unresolved.acknowledge")) { model.acknowledgeCleanupOperation(op.id) }
                }
            }
            // Records nothing holds any more, but whose outcome is still open.
            ForEach(model.cleanupAttention.filter { a in !model.cleanupUnresolved.contains { $0.id == a.key } }.sorted { $0.key < $1.key }, id: \.key) { a in
                Text("\(a.key): \(L("cleanup.reconcile.\(a.value)"))").font(DS.Font.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(model.cleanupPreserved, id: \.self) { path in
                Text(L("cleanup.unresolved.preserved", path)).font(DS.Font.caption).foregroundStyle(.secondary)
                    .lineLimit(2).truncationMode(.middle)
            }
            if !model.cleanupUnresolved.isEmpty {
                Text(L("cleanup.unresolved.downgrade")).font(DS.Font.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(L("cleanup.unresolved.check")) { model.reconcileCleanupOperations() }
        }
    }
}

// MARK: - Scan

private struct ScanBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: DS.Space.m) {
            Group {
                if model.developerStorageScanning {
                    ProgressView().controlSize(.small)
                    Text(L("storage.scan.running"))
                } else if model.isDemo {
                    Text(L("storage.scan.demo"))
                } else if let p = model.developerStorageProblem {
                    Text(problem(p))
                } else if let inv = model.shownDeveloperStorage {
                    let at = inv.collectedAt.wallClock
                    let stale = DeviceStorageCache.isStale(at, now: Date())
                    if stale { Image(systemName: "clock").foregroundStyle(DS.Palette.warning) }
                    Text(L("storage.scan.last", Fmt.relative(at)) + (stale ? " · " + L("sim.storage.stale") : "")
                         + (model.developerStorageNotSaved ? " · " + L("storage.scan.notSaved") : ""))
                }
            }
            .font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.trailing)
            if model.developerStorageScanning {
                Button(L("sim.measure.cancel")) { model.cancelDeveloperStorageScan() }
            } else {
                Button { model.scanDeveloperStorage() } label: {
                    Label(model.developerStorage == nil ? L("storage.scan") : L("storage.scan.again"), systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(model.isDemo).help(L("storage.scan.help")).fixedSize()
            }
        }
        .frame(maxWidth: 420, alignment: .trailing)
    }

    private func problem(_ e: DiagnosticError) -> String {
        switch e.code {
        case .operationDisabled: L("storage.scan.demo")
        case .unsafeConditions: L("sim.measure.deferred")
        case .commandCancelled: L("storage.scan.cancelled")
        case .partialData: L("storage.scan.partial")
        default: e.code.rawValue
        }
    }
}

private struct VolumeCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // Demo mode shows the synthetic volume only, labelled as demo data.
        let v = model.isDemo ? DemoStorageFixture.volume(at: model.demoStorageEpoch) : model.volume
        Card {
            CardHeader(title: L("storage.volume"), help: L("storage.volume.note")) {
                ProvenanceBadge(freshness: model.isDemo ? .demo
                                : DataFreshness.evaluate(observedAt: v?.collectedAt, now: Date(), staleAfterSeconds: 90))
            }
            if let v, let total = v.totalBytes, let avail = v.availableBytes {
                let used = max(0, total - avail)
                let purgeable = max(0, (v.importantUsageBytes ?? avail) - avail)
                CapacityBar(segments: [
                    .init(id: "used", label: L("storage.used"), value: Double(used), color: DS.Palette.series3),
                    .init(id: "purgeable", label: L("storage.purgeable"), value: Double(purgeable),
                          color: DS.Palette.seriesCached),
                ], total: Double(total), valueText: { Fmt.bytes(Int64($0)) })
                HStack(spacing: DS.Space.xl) {
                    KeyValueRow(key: L("storage.total"), value: Fmt.bytes(total))
                    KeyValueRow(key: L("storage.available"), value: Fmt.bytes(avail))
                        .help(L("storage.volume.note"))
                }
            } else {
                Text(L("state.unavailable")).font(DS.Font.body).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Dashboard

private struct DashboardCard: View {
    let inventory: StorageInventory
    let dashboard: StorageDashboard
    @State private var selected: StorageGroup?

    var body: some View {
        Card {
            CardHeader(title: L("storage.dashboard"), symbol: "chart.bar.doc.horizontal") {
                if dashboard.incompleteRoots > 0 {
                    StatusPill(level: .warning, text: L("storage.dashboard.incomplete", Fmt.count(dashboard.incompleteRoots)),
                               showsSymbol: false)
                        .help(L("storage.dashboard.incomplete.help"))
                } else {
                    StatusPill(level: .normal, text: L("storage.dashboard.complete"), showsSymbol: false)
                }
            }
            distribution
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: DS.Space.m, alignment: .topLeading)],
                      alignment: .leading, spacing: DS.Space.m) {
                ForEach(dashboard.groups) { g in tile(g) }
            }
            if let g = selected, let summary = dashboard.groups.first(where: { $0.group == g }) {
                GroupDetail(summary: summary, items: StorageDashboard.items(in: g, of: inventory))
            }
            DisclosureGroup(L("storage.about")) {
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    Text(L("storage.dashboard.note"))
                    Text(L("storage.semantics"))
                    Text(L("storage.dashboard.apfs"))
                    Text(L("storage.reclaimable.note"))
                }
                .font(DS.Font.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(.top, DS.Space.xs)
            }
            .font(DS.Font.caption)
        }
    }

    /// Measured (allocated) developer storage by group. Runtimes are reported sizes, not measured, so they
    /// stay out of the bar and keep their own tile.
    private var distribution: some View {
        let measured = dashboard.measuredGroups
        let total = dashboard.measuredBytes ?? 0
        return VStack(alignment: .leading, spacing: DS.Space.m) {
            if total > 0 {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Fmt.diskBytes(total)).font(DS.Font.metric).liveNumber()
                    Text(L(dashboard.distributionScope.isPartial ? "storage.distribution.captionSoFar" : "storage.distribution.caption",
                           Fmt.diskBytes(total)))
                        .font(DS.Font.caption).foregroundStyle(.secondary)
                }
                CapacityBar(segments: measured.map {
                    .init(id: $0.group.rawValue, label: L("storage.group.\($0.group.rawValue)"),
                          value: Double($0.allocatedBytes ?? 0), color: StorageText.color($0.group))
                }, total: Double(total), height: 36, showsLegend: false, valueText: { Fmt.diskBytes(UInt64($0)) },
                            selected: selected?.rawValue) { id in
                    let g = StorageGroup(rawValue: id)
                    selected = selected == g ? nil : g
                }
            }
        }
    }

    private func tile(_ g: StorageGroupSummary) -> some View {
        Button {
            selected = selected == g.group ? nil : g.group
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: DS.Space.xs) {
                    if g.group != .runtimes {
                        RoundedRectangle(cornerRadius: 2).fill(StorageText.color(g.group))
                            .frame(width: 8, height: 8)
                    }
                    Text(L("storage.group.\(g.group.rawValue)")).font(DS.Font.label).foregroundStyle(.secondary).lineLimit(1)
                }
                if g.group == .runtimes {
                    Text(g.reportedBytes.map { Fmt.diskBytes($0) } ?? L("state.unknown")).font(DS.Font.metricSmall)
                    Text(L("storage.group.runtimes.detail")).font(DS.Font.caption).foregroundStyle(.secondary)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(g.allocatedBytes.map { Fmt.diskBytes($0) } ?? L("storage.notMeasured")).font(DS.Font.metricSmall)
                        .lineLimit(1).minimumScaleFactor(0.7)
                    Text(g.isComplete ? L("storage.group.complete")
                         : L("storage.group.partial", Fmt.count(g.measuredItems), Fmt.count(g.totalItems)))
                        .font(DS.Font.caption).foregroundStyle(g.isComplete ? Color.secondary : DS.Palette.warning).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(DS.Space.s)
            .background(selected == g.group ? DS.Palette.surfaceSunken : Color.clear, in: RoundedRectangle(cornerRadius: DS.Radius.control + 2, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(g.isComplete ? L("storage.group.complete.help") : L("storage.group.partial.help"))
        .accessibilityElement(children: .combine)
        .accessibilityHint(L("storage.group.details.hint"))
    }
}

/// Contextual details for one group: measured sizes kept apart and its largest complete items.
private struct GroupDetail: View {
    let summary: StorageGroupSummary
    let items: [StorageItem]

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            Text(L("storage.group.\(summary.group.rawValue)")).font(DS.Font.label)
            if summary.group == .runtimes {
                Text(L("storage.group.runtimes.explain")).font(DS.Font.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: DS.Space.xl) {
                    KeyValueRow(key: L("sim.storage.measuredAllocated"), value: summary.allocatedBytes.map { Fmt.diskBytes($0) } ?? "—")
                    KeyValueRow(key: L("sim.storage.logical"), value: summary.logicalBytes.map { Fmt.diskBytes($0) } ?? "—")
                    KeyValueRow(key: L("sim.storage.private"), value: summary.privateBytes.map { Fmt.diskBytes($0) } ?? "—")
                }
                ForEach(items.prefix(5), id: \.id) { i in
                    HStack {
                        Text(i.label).font(DS.Font.caption).lineLimit(1).truncationMode(.middle).help(i.location)
                        Spacer()
                        Text(i.measurement.completeness.status == .complete
                             ? Fmt.diskBytes(i.measurement.allocatedBytes.value) : L("storage.item.partial"))
                            .font(DS.Font.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.Palette.surfaceSunken, in: RoundedRectangle(cornerRadius: DS.Radius.control + 2, style: .continuous))
    }
}

private struct LargestCard: View {
    let dashboard: StorageDashboard

    struct Row: Identifiable {
        let id: String
        let name: String
        let category: String
        let size: String
        let protection: ProtectionStatus
    }

    var body: some View {
        Card {
            CardHeader(L("storage.largest"), symbol: "list.number")
            let rows = dashboard.largest.map {
                Row(id: $0.id, name: $0.label, category: ReasonText.storageCategory($0.category),
                    size: Fmt.diskBytes($0.measurement.allocatedBytes.value), protection: $0.protection.status)
            }
            if rows.isEmpty {
                Text(L("storage.largest.empty")).font(DS.Font.body).foregroundStyle(.secondary)
            } else {
                Table(rows) {
                    TableColumn(L("col.name")) { Text($0.name).lineLimit(1).truncationMode(.middle).help($0.name) }
                    TableColumn(L("col.category")) { Text($0.category).foregroundStyle(.secondary).lineLimit(1) }
                        .width(min: 110, ideal: 160)
                    TableColumn(L("col.allocated")) { Text($0.size).monospacedDigit() }.width(min: 70, ideal: 80)
                    TableColumn(L("col.protection")) { r in
                        Text(ReasonText.protection(r.protection)).foregroundStyle(.secondary).lineLimit(1)
                    }.width(min: 80, ideal: 100)
                }
                .quietTable().frame(minHeight: tableHeight(rows.count))
            }
        }
    }
}

// MARK: - Cleanup review

/// Cleanup review as its own mode of the Storage page: choose, compare, then approve in a separate sheet.
private struct CleanupReviewPage: View {
    @Environment(AppModel.self) private var model
    let review: CleanupReview
    let back: () -> Void
    @State private var filter: CleanupClass = .potentiallyEligible
    @State private var focused: String?
    @State private var confirming = false

    var body: some View {
        Page(title: L("cleanup.title"), subtitle: L(model.cleanupPlanningOnly ? "cleanup.intro.plan" : "cleanup.intro")) {
            HStack(spacing: DS.Space.m) {
                CleanupGatePill()
                Button(action: back) { Label(L("cleanup.back"), systemImage: "chevron.left") }.keyboardShortcut(.cancelAction)
            }
        } content: {
            // What the approval led to belongs where it was given; the Storage page shows it as well.
            if !model.isDemo && !model.cleanupResults.isEmpty {
                ResultsCard(title: L("cleanup.results"), results: model.cleanupResults.map(OperationHistory.Entry.init))
            }
            Card {
                Picker(L("cleanup.detail.class"), selection: $filter) {
                    ForEach(CleanupClass.allCases.sorted(), id: \.self) { c in
                        Text(L("cleanup.class.\(c.rawValue)") + " (\(review.count(c)))").tag(c)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                let rows = review.candidates.filter { $0.cleanupClass == filter }
                if rows.isEmpty {
                    EmptyStateView(symbol: "checkmark", title: L("cleanup.empty"), message: "")
                } else {
                    VStack(spacing: 0) {
                        ForEach(rows.prefix(50)) { c in
                            row(c)
                            if focused == c.id { CandidateDetail(candidate: c).padding(.vertical, DS.Space.xs) }
                            Divider()
                        }
                    }
                    if rows.count > 50 {
                        Text(L("cleanup.more", Fmt.count(rows.count - 50))).font(DS.Font.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Card {
                selectionBar
                if let p = model.cleanupProblem { NoticeView(level: .warning, title: p) }
            }
        }
        // Opens on the first group that has something in it.
        .onAppear { filter = CleanupClass.allCases.sorted().first { review.count($0) > 0 } ?? .potentiallyEligible }
        .sheet(isPresented: Binding(get: { confirming && !model.cleanupPlanningOnly }, set: { confirming = $0 })) {
            ConfirmCleanupSheet(planID: review.planID, selected: review.candidates.filter { model.cleanupSelection.contains($0.id) })
        }
    }

    private func row(_ c: CleanupCandidate) -> some View {
        HStack(spacing: DS.Space.s) {
            // Where Loadvian can execute, only what it may execute can be selected; plans may cover recommendations too.
            if c.cleanupClass == .potentiallyEligible, !model.cleanupExecutionEnabled || c.operation?.isExecutable == true {
                Toggle("", isOn: Binding(get: { model.cleanupSelection.contains(c.id) },
                                         set: { model.setCleanupSelected(c, $0, in: review) }))
                .labelsHidden().toggleStyle(.checkbox).disabled(model.cleanupExecuting)
                .accessibilityLabel(L("cleanup.select", c.label))
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(c.label).font(DS.Font.body).lineLimit(1).truncationMode(.middle)
                Text(summary(c)).font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(c.allocatedBytes.map { Fmt.diskBytes($0) } ?? L("storage.notMeasured"))
                .font(DS.Font.body).monospacedDigit().foregroundStyle(.secondary)
            Button { focused = focused == c.id ? nil : c.id } label: {
                Image(systemName: "chevron.down").rotationEffect(.degrees(focused == c.id ? 180 : 0)).frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.borderless).accessibilityLabel(L("cleanup.details")).help(L("cleanup.details"))
        }
        .padding(.vertical, DS.Space.s)
    }

    private func summary(_ c: CleanupCandidate) -> String {
        if let op = c.operation {
            // A row without a checkbox says why.
            let closed = c.cleanupClass == .potentiallyEligible && model.cleanupExecutionEnabled && !op.isExecutable
            return [L("cleanup.op.\(op.rawValue)"), closed ? L("cleanup.op.notOffered") : nil, useText(c.use)].compactMap { $0 }.joined(separator: " · ")
        }
        return c.blockers.prefix(2).map { L("cleanup.blocker.\($0.rawValue)") }.joined(separator: " · ")
    }

    private var selectionBar: some View {
        let selected = review.candidates.filter { model.cleanupSelection.contains($0.id) }
        let trash = selected.filter { $0.operation == .trashDerivedData }
        let delete = selected.filter { $0.operation == .deleteUnavailableSimulator }
        let build = selected.filter { $0.operation == .deleteBuildProducts }
        let packages = selected.filter { $0.operation == .cleanPackageCache }
        func sum(_ c: [CleanupCandidate]) -> String { Fmt.diskBytes(StorageInventoryBuilder.saturatingSum(c.compactMap(\.reclaimableUpperBytes))) }
        return VStack(alignment: .leading, spacing: DS.Space.xs) {
            HStack(alignment: .center, spacing: DS.Space.m) {
                VStack(alignment: .leading, spacing: 2) {
                    if selected.isEmpty {
                        Text(L("cleanup.selection.none"))
                    } else {
                        Text(L("cleanup.selection.count", Fmt.count(selected.count))).font(DS.Font.bodyStrong).foregroundStyle(.primary)
                        let plan = model.cleanupPlanningOnly
                        if !build.isEmpty {
                            Text(L(plan ? "cleanup.plan.selection.build" : "cleanup.selection.build", Fmt.count(build.count), sum(build)))
                        }
                        if !packages.isEmpty {
                            Text(L("cleanup.selection.packages", Fmt.count(packages.count), sum(packages)))
                        }
                        if !trash.isEmpty {
                            Text(L(plan ? "cleanup.plan.selection.trash" : "cleanup.selection.trash", Fmt.count(trash.count), sum(trash)))
                        }
                        if !delete.isEmpty {
                            Text(L(plan ? "cleanup.plan.selection.delete" : "cleanup.selection.delete", Fmt.count(delete.count), sum(delete)))
                        }
                    }
                }
                .font(DS.Font.body).foregroundStyle(.secondary)
                Spacer()
                if model.cleanupExecuting {
                    ProgressView().controlSize(.small)
                    Button(L("sim.measure.cancel")) { model.cancelCleanup() }.controlSize(.small)
                }
                if model.cleanupPlanningOnly {
                    // M7-D (D-164): no approval or run control in a planning-only build.
                    Text(L("cleanup.plan.note")).font(DS.Font.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 260, alignment: .trailing)
                } else {
                    Button(L("cleanup.review")) { confirming = true }
                        .buttonStyle(.borderedProminent)
                        .disabled(selected.isEmpty || model.cleanupExecuting)
                }
            }
        }
    }
}

struct CandidateDetail: View {
    let candidate: CleanupCandidate

    var body: some View {
        let c = candidate
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            KeyValueRow(key: L("cleanup.detail.item"), value: c.location).help(c.location)
            KeyValueRow(key: L("cleanup.detail.class"), value: L("cleanup.class.\(c.cleanupClass.rawValue)"))
            KeyValueRow(key: L("cleanup.detail.impact"), value: impactText(c))
                .help(L("sim.storage.reclaimable.help"))
            KeyValueRow(key: L("cleanup.detail.dataLoss"), value: c.dataLoss ? L("cleanup.dataLoss.yes") : L("cleanup.dataLoss.no"))
            KeyValueRow(key: L("cleanup.detail.rebuild"),
                        value: c.recreationCosts.map { L("cleanup.cost.\($0.rawValue)") }.joined(separator: ", "))
            KeyValueRow(key: L("cleanup.detail.reversibility"), value: L("cleanup.rev.\(c.reversibility.rawValue)"))
            KeyValueRow(key: L("cleanup.detail.blocking"),
                        value: c.blockers.isEmpty ? L("cleanup.blocking.none")
                            : c.blockers.map { L("cleanup.blocker.\($0.rawValue)") }.joined(separator: ", "))
            if let use = c.use {
                KeyValueRow(key: L(c.category == .packageCache ? "packages.lastDownload" : "cleanup.detail.lastUsed"),
                            value: use == .unknown ? L("cleanup.use.unknown") : c.lastUsed.map { Fmt.dateTime($0) } ?? L("cleanup.use.unknown"))
            }
            KeyValueRow(key: L("sim.storage.measuredAt"), value: c.measuredAt.map { Fmt.dateTime($0) } ?? L("storage.notMeasured"))
        }
        .padding(DS.Space.m)
        .background(DS.Palette.surfaceSunken, in: RoundedRectangle(cornerRadius: DS.Radius.control + 2, style: .continuous))
    }
}

struct ConfirmCleanupSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let planID: String
    let selected: [CleanupCandidate]
    /// The run ends early once the disk shows this much more free space.
    var goalBytes: UInt64?
    @State private var acknowledged = false
    /// Read when this sheet was displayed (M7-B.1, TD-3103); approval needs the same objects, unused since.
    @State private var reviewed: [String: CleanupEvidence]?

    var body: some View {
        let irreversible = selected.contains { $0.reversibility == .irreversible }
        let trash = selected.contains { $0.reversibility == .recoverableFromTrash }
        let simulator = selected.contains { if case .simulator = $0.target { true } else { false } }
        let build = selected.contains { $0.operation == .deleteBuildProducts }
        let packages = selected.contains { $0.operation == .cleanPackageCache }
        let unreadable = reviewed.map { r in selected.contains { r[$0.target.key] == nil } } ?? false
        // The use read for this sheet decides, not the one of the storage scan (TD-3103).
        let now = Date()
        let inUse = selected.contains { c in
            guard case .buildProducts = c.target, let e = reviewed?[c.target.key] else { return false }
            return ProjectActivity.problem(e.project, approved: e.project, at: now) != nil
        }
        let mayBeWorkedOn = selected.contains { c in
            guard c.operation != .cleanPackageCache else { return false }
            let use = reviewed?[c.target.key]?.project?.use(at: now) ?? c.use
            return use == .recent || use == .unknown
        }
        VStack(alignment: .leading, spacing: DS.Space.m) {
            Text(L("cleanup.confirm.title")).font(DS.Font.sectionHeadline).accessibilityAddTraits(.isHeader)
            ScrollView { VStack(alignment: .leading, spacing: DS.Space.m) { ForEach(selected) { c in
                HStack {
                    Image(systemName: c.reversibility == .irreversible ? "exclamationmark.triangle.fill" : "trash")
                        .foregroundStyle(c.reversibility == .irreversible ? DS.Palette.critical : .secondary)
                    VStack(alignment: .leading) {
                        Text(c.label).lineLimit(1)
                        Text(c.location).font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        if let content = reviewed?[c.target.key]?.identity.content {
                            Text(L("cleanup.confirm.content", Fmt.count(content.files), Fmt.diskBytes(content.logicalBytes),
                                   Fmt.diskBytes(content.allocatedBytes)))
                                .font(DS.Font.caption).foregroundStyle(.secondary)
                            if let kept = content.kept, kept > 0 {
                                Text(L("cleanup.confirm.kept", Fmt.count(kept))).font(DS.Font.caption).foregroundStyle(.secondary)
                            }
                        }
                        if case .packageCache(let tool, _, _, _, _, let program) = reviewed?[c.target.key]?.identity {
                            Text(L("cleanup.confirm.program", "\(tool.name) \(program.version)")).font(DS.Font.caption).foregroundStyle(.secondary)
                        }
                        if let used = reviewed?[c.target.key]?.project?.lastUsed {
                            Text(L("cleanup.confirm.lastUsed", Fmt.dateTime(used))).font(DS.Font.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Text(impactText(c)).font(DS.Font.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                }
            } }.padding(DS.Space.m) }
            .frame(maxHeight: 220).fixedSize(horizontal: false, vertical: true)
            .surface(DS.Radius.control + 2)
            if build {
                NoticeView(level: .critical, title: L("cleanup.warn.build.title"), message: L("cleanup.warn.build"))
            }
            if packages {
                NoticeView(level: .critical, title: L("cleanup.warn.packages.title"), message: L("cleanup.warn.packages"))
                NoticeView(level: .warning, title: L("cleanup.warn.packages.install.title"), message: L("cleanup.warn.packages.install"))
            }
            if simulator {
                NoticeView(level: .critical, title: L("cleanup.warn.irreversible.title"), message: L("cleanup.warn.irreversible"))
            }
            if trash { NoticeView(level: .info, title: L("cleanup.warn.trash.title"), message: L("cleanup.warn.trash")) }
            if inUse {
                NoticeView(level: .warning, title: L("cleanup.confirm.inUse.title"), message: L("cleanup.confirm.inUse"))
            } else if mayBeWorkedOn {
                NoticeView(level: .warning, title: L("cleanup.warn.use.title"), message: L("cleanup.warn.use"))
            }
            NoticeView(level: .neutral, title: L("cleanup.warn.race.title"), message: L("cleanup.warn.race"))
            if simulator {
                NoticeView(level: .info, title: L("cleanup.simulator.deferred.title"), message: L("cleanup.simulator.deferred"))
            }
            if unreadable {
                NoticeView(level: .warning, title: L("cleanup.confirm.unreadable.title"), message: L("cleanup.confirm.unreadable"))
            }
            Toggle(isOn: $acknowledged) { Text(L("cleanup.confirm.ack")).fixedSize(horizontal: false, vertical: true) }.toggleStyle(.checkbox)
            if !model.cleanupExecutionEnabled {
                Text(model.isDemo ? L("cleanup.exec.demo") : L("cleanup.exec.unavailable"))
                    .font(DS.Font.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(L("sim.measure.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(irreversible ? L("cleanup.confirm.approveIrreversible") : L("cleanup.confirm.approve")) {
                    model.executeCleanup(selected, reviewed: reviewed ?? [:], planID: planID, goalBytes: goalBytes)
                    dismiss()
                }
                .criticalApproval(ready: acknowledged && model.cleanupExecutionEnabled && reviewed != nil && !unreadable && !inUse,
                                  tint: irreversible ? DS.Palette.critical : DS.Brand.accent)
            }
        }
        .padding(DS.Space.xl)
        .frame(width: 560)
        .background(DS.Palette.canvas)
        .task {
            // Only when execution can happen at all (development gate); the review itself stays read-only.
            guard model.cleanupExecutionEnabled else { return }
            reviewed = await model.reviewCleanupEvidence(selected)
        }
    }
}

/// D-291: a project that may still be worked on is pointed out, never preselected.
@MainActor private func useText(_ u: ProjectUse?) -> String? {
    switch u {
    case .recent: L("cleanup.use.recent")
    case .unknown: L("cleanup.use.unknown")
    case .unused, nil: nil
    }
}

/// D-292: frees the space of records nothing needs any more, after the user saw how much that is.
private struct RetentionControl: View {
    @Environment(AppModel.self) private var model
    @State private var plan: CleanupRetentionPlan?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            HStack(spacing: DS.Space.s) {
                Text(L("cleanup.retention.button")).font(DS.Font.caption).foregroundStyle(.secondary)
                Button(L("cleanup.retention.lists")) { ask(.lists) }
                Button(L("cleanup.retention.history")) { ask(.history) }
            }
            .controlSize(.small).disabled(model.cleanupExecuting).help(L("cleanup.retention.help"))
            if let m = model.cleanupRetentionMessage {
                Text(m).font(DS.Font.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .confirmationDialog(L("cleanup.retention.title"), isPresented: Binding(get: { plan != nil }, set: { if !$0 { plan = nil } }), presenting: plan) { p in
            Button(L("cleanup.retention.confirm"), role: .destructive) { model.pruneCleanupRecords(p) }
            Button(L("sim.measure.cancel"), role: .cancel) {}
        } message: { p in
            Text(p.scope == .history ? L("cleanup.retention.message.history", Fmt.count(p.lists), Fmt.count(p.records), Fmt.diskBytes(p.bytes))
                 : L("cleanup.retention.message.lists", Fmt.count(p.lists), Fmt.diskBytes(p.bytes)))
        }
    }

    private func ask(_ scope: CleanupRetentionPlan.Scope) {
        Task { plan = await model.planCleanupRetention(scope) }
    }
}

struct ResultsCard: View {
    let title: String
    let results: [OperationHistory.Entry]
    var unreadable = 0
    var unreadableFolders = 0
    var retention = false

    var body: some View {
        Card {
            CardHeader(title, symbol: "clock.arrow.circlepath")
            ForEach(results) { r in
                VStack(alignment: .leading, spacing: 1) {
                    HStack {
                        Text(r.label).lineLimit(1).truncationMode(.middle).help(r.target)
                        Spacer()
                        StatusPill(level: level(r.level), text: L("cleanup.outcome.\(r.result)"), showsSymbol: false)
                    }
                    Text(detail(r)).font(DS.Font.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
            }
            if unreadable > 0 {
                Text(L("cleanup.history.unreadable", Fmt.count(unreadable))).font(DS.Font.caption).foregroundStyle(DS.Palette.warning)
            }
            if unreadableFolders > 0 {
                Text(L("cleanup.history.unreadableFolders", Fmt.count(unreadableFolders))).font(DS.Font.caption).foregroundStyle(DS.Palette.warning)
            }
            Text(L("cleanup.results.note")).font(DS.Font.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if retention { RetentionControl() }
        }
    }

    private func level(_ l: OperationHistory.Entry.Level) -> StatusLevel {
        switch l {
        case .good: .normal
        case .neutral: .neutral
        case .bad: .critical
        case .open: .warning
        }
    }

    private func detail(_ r: OperationHistory.Entry) -> String {
        var parts: [String] = []
        if Loc.has("cleanup.history.kind.\(r.kind)") { parts.append(L("cleanup.history.kind.\(r.kind)")) }
        // Only times that are in the record; the date of the file is named as such.
        if let d = r.finishedAt { parts.append(Fmt.dateTime(d)) } else if let d = r.startedAt { parts.append(L("cleanup.history.started", Fmt.dateTime(d))) }
        if let d = r.settledAt { parts.append(L("cleanup.history.settled", Fmt.dateTime(d))) }
        if let d = r.recordWrittenAt { parts.append(L("cleanup.history.recordWritten", Fmt.dateTime(d))) }
        if let s = r.removal {
            parts.append(L("cleanup.result.removed", Fmt.count(s.deleted), Fmt.count(s.failed), Fmt.count(s.skipped)))
            parts.append(L("cleanup.result.removedSize", Fmt.diskBytes(s.logicalBytes), Fmt.diskBytes(s.allocatedBytes)))
            if let t = s.rest {
                if t.left > 0 { parts.append(L("cleanup.result.left", Fmt.count(t.left), Fmt.diskBytes(t.leftBytes))) }
                if t.kept > 0 { parts.append(L("cleanup.result.kept", Fmt.count(t.kept), Fmt.diskBytes(t.keptBytes))) }
                if t.added > 0 { parts.append(L("cleanup.result.added", Fmt.count(t.added))) }
            }
        } else if let e = r.approvedBytes { parts.append(L("cleanup.result.estimate", Fmt.diskBytes(e))) }
        if let b = r.reportedBytes { parts.append(L("cleanup.history.reported", Fmt.diskBytes(b))) }
        if let d = r.observedFreeDelta { parts.append(L("cleanup.result.observed", Fmt.bytes(d))) }
        if !r.failures.isEmpty { parts.append(r.failures.map { L("cleanup.preflight.\($0.rawValue)") }.joined(separator: ", ")) }
        if let c = r.code, r.failures.isEmpty { parts.append(["cleanup.code.", "approve.reason."].map { $0 + c }.first(where: Loc.has).map { L($0) } ?? c) }
        if r.recordSaved == false { parts.append(L("cleanup.result.unsaved")) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Lightweight categories (before the first scan)

/// M19: how much the download caches of package tools take, and what can be done about each.
private struct PackageCachesCard: View {
    @Environment(AppModel.self) private var model
    let inventory: StorageInventory

    var body: some View {
        if let found = inventory.packageCaches, !found.isEmpty {
            let sorted = found.sorted { ($0.content?.allocatedBytes ?? 0, $1.id) > ($1.content?.allocatedBytes ?? 0, $0.id) }
            Card {
                CardHeader(L("packages.title"), symbol: "shippingbox")
                Text(L("packages.note")).font(DS.Font.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 0) {
                    ForEach(sorted) { f in
                        row(f)
                        if f.id != sorted.last?.id { Divider() }
                    }
                }
            }
        }
    }

    private func row(_ f: PackageCacheFinding) -> some View {
        HStack(spacing: DS.Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: DS.Space.s) {
                    Text(f.tool.name).font(DS.Font.bodyStrong)
                    let a = action(f)
                    StatusPill(level: a == "protected" ? .warning : a == "native" ? .normal : .neutral, text: L("packages.action.\(a)"), showsSymbol: false)
                        .help(L("packages.action.\(a).help"))
                }
                Text([f.tool.displayLocation, f.newest.map { L("smart.why.downloaded", Fmt.relative($0)) }].compactMap { $0 }.joined(separator: " · "))
                    .font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: DS.Space.s)
            Text(f.content.map { Fmt.diskBytes($0.allocatedBytes) } ?? L("storage.notMeasured"))
                .font(DS.Font.body).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.vertical, DS.Space.s)
        .accessibilityElement(children: .combine)
    }

    private func action(_ f: PackageCacheFinding) -> String {
        switch f.tool.support {
        case .protected: "protected"
        case .command: "command"
        case .native: !f.programFound ? "missing" : model.cleanableTools.contains(f.tool) ? "native" : "pending"
        }
    }
}

/// Caches of other tools: their own command to copy, never run by Loadvian (D-300).
private struct GuidedCleanupCard: View {
    /// Open in design reviews only.
    @State private var expanded = Showcase.isActive

    var body: some View {
        Card {
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: DS.Space.l) {
                    Text(L("guide.note")).font(DS.Font.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    ForEach(GuidedCleanup.all) { g in
                        VStack(alignment: .leading, spacing: DS.Space.xs) {
                            Text(L("guide.\(g.id)")).font(DS.Font.bodyStrong)
                            Text(L("guide.\(g.id).effect")).font(DS.Font.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            if let p = g.previewCommand {
                                Text(L("guide.preview")).font(DS.Font.label).foregroundStyle(.secondary)
                                CommandRow(command: p)
                            }
                            if let c = g.command {
                                if g.previewCommand != nil { Text(L("guide.clean")).font(DS.Font.label).foregroundStyle(.secondary) }
                                CommandRow(command: c)
                            }
                        }
                    }
                }
                .padding(.top, DS.Space.s)
            } label: {
                Text(L("guide.title")).font(DS.Font.bodyStrong)
            }
        }
    }
}

private struct CategoriesCard: View {
    let inventory: StorageInventory

    struct Row: Identifiable {
        let id: String
        let name: String
        let items: Int
        let reported: String
    }

    var body: some View {
        Card {
            CardHeader(L("storage.categories"), symbol: "folder")
            let rows = inventory.categories.map { c in
                Row(id: c.category.rawValue, name: ReasonText.storageCategory(c.category), items: c.itemCount,
                    reported: c.reportedBytes.isValid ? Fmt.diskBytes(c.reportedBytes.value) : "—")
            }
            if rows.isEmpty {
                EmptyStateView(symbol: "folder", title: L("storage.categories.empty"), message: L("storage.categories.empty.message"))
            } else {
                Table(rows) {
                    TableColumn(L("col.category")) { Text($0.name) }
                    TableColumn(L("col.items")) { Text(Fmt.count($0.items)).monospacedDigit() }.width(60)
                    TableColumn(L("col.reported")) { Text($0.reported).monospacedDigit() }.width(min: 90, ideal: 110)
                }
                .quietTable().frame(minHeight: tableHeight(rows.count))
            }
            Text(L("storage.categories.lightweight")).font(DS.Font.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Moving to the Trash frees nothing until the Trash is emptied; deleting a device frees space at once.
/// Both are upper bounds.
@MainActor func impactText(_ c: CleanupCandidate) -> String {
    guard let b = c.reclaimableUpperBytes else { return L("state.unknown") }
    switch c.operation {
    case .trashDerivedData: return L("cleanup.impact.trash", Fmt.diskBytes(b))
    case .deleteUnavailableSimulator, .deleteBuildProducts, .cleanPackageCache: return L("cleanup.impact.delete", Fmt.diskBytes(b))
    case nil: return L("sim.storage.reclaimable.value", Fmt.diskBytes(b))
    }
}

#if DEBUG
/// The approval sheet for design reviews (`Showcase`): it cannot approve, because execution is off there.
@MainActor func showcaseCleanupSheet(_ model: AppModel) -> some View {
    let review = model.cleanupReview
    return ConfirmCleanupSheet(planID: review?.planID ?? "", selected: Array((review?.candidates ?? []).prefix(2)))
}
#endif
