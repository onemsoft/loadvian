import AppKit
import HostIntelKit
import SRMAppCore
import SRMCore
import SwiftUI

// M19 (D-289 item 6): the user can ask an open app to quit, the ordinary way. The app may ask to save or refuse. Loadvian never
// forces it, never signals a process and never does this on its own.

@MainActor @Observable
final class OpenAppsModel {
    struct Row: Identifiable, Equatable {
        var id: Int32
        var name: String
        var assessment: QuitAssessment
    }

    struct Outcome: Equatable {
        enum Result: String { case quit, stillOpen, changed, notSent }
        var name: String
        var result: Result
        /// What the app used before; an estimate of the gain, not a measurement of it.
        var bytesBefore: UInt64?
        /// Memory in use on the whole Mac, before and a few seconds after.
        var usedBefore: UInt64?
        var usedAfter: UInt64?
    }

    var rows: [Row] = []
    var quitting: Int32?
    var outcome: Outcome?

    private nonisolated static func table() -> ([Int32: ProcessRecord], UInt32) {
        let probe = DarwinProcessProbe()
        guard case .success(let pids) = probe.listPIDs() else { return ([:], probe.currentUID) }
        var out: [Int32: ProcessRecord] = [:]
        for p in pids { if case .record(let r) = probe.read(pid: p) { out[p] = r } }
        return (out, probe.currentUID)
    }

    private static func open(_ a: NSRunningApplication) -> OpenApp {
        OpenApp(pid: a.processIdentifier, bundleIdentifier: a.bundleIdentifier, bundlePath: a.bundleURL?.resolvingSymlinksInPath().path,
                category: a.bundleURL.flatMap { Bundle(url: $0) }?.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String)
    }

    func refresh() async {
        guard !Showcase.isActive else { return }
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier != getpid() }
        let (table, uid) = await Task.detached(priority: .utility) { Self.table() }.value
        rows = apps.map { Row(id: $0.processIdentifier, name: $0.localizedName ?? "", assessment: QuitPolicy.assess(Self.open($0), processes: table, currentUID: uid)) }
            .sorted { ($0.assessment.memoryBytes ?? 0, $1.name) > ($1.assessment.memoryBytes ?? 0, $0.name) }
    }

    /// Called only from the confirmation the user pressed.
    func quit(_ row: Row, used: @escaping () -> UInt64?) {
        guard quitting == nil, !Showcase.isActive else { return }
        quitting = row.id
        Task {
            var o = Outcome(name: row.name, result: .changed, bytesBefore: row.assessment.memoryBytes, usedBefore: used())
            let (table, uid) = await Task.detached(priority: .userInitiated) { Self.table() }.value
            // The same process as shown, and still nothing that speaks against it.
            if let app = NSRunningApplication(processIdentifier: row.id), !app.isTerminated {
                let now = QuitPolicy.assess(Self.open(app), processes: table, currentUID: uid)
                if now.refusal == nil, now.identity != nil, now.identity == row.assessment.identity {
                    o.result = app.terminate() ? .stillOpen : .notSent
                    if o.result == .stillOpen {
                        for _ in 0..<60 where !app.isTerminated { try? await Task.sleep(for: .milliseconds(500)) }
                        if app.isTerminated {
                            o.result = .quit
                            try? await Task.sleep(for: .seconds(4))
                            o.usedAfter = used()
                        }
                    }
                }
            }
            outcome = o
            quitting = nil
            await refresh()
        }
    }
}

struct OpenAppsCard: View {
    @Environment(AppModel.self) private var model
    @State private var asking: OpenAppsModel.Row?
    @State private var all = Showcase.isActive

    var body: some View {
        let m = model.openApps
        let shown = m.rows.filter { all || $0.assessment.refusal == nil }
        Card {
            CardHeader(title: L("quit.title"), help: L("quit.help")) {
                Toggle(L("quit.showAll"), isOn: $all).toggleStyle(.checkbox).font(DS.Font.caption)
            }
            Text(L(model.reading?.pressure == .normal ? "quit.note.normal" : "quit.note")).font(DS.Font.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let o = m.outcome { result(o) }
            if shown.isEmpty { Text(L("quit.none")).font(DS.Font.body).foregroundStyle(.secondary) }
            VStack(spacing: 0) {
                ForEach(shown.prefix(all ? 40 : 8)) { r in
                    row(r, m)
                    if r.id != shown.prefix(all ? 40 : 8).last?.id { Divider() }
                }
            }
        }
        .task {
            while !Task.isCancelled {
                if model.isVisible { await m.refresh() }
                try? await Task.sleep(for: .seconds(model.reading?.pressure == .normal ? 15 : 30))
            }
        }
        .confirmationDialog(L("quit.confirm.title", asking?.name ?? ""), isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { r in
            Button(L("quit.confirm.button")) { m.quit(r) { model.reading?.memory?.usedBytes } }
            Button(L("sim.measure.cancel"), role: .cancel) {}
        } message: { _ in Text(L("quit.confirm.message")) }
    }

    private func row(_ r: OpenAppsModel.Row, _ m: OpenAppsModel) -> some View {
        HStack(spacing: DS.Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(r.name).font(DS.Font.body).lineLimit(1)
                if let why = r.assessment.refusal { Text(L("quit.refusal.\(why.rawValue)")).font(DS.Font.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Text(r.assessment.memoryBytes.map { "≥ " + Fmt.bytes($0) } ?? "—").font(DS.Font.body).monospacedDigit().foregroundStyle(.secondary).help(L("quit.memory.help"))
            if m.quitting == r.id { ProgressView().controlSize(.small) }
            else if r.assessment.refusal == nil {
                Button(L("quit.button")) { asking = r }.disabled(m.quitting != nil).accessibilityLabel(L("quit.button") + ", " + r.name)
            }
        }
        .padding(.vertical, DS.Space.s)
    }

    private func result(_ o: OpenAppsModel.Outcome) -> some View {
        var parts: [String] = []
        if o.result == .quit {
            if let b = o.bytesBefore { parts.append(L("quit.result.before", Fmt.bytes(b))) }
            if let a = o.usedBefore, let b = o.usedAfter { parts.append(L("quit.result.measured", Fmt.bytes(a), Fmt.bytes(b))) }
        }
        return NoticeView(level: o.result == .quit ? .info : .warning, title: L("quit.result.\(o.result.rawValue)", o.name), message: parts.joined(separator: " "))
    }
}
