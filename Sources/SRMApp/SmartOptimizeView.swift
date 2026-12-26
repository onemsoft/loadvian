import AdvisorKit
import SRMAppCore
import SRMCLI
import StorageKit
import SwiftUI

// v1.4.0 M15-C: Smart Optimize. The app proposes, the user changes and approves, the existing executor cleans one by one and the
// result says what the disk really shows. The plan itself has no authority.

/// The goals offered; `custom` uses the number the user typed.
enum SmartGoalChoice: Hashable {
    case recommended
    case gigabytes(Int)
    case custom

    static let all: [SmartGoalChoice] = [.recommended, .gigabytes(5), .gigabytes(10), .gigabytes(20), .custom]
}

struct SmartOptimizePage: View {
    @Environment(AppModel.self) private var model
    let review: CleanupReview
    let back: () -> Void
    @State private var confirming = false
    @State private var focused: String?

    var body: some View {
        let plan = model.smartPlan(review)
        Page(title: L("smart.title"), subtitle: L(model.cleanupPlanningOnly ? "smart.subtitle.plan" : "smart.subtitle")) {
            HStack(spacing: DS.Space.m) {
                CleanupGatePill()
                Button(action: back) { Label(L("cleanup.back"), systemImage: "chevron.left") }.keyboardShortcut(.cancelAction)
            }
        } content: {
            if model.cleanupExecuting { ProgressCard() }
            if !model.isDemo && !model.cleanupResults.isEmpty {
                RunSummaryCard(summary: CleanupRunSummary(model.cleanupResults, goalBytes: model.cleanupRunGoal))
                ResultsCard(title: L("cleanup.results"), results: model.cleanupResults.map(OperationHistory.Entry.init))
            }
            GoalCard(plan: plan)
            if plan.status == .staleEvidence {
                NoticeView(level: .warning, title: L("smart.stale.title"), message: L("smart.stale.message"))
            }
            picks(plan)
            if !plan.manualChoices.isEmpty { manual(plan) }
            StaysCard(excluded: plan.excluded.filter { !$0.reason.allowsManualChoice })
            Card {
                actionBar(plan)
                if let p = model.cleanupProblem { NoticeView(level: .warning, title: p) }
            }
        }
        // A new goal or a new scan starts from the proposal; the user's own changes stay until then.
        .onAppear { select(plan) }
        .onChange(of: model.smartGoal) { select(model.smartPlan(review)) }
        .onChange(of: review.planID) { select(model.smartPlan(review)) }
        .onDisappear { model.cleanupSelection = [] }
        .sheet(isPresented: Binding(get: { confirming && !model.cleanupPlanningOnly }, set: { confirming = $0 })) {
            ConfirmCleanupSheet(planID: review.planID, selected: ordered(plan), goalBytes: plan.goalBytes)
        }
    }

    private func select(_ plan: SpacePlan) { model.cleanupSelection = Set(plan.picks.map(\.id)) }

    /// What is selected now, in the order of the plan.
    private func ordered(_ plan: SpacePlan) -> [CleanupCandidate] {
        (plan.picks.map(\.candidate) + plan.manualChoices.map(\.candidate)).filter { model.cleanupSelection.contains($0.id) }
    }

    @ViewBuilder private func picks(_ plan: SpacePlan) -> some View {
        Card {
            CardHeader(L("smart.picks"), help: L("smart.picks.help"))
            if plan.picks.isEmpty {
                Text(L("smart.picks.none")).font(DS.Font.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 0) {
                    ForEach(plan.picks) { p in
                        row(p.candidate, detail: why(p.candidate))
                        if p.id != plan.picks.last?.id { Divider() }
                    }
                }
            }
        }
    }

