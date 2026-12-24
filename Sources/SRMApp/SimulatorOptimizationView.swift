import Observation
import ProviderKit
import SRMAppCore
import SRMCLI
import SRMCore
import SwiftUI

// M9: simulator optimization in the app. The page only presents `SimulatorOptimizationService`; every rule
// (approval binding, service hold, previous state, verification) lives there and is shared with the CLI.

@MainActor
@Observable
final class OptimizationModel {
    private(set) var statuses: [String: OptimizationStatus] = [:]
    private(set) var problems: [String: OptimizationRefusal.Code] = [:]
    private(set) var catalog: OptimizationCatalog?
    /// The one running operation of this app. It is never cancelled: a half-finished change would be worse.
    private(set) var running: (udid: String, phase: OptimizationPhase?)?
    private(set) var results: [String: OptimizationReport] = [:]
    private(set) var loading: Set<String> = []
    /// Simulators whose last change did not end. Known from Loadvian's records before anyone opens their details, so
    /// that nothing recommends optimizing them (S-3007).
    private(set) var unfinished: Set<String> = []

    @ObservationIgnored private let service: SimulatorOptimizationService

    init(service: SimulatorOptimizationService = .live(.live(), surface: .app)) {
        self.service = service
        if !Showcase.isActive { unfinished = service.unfinished() }
    }

    func refresh(_ udid: String) async {
        guard !Showcase.isActive else { return }
        guard running == nil, !loading.contains(udid) else { return }
        loading.insert(udid)
        defer { loading.remove(udid) }
        let service = service
        store(udid, await Task.detached(priority: .utility) { await service.status(udid: udid) }.value)
    }

    func loadCatalog() async {
        guard !Showcase.isActive else { return }
        guard catalog == nil else { return }
        let service = service
        if case .success(let c) = await Task.detached(operation: { await service.catalog() }).value { catalog = c }
    }

    func preview(_ udid: String, profile: OptimizationProfile, keeping: Set<String>) async -> Result<OptimizationPreview, OptimizationRefusal> {
        #if DEBUG
        if Showcase.isActive { return .success(ShowcaseFactory.preview(udid, profile, keeping: keeping)) }
        #endif
        let service = service
        return await Task.detached { await service.preview(udid: udid, profile: profile, keeping: keeping) }.value
    }

    func restorePreview(_ udid: String) async -> Result<OptimizationPreview, OptimizationRefusal> {
        #if DEBUG
        if Showcase.isActive { return .success(ShowcaseFactory.preview(udid, nil, keeping: [])) }
        #endif
        let service = service
        return await Task.detached { await service.restorePreview(udid: udid) }.value
    }

    /// Called only from the confirmation sheet with the preview the user approved there.
    func execute(_ approved: OptimizationPreview) {
        guard !Showcase.isActive else { return }
        guard running == nil else { return }
        let udid = approved.udid
        running = (udid, .checking)
        problems[udid] = nil
        results[udid] = nil
        let service = service
        Task {
            let r = await Task.detached(priority: .userInitiated) {
                await service.execute(approved) { phase in
                    Task { @MainActor in if self.running?.udid == udid { self.running?.phase = phase } }
                }
            }.value
            self.running = nil
            switch r {
            case .success(let report): self.results[udid] = report
            case .failure(let e): self.problems[udid] = e.code
            }
            await self.refreshKeepingProblem(udid)
        }
    }

    func recover(_ udid: String) {
        guard !Showcase.isActive else { return }
        guard running == nil else { return }
        running = (udid, nil)
        results[udid] = nil
        let service = service
        Task {
            let r = await Task.detached(priority: .userInitiated) { await service.recover(udid: udid) }.value
            self.running = nil
            self.store(udid, r)
        }
    }

    #if DEBUG
    func showcase(_ s: [String: OptimizationStatus]) {
        statuses = s
        catalog = ShowcaseFactory.catalog
    }
    #endif

    private func refreshKeepingProblem(_ udid: String) async {
        let problem = problems[udid]
        await refresh(udid)
        if let problem { problems[udid] = problem }
    }

