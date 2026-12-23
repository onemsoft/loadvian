import AppKit
import SRMAppCore
import SRMCore
import StorageKit
import SwiftUI

// M7-C (D-144): compact Installed Applications section of the simulator details. Metadata is read when the
// device is selected (cached in memory); sizes only when the user asks. No removal, no launch, no boot.

struct InstalledAppsSection: View {
    @Environment(AppModel.self) private var model
    let row: SimulatorRow
    @State private var sort: AppSortKey = .name
    /// Probable UI test runners are collapsed by default (PO M7-C closure).
    @State private var runnersExpanded = false

    private var key: String { row.udid.uppercased() }
    private var layoutVerified: Bool { AppLayoutSupport.isVerified(runtimeIdentifier: row.runtimeIdentifier) }

    var body: some View {
        let inv = model.appInventories.get(key)
        VStack(alignment: .leading, spacing: DS.Space.s) {
            header(inv)
            content(inv)
        }
        .task(id: key) {
            runnersExpanded = false
            model.loadApps(udid: key)
        }
    }

    // MARK: Header

    @ViewBuilder private func header(_ inv: SimulatorAppInventory?) -> some View {
        HStack(spacing: DS.Space.s) {
            Text(L("apps.title")).font(DS.Font.sectionTitle).accessibilityAddTraits(.isHeader)
            if let inv, !inv.cancelled || !inv.apps.isEmpty {
                StatusPill(level: .neutral, text: countText(inv), showsSymbol: false)
            }
            Spacer(minLength: 0)
            if model.appInventoryLoading != key && model.appInventoryMeasuring != key {
                Button { model.loadApps(udid: key, force: true) } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help(L("apps.refresh")).accessibilityLabel(L("apps.refresh"))
                    .disabled(model.isDemo)
            }
        }
        if let inv {
            Text(freshness(inv)).font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(1)
                .help(L("apps.freshness.help"))
        }
        HStack(spacing: DS.Space.s) {
            if model.appInventoryLoading == key || model.appInventoryMeasuring == key {
                ProgressView().controlSize(.small)
                if model.appInventoryMeasuring == key {
                    Text(L("apps.measure.running")).font(DS.Font.caption).foregroundStyle(.secondary)
                }
                Button(L("sim.measure.cancel")) { model.cancelAppInventory() }.controlSize(.small)
            } else if let inv, !inv.apps.isEmpty {
                Picker(L("apps.sort"), selection: $sort) {
                    Text(L("apps.sort.name")).tag(AppSortKey.name)
                    Text(L("apps.sort.storage")).tag(AppSortKey.storage)
                }
                .pickerStyle(.menu).controlSize(.small).fixedSize()
                Button { model.measureApps(udid: key) } label: {
                    Label(inv.sizes == nil ? L("apps.measure") : L("apps.measure.again"), systemImage: "internaldrive")
                }
                .controlSize(.small).disabled(model.isDemo).help(L("apps.measure.help"))
            }
        }
    }

    private func countText(_ inv: SimulatorAppInventory) -> String {
        if inv.apps.isEmpty, inv.presence.appCount == nil { return L("state.unknown") }
        var s = L("apps.count", Fmt.count(inv.userAppCount))
        if inv.testRunnerCount > 0 { s += " · " + L("apps.count.runners", Fmt.count(inv.testRunnerCount)) }
        return s
    }

    private func freshness(_ inv: SimulatorAppInventory) -> String {
        let base = L("apps.collected", Fmt.relative(inv.collectedAt))
        return AppInventoryCache.isStale(inv, now: Date()) ? base + " · " + L("sim.storage.stale") : base
    }

    // MARK: Content

    @ViewBuilder private func content(_ inv: SimulatorAppInventory?) -> some View {
        if model.isDemo {
            note(L("apps.demo"))
        } else if let p = model.appInventoryProblem, p.udid == key {
            problem(p.gate, p.error)
            if let inv { list(inv) }
        } else if let inv {
            list(inv)
        } else {
            note(L("state.loading"))
        }
    }