    private func manual(_ plan: SpacePlan) -> some View {
        Card {
            CardHeader(L("smart.manual"), help: L("smart.manual.help"))
            VStack(spacing: 0) {
                ForEach(plan.manualChoices.prefix(20)) { e in
                    row(e.candidate, detail: [L("smart.reason.\(e.reason.rawValue)"), cost(e.candidate)].joined(separator: " · "),
                        warning: e.reason == .recentlyUsed || e.reason == .useUnknown)
                    if e.id != plan.manualChoices.prefix(20).last?.id { Divider() }
                }
            }
            if plan.manualChoices.count > 20 {
                Text(L("cleanup.more", Fmt.count(plan.manualChoices.count - 20))).font(DS.Font.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func row(_ c: CleanupCandidate, detail: String, warning: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DS.Space.m) {
                Toggle("", isOn: Binding(get: { model.cleanupSelection.contains(c.id) }, set: { model.setCleanupSelected(c, $0, in: review) }))
                    .labelsHidden().toggleStyle(.checkbox).disabled(model.cleanupExecuting)
                    .accessibilityLabel(L("cleanup.select", c.label)).accessibilityHint(detail)
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.label).font(DS.Font.bodyStrong).lineLimit(1).truncationMode(.middle)
                    HStack(spacing: DS.Space.xs) {
                        if warning {
                            Image(systemName: "exclamationmark.triangle").foregroundStyle(DS.Palette.warning).accessibilityHidden(true)
                        }
                        Text(detail).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(DS.Font.caption)
                }
                Spacer(minLength: DS.Space.s)
                Text(c.reclaimableUpperBytes.map { L("smart.upTo", Fmt.diskBytes($0)) } ?? L("state.unknown"))
                    .font(DS.Font.body).monospacedDigit().foregroundStyle(.secondary)
                Button { focused = focused == c.id ? nil : c.id } label: {
                    Image(systemName: "chevron.down").rotationEffect(.degrees(focused == c.id ? 180 : 0)).frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.borderless).accessibilityLabel(L("cleanup.details") + ", " + c.label).help(L("cleanup.details"))
            }
            .padding(.vertical, DS.Space.s)
            if focused == c.id { CandidateDetail(candidate: c).padding(.bottom, DS.Space.s) }
        }
    }

    private func why(_ c: CleanupCandidate) -> String {
        [c.lastUsed.map { L(c.operation == .cleanPackageCache ? "smart.why.downloaded" : "smart.why.unused", Fmt.relative($0)) }, cost(c)].compactMap { $0 }.joined(separator: " · ")
    }

    private func cost(_ c: CleanupCandidate) -> String {
        L("cleanup.cost.\((c.recreationCosts.contains(.coldBuild) ? .coldBuild : c.recreationCosts.first ?? .unknown).rawValue)")
    }

    private func actionBar(_ plan: SpacePlan) -> some View {
        let selected = ordered(plan)
        let proposal = Set(plan.picks.map(\.id))
        return HStack(alignment: .center, spacing: DS.Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(selected.isEmpty ? L("smart.selected.none")
                     : L("smart.selected", Fmt.count(selected.count), Fmt.diskBytes(CleanupReview.upperBytes(selected))))
                    .font(DS.Font.bodyStrong)
                Text(L("smart.selected.note")).font(DS.Font.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if model.cleanupSelection != proposal, !proposal.isEmpty, !model.cleanupExecuting {
                Button(L("smart.restore")) { select(plan) }
            }
            if model.cleanupPlanningOnly {
                // No approval or run control while cleanup is not released (D-164, D-290).
                Text(L("cleanup.plan.note")).font(DS.Font.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 280, alignment: .trailing)
            } else {
                Button(L("cleanup.review")) { confirming = true }
                    .buttonStyle(.borderedProminent).disabled(selected.isEmpty || model.cleanupExecuting)
            }
        }
    }
}

/// The goal, what the proposal covers and how it relates to everything that was measured here.
private struct GoalCard: View {
    @Environment(AppModel.self) private var model
    let plan: SpacePlan

    var body: some View {
        @Bindable var model = model
        Card {
            CardHeader(title: L("smart.goal"), help: L("smart.goal.help")) {
                if model.smartChoice == .custom {
                    HStack(spacing: DS.Space.xs) {
                        TextField(L("smart.goal.custom"), value: $model.smartCustomGigabytes, format: .number.precision(.fractionLength(0...1)).locale(Loc.locale))
                            .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 72)
                            .accessibilityLabel(L("smart.goal.custom"))
                        Text("GB").font(DS.Font.body).foregroundStyle(.secondary)
                    }
                }
                Picker(L("smart.goal"), selection: $model.smartChoice) {
                    ForEach(SmartGoalChoice.all, id: \.self) { Text(title($0)).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            .disabled(model.cleanupExecuting)
            VStack(alignment: .leading, spacing: 2) {
                Text(plan.picks.isEmpty ? L("smart.nothing") : L("smart.headline", Fmt.diskBytes(plan.pickedUpperBytes))).font(DS.Font.metric)
                Text(status).font(DS.Font.body).foregroundStyle(plan.status == .belowGoal ? DS.Palette.warning : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            let areas = segments
            if areas.contains(where: { $0.value > 0 }) {
                CapacityBar(segments: areas, total: areas.map(\.value).reduce(0, +), valueText: { Fmt.diskBytes(UInt64($0)) })
            }
        }
    }

    private func title(_ c: SmartGoalChoice) -> String {
        switch c {
        case .recommended: L("smart.goal.recommended")
        case .gigabytes(let n): "\(n) GB"
        case .custom: L("smart.goal.custom")
        }
    }

    private var status: String {
        switch plan.status {
        case .ready where plan.exceedsGoal: L("smart.status.exceeds", Fmt.diskBytes(plan.goalBytes))
        case .ready: plan.goalBytes.map { L("smart.status.goal", Fmt.diskBytes($0)) } ?? L("smart.status.recommended")
        case .belowGoal: L("smart.status.below", Fmt.diskBytes(plan.pickedUpperBytes), Fmt.diskBytes(plan.goalBytes))
        case .nothingSuitable: L("smart.status.nothing")
        case .staleEvidence: L("smart.stale.title")
        }
    }

    private var segments: [CapacityBar.Segment] {
        func sum(_ c: [SpacePlan.Excluded]) -> Double { Double(CleanupReview.upperBytes(c.map(\.candidate))) }
        func size(_ c: [SpacePlan.Excluded]) -> Double { c.compactMap(\.candidate.allocatedBytes).reduce(0) { $0 + Double($1) } }
        return [
            .init(id: "picked", label: L("smart.area.picked"), value: Double(plan.pickedUpperBytes), color: DS.Palette.series1),
            .init(id: "manual", label: L("smart.area.manual"), value: sum(plan.manualChoices), color: DS.Palette.series2),
            .init(id: "stays", label: L("smart.area.stays"), value: size(plan.excluded.filter { !$0.reason.allowsManualChoice }), color: DS.Palette.seriesCached),
        ]
    }
}

/// Everything that is not selectable, by reason.
private struct StaysCard: View {
    let excluded: [SpacePlan.Excluded]

    var body: some View {
        if !excluded.isEmpty {
            Card {
                CardHeader(L("smart.stays"), help: L("smart.stays.help"))
                ForEach(SpaceExclusion.allCases.filter { r in excluded.contains { $0.reason == r } }, id: \.self) { reason in
                    let items = excluded.filter { $0.reason == reason }
                    let bytes = items.compactMap(\.candidate.allocatedBytes)
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: DS.Space.xs) {
                            Text(L("smart.reason.\(reason.rawValue).why")).font(DS.Font.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            ForEach(items.prefix(8)) { e in
                                HStack(alignment: .firstTextBaseline) {
                                    Text(e.candidate.label).lineLimit(1).truncationMode(.middle).help(e.candidate.location)
                                    if !e.candidate.blockers.isEmpty {
                                        Text(e.candidate.blockers.prefix(2).map { L("cleanup.blocker.\($0.rawValue)") }.joined(separator: " · "))
                                            .foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer()
                                    Text(e.candidate.allocatedBytes.map { Fmt.diskBytes($0) } ?? L("storage.notMeasured"))
                                        .monospacedDigit().foregroundStyle(.secondary)
                                }
                                .font(DS.Font.caption)
                                .accessibilityElement(children: .combine)
                            }
                            if items.count > 8 {
                                Text(L("cleanup.more", Fmt.count(items.count - 8))).font(DS.Font.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.leading, DS.Space.m).padding(.vertical, DS.Space.xs)
                    } label: {
                        HStack {
                            Text(L("smart.reason.\(reason.rawValue)")).font(DS.Font.body)
                            Text(Fmt.count(items.count)).font(DS.Font.caption).foregroundStyle(.secondary)
                            Spacer()
                            // Sum of the measured ones; an unmeasured item is not counted as zero.
                            Text(bytes.isEmpty ? L("storage.notMeasured")
                                 : (bytes.count == items.count ? "" : "≥ ") + Fmt.diskBytes(StorageInventoryBuilder.saturatingSum(bytes)))
                                .font(DS.Font.body).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}

private struct ProgressCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card {
            HStack(spacing: DS.Space.m) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.cleanupProgress.map { L("smart.progress", Fmt.count($0.item), Fmt.count($0.of)) } ?? L("smart.progress.checking"))
                        .font(DS.Font.bodyStrong)
                    if let p = model.cleanupProgress { Text(p.label).font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                }
                Spacer()
                Button(L("sim.measure.cancel")) { model.cancelCleanup() }
            }
            .accessibilityElement(children: .contain)
        }
    }
}

/// Estimate, removed size and the change of the free space, side by side and never mixed.
struct RunSummaryCard: View {
    let summary: CleanupRunSummary

    var body: some View {
        let s = summary
        let incomplete = s.deleted < s.items && (s.deleted > 0 || s.partial > 0 || s.unsettled > 0)
        Card {
            CardHeader(title: L("smart.result")) {
                StatusPill(level: incomplete ? .warning : s.deleted > 0 ? .normal : .neutral,
                           text: incomplete ? L("smart.result.incomplete") : s.deleted > 0 ? L("smart.result.done") : L("smart.result.none"),
                           showsSymbol: false)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: DS.Space.l, alignment: .topLeading)], alignment: .leading, spacing: DS.Space.m) {
                tile(L("smart.result.planned"), s.plannedUpperBytes.map { L("smart.upTo", Fmt.diskBytes($0)) } ?? L("state.unknown"))
                tile(L("smart.result.removed"), Fmt.diskBytes(s.removedBytes))
                tile(L("smart.result.observed"), s.observedFreeDelta.map { Fmt.bytes($0) } ?? L("smart.result.unmeasured"))
                if let g = s.goalBytes { tile(L("smart.goal"), Fmt.diskBytes(g)) }
            }
            if let o = s.goalOutcome {
                HStack(spacing: DS.Space.s) {
                    StatusPill(level: o == .reached ? .normal : o == .missed ? .warning : .neutral, text: L("smart.goal.\(o.rawValue).pill"), showsSymbol: false)
                    Text(L("smart.goal.\(o.rawValue)")).font(DS.Font.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                Text(L("smart.gain.\(s.gain.rawValue)"))
                Text(L("smart.result.counts", Fmt.count(s.deleted), Fmt.count(s.partial), Fmt.count(s.untouched), Fmt.count(s.unsettled)))
                if s.needsRecovery { Text(L("smart.result.recovery")).foregroundStyle(DS.Palette.warning) }
            }
            .font(DS.Font.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func tile(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(DS.Font.label).foregroundStyle(.secondary)
            Text(value).font(DS.Font.metricSmall).lineLimit(1).minimumScaleFactor(0.7)
        }
        .accessibilityElement(children: .combine)
    }
}