    private func store(_ udid: String, _ r: Result<OptimizationStatus, OptimizationRefusal>) {
        unfinished = service.unfinished()
        switch r {
        case .success(let s):
            statuses[udid] = s
            problems[udid] = nil
        case .failure(let e): problems[udid] = e.code
        }
    }
}

@MainActor
enum OptimizationText {
    static func category(_ id: String) -> String {
        OptimizationProfile.reviewedCategories.contains(id) ? L("opt.category.\(id)") : id
    }

    static func effect(_ e: OptimizationEffect) -> String {
        OptimizationProfile.reviewedCategories.contains(e.id) ? L("opt.effect.\(e.id)") : e.downside
    }

    static func refusal(_ c: OptimizationRefusal.Code) -> String {
        c == .runtimeUnsupported ? L("opt.refusal.\(c.rawValue)", OptimizationCompatibility.scope) : L("opt.refusal.\(c.rawValue)")
    }

    static func level(_ s: OptimizationDeviceState) -> StatusLevel {
        switch s {
        case .optimized: .normal
        case .standard, .external, .reverted: .neutral
        case .inProgress: .info
        case .partial, .changed, .needsRecovery: .warning
        case .unknown: .unknown
        }
    }

    static func comparison(_ c: FootprintComparison) -> String {
        let amount = Fmt.bytes(c.differenceBytes.magnitude), uncertainty = Fmt.bytes(c.uncertaintyBytes)
        return c.differenceBytes >= 0 ? L("opt.memory.less", amount, uncertainty, Fmt.percent(abs(c.percent)))
            : L("opt.memory.more", amount, uncertainty, Fmt.percent(abs(c.percent)))
    }
}

/// Section of the simulator detail card.
struct SimulatorOptimizationSection: View {
    @Environment(AppModel.self) private var model
    let udid: String
    @State private var sheet: SheetKind?

    enum SheetKind: String, Identifiable {
        case optimize, restore
        var id: String { rawValue }
    }