    @ViewBuilder private func problem(_ gate: AppInventoryGate?, _ error: DiagnosticError?) -> some View {
        switch gate {
        case .demo?: note(L("apps.demo"))
        case .constrained?: note(L("apps.deferred"))
        case .busy?: note(L("apps.busy"))
        case nil:
            if let e = error { note(SimText.problem(e)) }
        }
    }

    @ViewBuilder private func list(_ inv: SimulatorAppInventory) -> some View {
        switch AppLayoutSupport.qualified(inv.presence, runtimeIdentifier: row.runtimeIdentifier) {
        case .unknown(let reason) where inv.apps.isEmpty:
            note(Self.unknownText(reason)).help(reason)
        case .none(let evidence) where inv.apps.isEmpty:
            note(L("apps.empty.\(evidence.rawValue)"))
        default:
            if !layoutVerified { note(L("apps.layout.unverified")) }
            let (regular, runners) = inv.partitioned(sort)
            if regular.isEmpty {
                note(L("apps.empty.onlyRunners"))
            } else {
                appList(regular, sized: inv.sizes != nil)
            }
            if !runners.isEmpty {
                DisclosureGroup(isExpanded: $runnersExpanded) {
                    appList(runners, sized: inv.sizes != nil)
                } label: {
                    Text(L("apps.runners.section", Fmt.count(runners.count))).font(DS.Font.caption)
                        .foregroundStyle(.secondary).help(L("apps.runners.help"))
                }
            }
            if inv.truncated { note(L("apps.truncated")) }
            footer(inv)
        }
    }

