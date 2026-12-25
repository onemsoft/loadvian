import SRMAppCore
import SRMCLI
import SRMCore
import StorageKit
import SwiftUI

// M21 (TD-4021): one question for one simulator, runtime image or folder. Where the release gate is closed there is no button that
// leads here (D-164).

extension AppModel {
    /// What a button may offer. The service, the gate and the evidence are read again for the question and for the run.
    var maintenanceOffer: MaintenanceGate {
        if isDemo { return MaintenanceGate(reset: false, runtimeRemoval: false) }
        return .current(service: Self.cleanupTestHome.map { _ in CleanupServiceState(namespace: .test, executionAvailable: false) })
    }

    var artifactOffer: ArtifactGate { isDemo ? ArtifactGate(released: []) : .current(testHome: Self.cleanupTestHome) }

    func approvalDesk() async -> ApprovalDesk? {
        guard !isDemo, !Showcase.isActive else { return nil }
        let coordination = cleanupCoordination(), book = singleApprovals
        return await Task.detached(priority: .userInitiated) { await ApprovalDesk.live(.live(), coordination: coordination, testHome: Self.cleanupTestHome, approvals: book) }.value
    }

    /// One after another with every cleanup and recovery. Nil: another cleanup runs.
    func runApproved(_ reading: ApprovalReading, at desk: ApprovalDesk) async -> ApprovedResult? {
        await withCheckedContinuation { c in
            let started = cleanupSequence.clean {
                self.cleanupExecuting = true
                let r = await Task.detached(priority: .userInitiated) { await desk.run(reading) }.value
                self.cleanupExecuting = false
                self.adviceFacts.storage = nil
                c.resume(returning: r)
            } then: {
                self.reconcileCleanupOperations()
            }
            if !started { c.resume(returning: nil) }
        }
    }
}

