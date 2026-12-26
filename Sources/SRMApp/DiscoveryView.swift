import AdvisorKit
import AppKit
import SRMAppCore
import SRMCLI
import SRMCore
import StorageKit
import SwiftUI

// M19: what lies in the folders the user added. Loadvian shows, explains and opens the Finder; it deletes nothing here.

@MainActor @Observable
final class DiscoveryModel {
    private static let key = "discovery.folders"
    var folders: [String] = Showcase.isActive ? [] : UserDefaults.standard.stringArray(forKey: DiscoveryModel.key) ?? []
    var result: DiscoveryRun.Result?
    var running = false
    var problem: String?
    /// Asked anew for every run: comparing reads the contents of files.
    var compareContents = false
    @ObservationIgnored private var task: Task<Void, Never>?

    func addFolders() {
        guard !Showcase.isActive else { return }
        let panel = NSOpenPanel()
        (panel.canChooseDirectories, panel.canChooseFiles, panel.allowsMultipleSelection) = (true, false, true)
        panel.prompt = L("discover.add")
        guard panel.runModal() == .OK else { return }
        problem = nil
        for u in panel.urls {
            switch DiscoveryFolder.check(u.path, home: StorageRootResolver().homeDirectory) {
            case .success(let p): folders = DiscoveryFolder.outermost(folders + [p])
            case .failure(let e): problem = L("discover.problem.\(e.rawValue)", u.lastPathComponent)
            }
        }
        save()
    }

    /// The folder where an AI tool keeps temporary work, while it is not in the list.
    var suggestion: String? {
        guard !Showcase.isActive, let f = AITemporaryWork.folder() else { return nil }
        return folders.contains { f == $0 || f.hasPrefix($0 + "/") } ? nil : f
    }

    func add(_ folder: String) {
        guard case .success(let p) = DiscoveryFolder.check(folder, home: StorageRootResolver().homeDirectory) else { return }
        folders = DiscoveryFolder.outermost(folders + [p])
        save()
    }

    func remove(_ folder: String) {
        folders.removeAll { $0 == folder }
        result = nil
        save()
    }

    private func save() { UserDefaults.standard.set(folders, forKey: Self.key) }

    func start() {
        guard !running, !folders.isEmpty, !Showcase.isActive else { return }
        (running, problem) = (true, nil)
        var options = DiscoveryOptions()
        options.findDuplicates = compareContents
        if compareContents { options.maxSeconds = 600 }
        let (paths, chosen) = (folders, options)
        task = Task {
            let work = Task.detached(priority: .utility) {
                DiscoveryRun.run(paths, options: chosen, environment: .live(runner: ProcessCommandRunner()), now: Date()) { Task.isCancelled }
            }
            let r = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            running = false
            compareContents = false
            switch r {
            case .success(let v):
                result = v
                let home = AppModel.cleanupResolver.homeDirectory
                await Task.detached(priority: .utility) { _ = StorageSnapshotStore(home: home).save(discovery: v.report, now: Date()) }.value
            case .failure: problem = L("discover.problem.pressure")
            }
        }
    }

    func cancel() { task?.cancel() }
}

struct DiscoveryPage: View {
    @Environment(AppModel.self) private var model
    let back: () -> Void
    @State private var targets: [ArtifactTarget] = []
    @State private var worktrees: [WorktreeReview] = []