    var body: some View {
        let o = model.optimization
        let s = o.statuses[udid]
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(spacing: DS.Space.xs) {
                Text(L("opt.title")).font(DS.Font.sectionTitle).accessibilityAddTraits(.isHeader)
                if let s { StatusPill(level: OptimizationText.level(s.state), text: L("opt.state.\(s.state.rawValue)"), showsSymbol: false) }
                Spacer()
                if o.loading.contains(udid) { ProgressView().controlSize(.small) }
                Button { Task { await o.refresh(udid) } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).disabled(model.isDemo || o.running != nil)
                    .accessibilityLabel(L("opt.refresh")).help(L("opt.refresh"))
            }
            if model.isDemo {
                caption(L("opt.demo"))
            } else {
                if let s { rows(s) }
                if let r = o.results[udid] { result(r) }
                if let p = o.problems[udid] {
                    NoticeView(level: .warning, title: L("opt.problem.title"), message: OptimizationText.refusal(p))
                }
                if let run = o.running, run.udid == udid {
                    HStack(spacing: DS.Space.s) {
                        ProgressView().controlSize(.small)
                        caption(run.phase.map { L("opt.phase.\($0.rawValue)") } ?? L("opt.phase.recovering"))
                    }
                } else {
                    actions(s)
                }
            }
        }
        .task(id: udid) { if !model.isDemo { await o.refresh(udid) } }
        .sheet(item: $sheet) { OptimizationSheet(udid: udid, kind: $0) }
    }

    private func caption(_ s: String) -> some View {
        Text(s).font(DS.Font.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func rows(_ s: OptimizationStatus) -> some View {
        caption(L("opt.state.\(s.state.rawValue).detail"))
        KeyValueRow(key: L("opt.compat"), value: [s.runtime, s.deviceFamily, L(s.runtimeVerified ? "opt.compat.verified" : "opt.compat.readOnly")]
            .compactMap { $0 }.joined(separator: " · "))
        if let p = s.profile, s.state != .standard { KeyValueRow(key: L("opt.profile"), value: L("opt.profile.\(p.rawValue)")) }
        if !s.affectedCategories.isEmpty {
            caption(L("opt.disabled") + ": " + s.affectedCategories.map(OptimizationText.category).joined(separator: ", "))
        }
        if let m = s.memory, let bytes = m.medianBytes {
            KeyValueRow(key: L("opt.memory.now"), value: Fmt.bytes(bytes) + (m.complete ? "" : " · " + L("opt.memory.incomplete")))
                .help(L("opt.memory.now.help"))
        }
        if s.state == .optimized, model.optimization.results[udid] == nil, let c = s.comparison { comparison(c) }
        if s.state == .optimized, model.optimization.results[udid] == nil, !s.comparisonObstacles.isEmpty {
            caption(noComparison(s.comparisonObstacles))
        }
    }

    @ViewBuilder private func comparison(_ c: FootprintComparison) -> some View {
        KeyValueRow(key: L("opt.memory.change"), value: OptimizationText.comparison(c)).help(L("opt.memory.change.help"))
        caption(([L("opt.quality.\(c.quality.rawValue)")] + c.caveats.map { L("opt.caveat.\($0.rawValue)") }).joined(separator: " "))
    }

    private func noComparison(_ o: [FootprintComparison.Obstacle]) -> String {
        ([L("opt.result.noComparison")] + o.map { L("opt.obstacle.\($0.rawValue)") }).joined(separator: " ")
    }

    @ViewBuilder private func result(_ r: OptimizationReport) -> some View {
        let op = r.operation.rawValue
        let title = r.outcome == .verified ? L("opt.result.verified.\(op)") : L("opt.result.\(r.outcome.rawValue)")
        let notes = [r.problem.map { L("opt.problem.\($0.rawValue)") },
                     L(r.outcome == .verified ? "opt.result.verified.\(op).detail"
                       : r.outcome == .notApplied && r.operation == .restore ? "opt.result.not_applied.restore.detail"
                       : "opt.result.\(r.outcome.rawValue).detail"),
                     r.bootStateChanged ? L("opt.result.bootStateChanged") : nil,
                     r.foreignChanges > 0 ? L("opt.result.foreignChanges", String(r.foreignChanges)) : nil,
                     r.unrestoredServices > 0 ? L("opt.result.unrestored", String(r.unrestoredServices)) : nil,
                     r.outcome == .verified && r.operation == .optimize && r.comparison == nil ? noComparison(r.comparisonObstacles) : nil]
        NoticeView(level: r.outcome == .verified ? .normal : .warning, title: title,
                   message: notes.compactMap { $0 }.joined(separator: " "))
        if let c = r.comparison { comparison(c) }
    }

    @ViewBuilder private func actions(_ s: OptimizationStatus?) -> some View {
        let o = model.optimization
        let refusal = s?.refusal.flatMap(OptimizationRefusal.Code.init(rawValue:))
        // Restoring has fewer conditions than optimizing: these do not stop it.
        let restoreAllowed = refusal.map { !$0.preventsRestore } ?? true
        HStack {
            Button { sheet = .optimize } label: { Label(L("opt.optimize"), systemImage: "wand.and.stars") }
                .disabled(s == nil || refusal != nil || o.running != nil)
            if s?.restorable == true {
                Button(L("opt.restore")) { sheet = .restore }.disabled(!restoreAllowed || o.running != nil)
            }
            if s?.state == .needsRecovery || o.results[udid]?.recoveryRequired == true {
                Button(L("opt.recover")) { o.recover(udid) }.disabled(o.running != nil).help(L("opt.recover.help"))
            }
        }
        .controlSize(.small)
        if let refusal, refusal != .recoveryNeeded { caption(OptimizationText.refusal(refusal)) }
        if let run = o.running, run.udid != udid { caption(OptimizationText.refusal(.anotherOperation)) }
    }
}

/// Choice, effects and explicit approval. What is approved is exactly the preview on screen.
private struct OptimizationSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let udid: String
    let kind: SimulatorOptimizationSection.SheetKind
    @State private var profile: OptimizationProfile = .balanced
    @State private var keep: Set<String> = []
    @State private var preview: OptimizationPreview?
    @State private var problem: OptimizationRefusal.Code?
    @State private var acknowledged = false

    private struct Choice: Equatable {
        var profile: OptimizationProfile
        var keep: Set<String>
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            Text(L(kind == .optimize ? "opt.sheet.optimize" : "opt.sheet.restore", preview?.name ?? model.optimization.statuses[udid]?.name ?? udid))
                .font(DS.Font.sectionHeadline).accessibilityAddTraits(.isHeader)
            if kind == .optimize { optimizeContent } else { restoreContent }
            if let problem { NoticeView(level: .warning, title: L("opt.problem.title"), message: OptimizationText.refusal(problem)) }
            if preview != nil {
                NoticeView(level: kind == .restore ? .warning : .info, title: L("opt.warn.\(kind.rawValue).title"),
                           message: L("opt.warn.\(kind.rawValue)"))
            }
            Toggle(isOn: $acknowledged) { Text(L(kind == .optimize ? "opt.ack.optimize" : "opt.ack.restore")).fixedSize(horizontal: false, vertical: true) }
                .toggleStyle(.checkbox).disabled(preview == nil)
            HStack {
                if preview == nil, problem == nil { ProgressView().controlSize(.small) }
                Spacer()
                Button(L("opt.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L(kind == .optimize ? "opt.approve.optimize" : "opt.approve.restore")) {
                    if let preview { model.optimization.execute(preview) }
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!acknowledged || preview == nil || model.optimization.running != nil)
            }
        }
        .padding(DS.Space.xl)
        .frame(width: 560)
        .background(DS.Palette.canvas)
        .task { await model.optimization.loadCatalog() }
        .task(id: Choice(profile: profile, keep: keep)) { await load() }
    }

    /// A changed choice invalidates the preview and the acknowledgement before the new preview is read.
    private func load() async {
        preview = nil
        problem = nil
        acknowledged = false
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        let r = kind == .optimize ? await model.optimization.preview(udid, profile: profile, keeping: keep)
            : await model.optimization.restorePreview(udid)
        guard !Task.isCancelled else { return }
        switch r {
        case .success(let p): preview = p
        case .failure(let e): problem = e.code
        }
    }

    @ViewBuilder private var optimizeContent: some View {
        Picker(L("opt.profile"), selection: $profile) {
            ForEach(OptimizationProfile.allCases, id: \.self) { Text(L("opt.profile.\($0.rawValue)")).tag($0) }
        }
        .pickerStyle(.segmented)
        Text(L("opt.profile.\(profile.rawValue).detail")).font(DS.Font.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        if let c = model.optimization.catalog {
            let effects = SimulatorOptimizationService.effects(profile.target(in: c), c)
            Text(L("opt.effects.title")).font(DS.Font.sectionTitle).accessibilityAddTraits(.isHeader)
            Text(L("opt.effects.note")).font(DS.Font.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    ForEach(effects) { e in
                        Toggle(isOn: Binding(get: { !keep.contains(e.id) }, set: { off in
                            if off { keep.remove(e.id) } else { keep.insert(e.id) }
                        })) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(OptimizationText.category(e.id))
                                Text(OptimizationText.effect(e)).font(DS.Font.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(DS.Space.m)
            }
            .frame(height: 250)
            .surface(DS.Radius.control + 2)
        }
    }

    @ViewBuilder private var restoreContent: some View {
        if preview != nil { Text(L("opt.restore.previous")).fixedSize(horizontal: false, vertical: true) }
    }
}

#if DEBUG
/// The approval sheet for design reviews (`Showcase`).
@MainActor func showcaseOptimizationSheet(_ udid: String, restore: Bool) -> some View {
    OptimizationSheet(udid: udid, kind: restore ? .restore : .optimize)
}
#endif