struct ApprovalSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let target: ApprovalTarget
    @State private var desk: ApprovalDesk?
    @State private var reading: ApprovalReading?
    @State private var acknowledged = false
    @State private var running = false
    @State private var result: ApprovedResult?
    @State private var busy = false
    /// Read again after a refusal: the approval was used up.
    @State private var round = 0

    init(target: ApprovalTarget, reading: ApprovalReading? = nil) {
        self.target = target
        _reading = State(initialValue: reading)
    }

    private var kind: String {
        switch target {
        case .reset: "reset"
        case .removeRuntime: "runtime"
        case .artifact: "artifact"
        case .leftover: "leftover"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            Text(L("approve.\(kind).title")).font(DS.Font.sectionHeadline).accessibilityAddTraits(.isHeader)
            if let reading {
                facts(reading.evidence).padding(DS.Space.m).frame(maxWidth: .infinity, alignment: .leading).surface(DS.Radius.control + 2)
                if let result {
                    outcome(result)
                } else if reading.blockers.isEmpty {
                    NoticeView(level: .critical, title: L("approve.irreversible"), message: L("approve.\(kind).loss"))
                    NoticeView(level: .neutral, title: L("approve.race.title"), message: L("approve.race"))
                    Toggle(isOn: $acknowledged) { Text(L("approve.ack")).fixedSize(horizontal: false, vertical: true) }.toggleStyle(.checkbox).disabled(running)
                } else {
                    NoticeView(level: .warning, title: L("cleanup.confirm.unreadable.title"), message: reading.blockers.map(Self.reason).joined(separator: "\n"))
                }
                if busy { Text(L("approve.busy")).font(DS.Font.caption).foregroundStyle(.secondary) }
            } else {
                LoadingStateView(text: L("approve.reading"))
            }
            HStack {
                if running { ProgressView().controlSize(.small); Text(L("approve.running")).font(DS.Font.caption).foregroundStyle(.secondary) }
                Spacer()
                Button(result == nil ? L("sim.measure.cancel") : L("sim.detail.close")) { dismiss() }.keyboardShortcut(.cancelAction).disabled(running)
                if let reading, result == nil, reading.canApprove {
                    Button(L("approve.\(kind).button")) { approve(reading) }
                        .criticalApproval(ready: acknowledged && !running)
                } else if case .refused = result {
                    Button(L("approve.again")) { (result, reading, acknowledged) = (nil, nil, false); round += 1 }
                }
            }
        }
        .padding(DS.Space.l)
        .frame(width: 520)
        .interactiveDismissDisabled(running)
        .task(id: round) {
            guard reading == nil else { return }
            let (d, t) = (await model.approvalDesk(), target)
            desk = d
            let r = await Task.detached(priority: .userInitiated) { await d?.read(t) }.value
            reading = r ?? ApprovalReading.unavailable(t)
        }
    }

    private func approve(_ r: ApprovalReading) {
        guard let desk else { return }
        (running, busy) = (true, false)
        Task {
            let o = await model.runApproved(r, at: desk)
            running = false
            if let o { result = o } else { busy = true }
        }
    }

    @ViewBuilder private func facts(_ e: ApprovalReading.Evidence) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            switch e {
            case .maintenance(let p):
                if let d = p.device {
                    KeyValueRow(key: L("approve.fact.simulator"), value: d.name)
                    KeyValueRow(key: L("approve.fact.runtime"), value: d.runtime.split(separator: ".").last.map(String.init) ?? d.runtime)
                    KeyValueRow(key: "UDID", value: d.udid)
                }
                if let r = p.runtime {
                    KeyValueRow(key: L("approve.fact.runtime"), value: ([r.runtimeIdentifier.split(separator: ".").last.map(String.init), r.build] as [String?]).compactMap { $0 }.joined(separator: " · "))
                    KeyValueRow(key: L("approve.fact.image"), value: r.imageID)
                }
                if let b = p.reportedBytes {
                    KeyValueRow(key: L("approve.fact.reported"), value: L("smart.upTo", Fmt.diskBytes(b)))
                    Text(L("approve.fact.reported.note")).font(DS.Font.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            case .artifact(let r):
                KeyValueRow(key: L("approve.fact.folder"), value: r.target.path)
                if let c = r.identity?.content { KeyValueRow(key: L("approve.fact.content"), value: L("cleanup.confirm.content", Fmt.count(c.files), Fmt.diskBytes(c.logicalBytes), Fmt.diskBytes(c.allocatedBytes))) }
            case .leftover(let l):
                KeyValueRow(key: L("approve.fact.folder"), value: l.target.path)
                KeyValueRow(key: L("approve.fact.location"), value: l.location)
                if let c = l.now?.content {
                    KeyValueRow(key: L("approve.fact.content"), value: L("cleanup.confirm.content", Fmt.count(c.files), Fmt.diskBytes(c.logicalBytes), Fmt.diskBytes(c.allocatedBytes)))
                    if let kept = c.kept, kept > 0 { Text(L("cleanup.confirm.kept", Fmt.count(kept))).font(DS.Font.caption).foregroundStyle(.secondary) }
                }
            case .missing: Text(L("approve.reason.not_found")).font(DS.Font.body).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func outcome(_ r: ApprovedResult) -> some View {
        switch r {
        case .done(let before, let after):
            // Free space of the disk, read before and after; other programs change it too.
            let space = before.flatMap { b in after.map { $0 >= b ? L("approve.result.freed", Fmt.diskBytes($0 - b)) : L("approve.result.notFreed") } }
            NoticeView(level: .normal, title: L("approve.result.done"), message: space ?? L("approve.result.notFreed"))
        case .refused(let c): NoticeView(level: .warning, title: L("approve.result.refused"), message: Self.reason(c))
        case .left(_, let location): NoticeView(level: .warning, title: L("approve.result.left"), message: L("approve.result.left.message", location))
        case .uncertain: NoticeView(level: .critical, title: L("approve.result.uncertain"), message: L("approve.result.uncertain.message"))
        }
    }

    /// A code without a text of its own is shown as it is, never hidden.
    static func reason(_ code: String) -> String {
        for prefix in ["approve.reason.", "sim.runtimes.why."] {
            let t = L(prefix + code)
            if t != prefix + code { return t }
        }
        return L("approve.reason.other", code)
    }
}

/// Build output in the projects of the last search, for the kinds that may be removed. Not on the page while there is none.
struct ArtifactsCard: View {
    @Environment(AppModel.self) private var model
    let projects: [String]
    @State private var asking: ApprovalTarget?
    @State private var targets: [ArtifactTarget] = []

    var body: some View {
        Group {
            if !targets.isEmpty {
                Card {
                    CardHeader(L("approve.artifacts.title"), symbol: "hammer", help: L("approve.artifacts.help"))
                    ForEach(targets) { t in
                        HStack {
                            Text(t.path).font(DS.Font.body).lineLimit(1).truncationMode(.middle).help(t.path)
                            Spacer()
                            Button(L("approve.artifact.ask")) { asking = .artifact(t) }.disabled(model.cleanupExecuting)
                                .accessibilityLabel(L("approve.artifact.ask") + " " + t.path)
                        }
                    }
                }
            }
        }
        .sheet(item: $asking, onDismiss: { Task { await find() } }) { ApprovalSheet(target: $0) }
        .task(id: projects) { await find() }
    }

    private func find() async {
        let (gate, all) = (model.artifactOffer, projects)
        targets = await Task.detached(priority: .utility) { all.flatMap(ArtifactRecognizer.targets).filter(gate.permits) }.value
    }
}

#if DEBUG
/// The question for design reviews (`Showcase`): there is no desk behind it, so its button does nothing.
@MainActor func showcaseApproval(_ kind: String) -> some View {
    let udid = ShowcaseFactory.udid(1)
    let plan = MaintenancePlan.sample(udid: udid, name: "Demo iPhone")
    var r = ApprovalReading.sample(.reset(udid: udid), .maintenance(plan))
    if kind == "approve-artifact" {
        let t = ArtifactTarget(provider: .nextJS, project: "/Users/demo/Shop", container: "/Users/demo/Shop", name: ".next")
        r = .sample(.artifact(t), .leftover(ArtifactLeftover.sample(t)))
    }
    if kind == "approve-blocked" { r = .unavailable(r.target); r.evidence = .maintenance(plan); r.blockers = ["not_shut_down", "build_running"] }
    return ApprovalSheet(target: r.target, reading: r)
}
#endif