    private func appList(_ apps: [InstalledApp], sized: Bool) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(apps) { app in
                    AppRow(udid: key, app: app, sized: sized)
                    Divider().opacity(0.5)
                }
            }
        }
        .frame(maxHeight: min(CGFloat(apps.count) * 41 + 4, 260))
    }

    /// Unknown stays unknown; known reasons get a specific explanation.
    static func unknownText(_ reason: String) -> String {
        switch reason {
        case "no_container_directory": L("apps.unknown.no_container_directory")
        case "layout_unverified": L("apps.unknown.layout_unverified")
        case "layout_unrecognized": L("apps.unknown.layout_unrecognized")
        default: L("apps.unknown")
        }
    }

    @ViewBuilder private func footer(_ inv: SimulatorAppInventory) -> some View {
        let s = AppInventorySummary.make(inv)
        VStack(alignment: .leading, spacing: 2) {
            if let sizes = inv.sizes {
                if let a = s.appsMeasured {
                    Text(L(s.appsScope.isPartial ? "apps.total.apps.soFar" : "apps.total.apps", Fmt.diskBytes(a)))
                        .font(DS.Font.caption).foregroundStyle(.secondary)
                }
                breakdown(inv)
                let scopeKey = sizes.complete ? "apps.total.containers" : "apps.total.containers.soFar"
                Text(L(scopeKey, Fmt.diskBytes(sizes.measuredAllocated), Fmt.dateTime(sizes.measuredAt)))
                    .font(DS.Font.caption).foregroundStyle(sizes.complete ? Color.secondary : DS.Palette.warning)
                    .help(sizes.reasons.joined(separator: ", "))
            } else {
                Text(L("apps.notMeasured")).font(DS.Font.caption).foregroundStyle(.secondary)
            }
            DisclosureGroup(L("apps.about")) {
                Text(L("apps.semantics")).font(DS.Font.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, DS.Space.xs)
            }
            .font(DS.Font.caption)
        }
    }

    private func breakdown(_ inv: SimulatorAppInventory) -> some View {
        let parts: [(String, ContainerAggregate)] = [
            ("apps.shared.appGroups", inv.appGroups), ("apps.shared.extensions", inv.extensionData),
            ("apps.shared.systemData", inv.systemAppData), ("apps.shared.unmatched", inv.unmatchedData),
            ("apps.shared.other", inv.other),
        ]
        return VStack(alignment: .leading, spacing: 1) {
            ForEach(parts.filter { $0.1.containers > 0 || $0.1.measuredAllocated > 0 }, id: \.0) { k, a in
                HStack {
                    Text(L(k, Fmt.count(a.containers))).help(L(k + ".help"))
                    Spacer()
                    Text(a.isComplete || a.containers == 0 ? Fmt.diskBytes(a.measuredAllocated)
                         : L("apps.size.soFar", Fmt.diskBytes(a.measuredAllocated)))
                        .monospacedDigit()
                }
                .font(DS.Font.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(DS.Font.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

private struct AppRow: View {
    let udid: String
    let app: InstalledApp
    let sized: Bool

    var body: some View {
        HStack(spacing: DS.Space.s) {
            AppIconView(path: SimulatorAppInventoryCollector(resolver: StorageRootResolver.shared).iconPath(udid: udid, app: app))
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: DS.Space.xs) {
                    Text(app.name).lineLimit(1).truncationMode(.middle)
                    if !app.problems.isEmpty {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary).font(.system(size: 10))
                            .help(app.problems.map { L("apps.problem.\($0.rawValue)") }.joined(separator: "\n"))
                            .accessibilityLabel(L("apps.problem"))
                    }
                }
                Text([app.bundleIdentifier ?? L("state.unknown"), version].compactMap { $0 }.joined(separator: " · "))
                    .font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
            }
            .help(app.bundleIdentifier ?? app.name)
            Spacer(minLength: DS.Space.s)
            VStack(alignment: .trailing, spacing: 1) {
                sizeLine(.package, app.bundleSize, reported: app.reportedBundleBytes)
                sizeLine(.data, app.dataSize, reported: nil)
            }
            .font(DS.Font.caption).monospacedDigit()
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var version: String? {
        switch (app.version, app.build) {
        case let (v?, b?) where v != b: L("apps.version", v, b)
        case let (v?, _): v
        case let (nil, b?): b
        default: nil
        }
    }

    private enum SizeKind { case package, data }

    /// Three distinct labels: reported package size (installer), measured package size, measured data size.
    @ViewBuilder private func sizeLine(_ kind: SizeKind, _ size: ContainerSize, reported: UInt64?) -> some View {
        HStack(spacing: 3) {
            switch size {
            case .measured(let a, _):
                Text(L(kind == .package ? "apps.size.package.measured" : "apps.size.data.measured")).foregroundStyle(.secondary)
                Text(Fmt.diskBytes(a))
            case .incomplete:
                Text(L(kind == .package ? "apps.size.package" : "apps.size.data")).foregroundStyle(.secondary)
                Text(L("sim.storage.incomplete")).foregroundStyle(.tertiary)
            case .noContainer:
                Text(L(kind == .package ? "apps.size.package" : "apps.size.data")).foregroundStyle(.secondary)
                Text(L("apps.size.none")).foregroundStyle(.tertiary).help(L("apps.size.none.help"))
            case .notMeasured:
                if kind == .package, let reported {
                    Text(L("apps.size.package.reported")).foregroundStyle(.secondary)
                    Text(L("sim.storage.reportedValue", Fmt.diskBytes(reported))).italic().foregroundStyle(.secondary)
                        .help(L("apps.size.reported.help"))
                } else {
                    Text(L(kind == .package ? "apps.size.package" : "apps.size.data")).foregroundStyle(.secondary)
                    Text(sized ? L("state.unknown") : L("storage.notMeasured")).foregroundStyle(.tertiary)
                }
            }
        }
    }
}

/// Icon decoded lazily off the main thread through the bounded shared cache. Without loose PNG artwork
/// (for example icons only in an asset catalog, which is never decoded) every app gets the same native
/// macOS generic application icon.
struct AppIconView: View {
    let path: String?
    @State private var image: CGImage?

    @MainActor private static let fallback: NSImage = NSWorkspace.shared.icon(for: .applicationBundle)

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1).resizable().interpolation(.high)
            } else {
                Image(nsImage: Self.fallback).resizable().interpolation(.high)
            }
        }
        .frame(width: 26, height: 26)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityHidden(true)
        .task(id: path) {
            image = nil
            guard let path else { return }
            image = await AppIconCache.shared.image(path: path)
        }
    }
}

extension StorageRootResolver {
    /// Canonical home resolved once per process (used only to build validated icon paths).
    static let shared = StorageRootResolver()
}