    var body: some View {
        let d = model.discovery
        Page(title: L("discover.title"), subtitle: L("discover.subtitle")) {
            Button(action: back) { Label(L("cleanup.back"), systemImage: "chevron.left") }.keyboardShortcut(.cancelAction)
        } content: {
            FoldersCard(discovery: d)
            if let r = d.result {
                if !r.report.isComplete {
                    NoticeView(level: .warning, title: L("discover.incomplete"), message: L("discover.stop.\(r.report.stop?.rawValue ?? "unreadable")"))
                }
                dependencies(r.report)
                if !targets.isEmpty { ArtifactsCard(targets: targets) }
                if !worktrees.isEmpty { WorktreesCard(worktrees: worktrees) }
                if !r.report.largeFiles.isEmpty {
                    list(L("discover.large"), help: L("discover.large.help"), r.report.largeFiles) {
                        FindingRow(path: $0.path, bytes: $0.allocatedBytes, assessment: $0.assessment, reasons: $0.reasons,
                                   detail: $0.lastUsed.map { L("discover.lastUsed", Fmt.relative($0)) } ?? L("discover.modified", Fmt.relative($0.modified)))
                    }
                }
                if r.report.comparedFiles != nil { duplicates(r.report) }
                if !r.orphanedBuildData.isEmpty {
                    list(L("discover.orphans"), help: L("discover.orphans.help"), r.orphanedBuildData) {
                        FindingRow(path: StorageRootResolver().path(for: .derivedData) + "/" + $0.directory, bytes: nil, assessment: $0.assessment, reasons: $0.reasons)
                    }
                }
                inactive(r.report)
            }
        }
        // Here and not on the card: a card that is not shown yet cannot look for what it would show.
        .task(id: Look(projects: d.result?.report.projects.map(\.path) ?? [], asking: model.approving != nil)) {
            guard model.approving == nil else { return }
            let (gate, all) = (model.artifactOffer, d.result?.report.projects.map(\.path) ?? [])
            targets = await Task.detached(priority: .utility) { all.flatMap(ArtifactRecognizer.targets).filter(gate.permits) }.value
            worktrees = await Task.detached(priority: .utility) {
                WorktreeReview.repositories(of: all).flatMap { GitWorktree.read(repository: $0) ?? [] }.map { WorktreeReview.review($0) }
            }.value
        }
    }

    private struct Look: Hashable {
        var projects: [String]
        var asking: Bool
    }

    @ViewBuilder private func dependencies(_ r: DiscoveryReport) -> some View {
        let all = r.projects.flatMap(\.dependencies).sorted { ($0.ownBytes, $1.path) > ($1.ownBytes, $0.path) }
        if all.isEmpty {
            Card { EmptyStateView(symbol: "shippingbox", title: L("discover.dependencies.none"), message: L("discover.dependencies.none.message", Fmt.count(r.projects.count))) }
        } else {
            Card {
                CardHeader(L("discover.dependencies"), symbol: "shippingbox", help: L("discover.dependencies.help"))
                Text(L("discover.dependencies.sum", Fmt.diskBytes(r.regenerableBytes), Fmt.count(all.filter { $0.assessment == .regenerable }.count)))
                    .font(DS.Font.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Rows(items: all) {
                    FindingRow(path: $0.path, bytes: $0.ownBytes, assessment: $0.assessment, reasons: $0.reasons,
                               detail: $0.sharedFiles > 0 ? L("discover.shared", Fmt.count($0.sharedFiles)) : nil)
                }
            }
        }
    }

    private func duplicates(_ r: DiscoveryReport) -> some View {
        Card {
            CardHeader(L("discover.duplicates"), symbol: "doc.on.doc", help: L("discover.duplicates.help"))
            if r.duplicates.isEmpty {
                Text(L("discover.duplicates.none")).font(DS.Font.body).foregroundStyle(.secondary)
            } else {
                Rows(items: r.duplicates) { g in
                    VStack(alignment: .leading, spacing: DS.Space.xs) {
                        HStack {
                            Text(L("discover.duplicates.row", Fmt.count(g.paths.count), Fmt.diskBytes(g.fileBytes))).font(DS.Font.bodyStrong)
                            Spacer()
                            Text(L("smart.upTo", Fmt.diskBytes(g.reclaimableUpperBytes))).font(DS.Font.body).monospacedDigit().foregroundStyle(.secondary)
                        }
                        ForEach(g.paths, id: \.self) { p in
                            HStack {
                                Text(FindingRow.short(p)).font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(p)
                                Spacer()
                                RevealButton(path: p)
                            }
                        }
                    }
                    .padding(.vertical, DS.Space.s)
                }
            }
        }
    }

    @ViewBuilder private func inactive(_ r: DiscoveryReport) -> some View {
        let projects = r.projects.filter { $0.use == .inactive }.sorted { ($0.lastSourceChange ?? .distantPast) < ($1.lastSourceChange ?? .distantPast) }
        if !projects.isEmpty {
            list(L("discover.inactive"), help: L("discover.inactive.help"), projects) { p in
                FindingRow(path: p.path, bytes: nil, assessment: .protected, reasons: [.sourceProject],
                           detail: [p.lastSourceChange.map { L("discover.modified", Fmt.relative($0)) }, p.lastGitActivity.map { L("discover.git", Fmt.relative($0)) }]
                               .compactMap { $0 }.joined(separator: " · "))
            }
        }
    }

    private func list<T: Identifiable, R: View>(_ title: String, help: String, _ items: [T], @ViewBuilder row: @escaping (T) -> R) -> some View {
        Card {
            CardHeader(title, help: help)
            Rows(items: items, row: row)
        }
    }
}

/// Linked worktrees with git's own command to copy (D-449). Loadvian runs none of them.
private struct WorktreesCard: View {
    let worktrees: [WorktreeReview]

    var body: some View {
        Card {
            CardHeader(L("worktrees.title"), symbol: "arrow.triangle.branch", help: L("worktrees.help"))
            Rows(items: worktrees.sorted { ($0.command != nil ? 1 : 0, $0.allocatedBytes ?? 0) > ($1.command != nil ? 1 : 0, $1.allocatedBytes ?? 0) }) { w in
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    HStack {
                        Text(FindingRow.short(w.worktree.path)).font(DS.Font.body).lineLimit(1).truncationMode(.middle).help(w.worktree.path)
                        Spacer()
                        if let b = w.allocatedBytes { Text(Fmt.diskBytes(b)).font(DS.Font.body).monospacedDigit().foregroundStyle(.secondary) }
                    }
                    Text(([w.worktree.exists ? w.worktree.branch.map { L("worktrees.branch", $0) } : L("worktrees.gone")].compactMap { $0 } + w.reasons.map { L("worktrees.reason.\($0.rawValue)") }).joined(separator: " · "))
                        .font(DS.Font.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if w.unknownCount > 0 {
                        Text(L("worktrees.unknown", w.unknownToGit.joined(separator: ", ") + (w.unknownCount > w.unknownToGit.count ? " …" : "")))
                            .font(DS.Font.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if let p = w.previewCommand { CommandRow(command: p) }
                    if let c = w.command { CommandRow(command: c) }
                }
                .padding(.vertical, DS.Space.s)
            }
        }
    }
}

private struct Rows<T: Identifiable, R: View>: View {
    let items: [T]
    @ViewBuilder let row: (T) -> R
    @State private var all = false

    var body: some View {
        let shown = all ? Array(items.prefix(200)) : Array(items.prefix(8))
        LazyVStack(spacing: 0) {
            ForEach(shown) { i in
                row(i)
                if i.id != shown.last?.id { Divider() }
            }
        }
        if items.count > 8, !all { Button(L("discover.showAll", Fmt.count(items.count))) { all = true }.buttonStyle(.link) }
        if all, items.count > 200 { Text(L("cleanup.more", Fmt.count(items.count - 200))).font(DS.Font.caption).foregroundStyle(.secondary) }
    }
}

private struct RevealButton: View {
    let path: String
    var body: some View {
        Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } label: { Image(systemName: "magnifyingglass") }
            .buttonStyle(.borderless).help(L("discover.reveal")).accessibilityLabel(L("discover.reveal") + ", " + (path as NSString).lastPathComponent)
            .disabled(Showcase.isActive)
    }
}

private struct FindingRow: View {
    let path: String
    let bytes: UInt64?
    let assessment: DiscoveryClass
    let reasons: [DiscoveryReason]
    var detail: String?

    static func short(_ p: String) -> String {
        let home = NSHomeDirectory()
        return p.hasPrefix(home + "/") ? "~" + p.dropFirst(home.count) : p
    }

    var body: some View {
        HStack(spacing: DS.Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: DS.Space.s) {
                    Text(Self.short(path)).font(DS.Font.body).lineLimit(1).truncationMode(.middle).help(path)
                    StatusPill(level: assessment == .regenerable ? .normal : assessment == .protected ? .warning : .neutral, text: L("discover.class.\(assessment.rawValue)"), showsSymbol: false)
                        .fixedSize()
                }
                Text((reasons.map { L("discover.reason.\($0.rawValue)") } + [detail].compactMap { $0 }).joined(separator: " · "))
                    .font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: DS.Space.s)
            if let bytes { Text(Fmt.diskBytes(bytes)).font(DS.Font.body).monospacedDigit().foregroundStyle(.secondary) }
            RevealButton(path: path)
        }
        .padding(.vertical, DS.Space.s)
        .accessibilityElement(children: .combine)
    }
}

private struct FoldersCard: View {
    @Bindable var discovery: DiscoveryModel

    var body: some View {
        Card {
            CardHeader(title: L("discover.folders"), help: L("discover.folders.help")) {
                Button(L("discover.add")) { discovery.addFolders() }.disabled(discovery.running)
            }
            if discovery.folders.isEmpty {
                Text(L("discover.folders.none")).font(DS.Font.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(discovery.folders, id: \.self) { f in
                HStack {
                    Image(systemName: "folder").foregroundStyle(DS.Palette.accent).accessibilityHidden(true)
                    Text(FindingRow.short(f)).font(DS.Font.body).lineLimit(1).truncationMode(.middle).help(f)
                    Spacer()
                    Button { discovery.remove(f) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless).disabled(discovery.running).help(L("discover.remove")).accessibilityLabel(L("discover.remove") + ", " + f)
                }
            }
            if let s = discovery.suggestion {
                HStack(alignment: .firstTextBaseline) {
                    Text(L("discover.ai", s)).font(DS.Font.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(L("discover.ai.add")) { discovery.add(s) }.disabled(discovery.running)
                }
            }
            HStack(spacing: DS.Space.m) {
                Toggle(L("discover.compare"), isOn: $discovery.compareContents).toggleStyle(.checkbox).disabled(discovery.running).help(L("discover.compare.help"))
                Spacer()
                if discovery.running {
                    ProgressView().controlSize(.small)
                    Text(L("discover.running")).font(DS.Font.caption).foregroundStyle(.secondary)
                    Button(L("sim.measure.cancel")) { discovery.cancel() }
                } else {
                    Button(L("discover.start")) { discovery.start() }.buttonStyle(.borderedProminent).disabled(discovery.folders.isEmpty)
                }
            }
            if let p = discovery.problem { NoticeView(level: .warning, title: p) }
        }
    }
}

/// What grew since an earlier scan, from saved totals.
struct StorageGrowthCard: View {
    let growth: StorageGrowth

    var body: some View {
        let changes = growth.changes().filter { abs($0.delta) >= 50_000_000 }
        if !changes.isEmpty {
            Card {
                CardHeader(L("growth.title"), symbol: "chart.line.uptrend.xyaxis", help: L("growth.help"))
                ForEach(changes.prefix(5)) { c in
                    HStack {
                        Text(c.key == StorageCategory.packageCache.rawValue ? L("packages.title") : L("storage.group.\(c.key)")).font(DS.Font.body)
                        Text(L("growth.since", Fmt.relative(c.since))).font(DS.Font.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text((c.delta > 0 ? "+" : "−") + Fmt.diskBytes(UInt64(abs(c.delta)))).font(DS.Font.bodyStrong).monospacedDigit()
                        Text(Fmt.diskBytes(c.after)).font(DS.Font.caption).monospacedDigit().foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}
