import AppKit
import IPCKit
import LeaseKit
import ProviderKit
import SRMAppCore
import SRMCLI
import SRMCore
import StorageKit
import SwiftUI

/// The list of simulators with the selected one beside it. Everything Loadvian knows or can do about one simulator
/// lives in that inspector.
struct SimulatorsView: View {
    @Environment(AppModel.self) private var model
    @State private var selected: String?

    var body: some View {
        let rows = model.simulatorRows
        let row = selected.flatMap { id in rows.first { $0.id == id } }
        // Beside the list when there is room for both, over it in a narrow window.
        GeometryReader { geo in
            let beside = geo.size.width >= 900
            HStack(spacing: 0) {
                // What lies under the panel must not be reachable by VoiceOver or accessibility actions (S-3006).
                page(rows).accessibilityHidden(!beside && row != nil)
                if beside, let row { inspector(row) }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .overlay(alignment: .trailing) {
                if !beside, let row { inspector(row).compositingGroup().shadow(color: .black.opacity(0.3), radius: 18, x: -4).accessibilityAddTraits(.isModal) }
            }
        }
        .onAppear {
            model.openSimulators()
            takeRequest()
        }
        .onChange(of: model.simulatorToShow) { takeRequest() }
    }

    private func inspector(_ row: SimulatorRow) -> some View {
        HStack(spacing: 0) {
            Rectangle().fill(DS.Palette.stroke).frame(width: 1)
            DeviceInspector(row: row) { selected = nil }.id(row.id).frame(width: 370)
        }
    }

    private func page(_ rows: [SimulatorRow]) -> some View {
        Page(title: L("nav.simulators"), subtitle: L("sim.subtitle")) {
            HStack(spacing: DS.Space.s) {
                if model.simulatorsLoading { ProgressView().controlSize(.small) }
                ProvenanceBadge(freshness: model.simulators == nil ? .unavailable
                    : DataFreshness.evaluate(observedAt: model.simulatorsAt, now: Date(), staleAfterSeconds: 120), source: "simctl")
            }
        } content: {
            // M7-B.1: the demo environment shows no host simulator totals or storage capacity.
            if model.isDemo {
                NoticeView(level: .info, title: L("sim.summary.demo.title"), message: L("sim.summary.demo"), symbol: "theatermasks")
            } else {
                SimulatorSummaryStrip(rows: rows)
            }
            DeviceList(rows: rows, selection: $selected)
            if model.isDemo || !(model.pool?.devices.isEmpty ?? true) { ManagedPoolCard() }
            RuntimesCard()
            ProviderCard()
            Label { Text(L("sim.locked.title") + ". " + L("sim.locked.message")) } icon: { Image(systemName: "lock.fill") }
                .font(DS.Font.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func takeRequest() {
        guard let udid = model.simulatorToShow else { return }
        selected = model.simulatorRows.first { $0.id.uppercased() == udid }?.id
        model.simulatorToShow = nil
    }
}

// MARK: - Shared text

@MainActor
enum SimText {
    static func filter(_ f: SimulatorFilter) -> String { L("sim.filter.\(f.rawValue)") }
    static func refinement(_ r: SimulatorRefinement) -> String { L("sim.refine.\(r.rawValue)") }

    static func availability(_ a: AvailabilityState) -> String {
        switch a {
        case .available: L("sim.available")
        case .unavailable: L("sim.unavailable")
        case .unknown: L("state.unknown")
        }
    }

    static func management(_ m: ManagementState) -> String {
        switch m {
        case .managed(let a): ReasonText.availability(a)
        case .unmanaged: L("device.availability.unmanaged")
        case .unknown: L("state.unknown")
        }
    }

    static func managementLevel(_ m: ManagementState) -> StatusLevel {
        switch m {
        case .managed(let a): ReasonText.availabilityLevel(a)
        case .unmanaged: .neutral
        case .unknown: .unknown
        }
    }

    static func stateLevel(_ r: SimulatorRow) -> StatusLevel {
        switch r.state {
        case .booted: .normal
        case .booting, .shuttingDown, .creating: .warning
        case .shutdown: .neutral
        case .unrecognized: .unknown
        }
    }

    /// Short storage cell text; unknown is never shown as zero.
    static func storage(_ v: DeviceStorageValue) -> String {
        switch v {
        case .measured(let a, _, _, _, _): Fmt.diskBytes(a)
        case .reported(let l): L("sim.storage.reportedValue", Fmt.diskBytes(l))
        case .incomplete: L("sim.storage.incomplete")
        case .unknown: L("state.unknown")
        }
    }

    static func storageHelp(_ v: DeviceStorageValue) -> String {
        switch v {
        case .measured(_, _, _, let at, let stale):
            L(stale ? "sim.storage.help.measuredStale" : "sim.storage.help.measured", Fmt.relative(at))
        case .reported: L("sim.storage.help.reported")
        case .incomplete: L("sim.storage.help.incomplete")
        case .unknown: L("sim.storage.help.unknown")
        }
    }

    static func problem(_ e: DiagnosticError) -> String {
        switch e.code {
        case .operationDisabled: L("sim.measure.demo")
        case .unsafeConditions: L("sim.measure.deferred")
        case .commandCancelled: L("sim.measure.cancelled")
        case .partialData: L("sim.measure.partial", e.context["reason"] ?? "—")
        default: L("sim.measure.failed", e.code.rawValue)
        }
    }
}

// MARK: - Summary

private struct SimulatorSummaryStrip: View {
    @Environment(AppModel.self) private var model
    let rows: [SimulatorRow]

    var body: some View {
        let s = SimulatorSummary.make(rows: rows, daemonObserved: model.daemonObserved, runtimes: model.storage?.runtimes)
        let known = model.simulators != nil
        Card {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 128), spacing: DS.Space.l, alignment: .topLeading)],
                      alignment: .leading, spacing: DS.Space.s) {
                stat(L("sim.summary.total"), known ? Fmt.count(s.total) : Fmt.dash,
                     known && s.unavailable > 0 ? L("sim.summary.unavailableCount", Fmt.count(s.unavailable)) : nil)
                stat(L("sim.filter.running"), known ? Fmt.count(s.running) : Fmt.dash, nil,
                     level: known && s.running > 0 ? .normal : .neutral)
                stat(L("sim.filter.managed"), known ? (s.managed.map { Fmt.count($0) } ?? L("state.unknown")) : Fmt.dash,
                     s.managed == nil ? L("sim.summary.managedUnknown") : nil)
                stat(L("sim.summary.deviceStorage"), s.deviceAllocatedBytes.map { Fmt.diskBytes($0) } ?? L("storage.notMeasured"),
                     deviceDetail(s), level: s.deviceStorageStale ? .warning : .neutral)
                    .help(L("sim.summary.deviceStorage.help"))
                stat(L("sim.summary.runtimeStorage"), s.runtimeReportedBytes.map { Fmt.diskBytes($0) }
                        ?? (model.storageLoading ? L("state.loading") : L("state.unknown")),
                     s.runtimeReportedBytes == nil ? nil
                        : L("sim.summary.runtimeDetail", Fmt.count(s.runtimesWithSize), Fmt.count(s.runtimeCount)))
                    .help(L("sim.summary.runtimeStorage.help"))
            }
        }
    }

    @MainActor private func deviceDetail(_ s: SimulatorSummary) -> String? {
        guard let at = s.deviceStorageAt else { return nil }
        let base = s.deviceStorageScope.isPartial
            ? L("sim.summary.measuredSoFar", Fmt.count(s.measuredDevices), Fmt.count(s.total), Fmt.relative(at))
            : L("sim.summary.measuredDetail", Fmt.count(s.measuredDevices), Fmt.count(s.total), Fmt.relative(at))
        return s.deviceStorageStale ? base + " · " + L("sim.storage.stale") : base
    }

    private func stat(_ title: String, _ value: String, _ detail: String?, level: StatusLevel = .neutral) -> some View {
        Stat(title: title, value: value, detail: detail ?? " ", level: level)
    }
}

// MARK: - Devices

private struct DeviceList: View {
    @Environment(AppModel.self) private var model
    let rows: [SimulatorRow]
    @Binding var selection: String?
    @FocusState private var focused: Bool

    var body: some View {
        Card {
            if let e = model.simulatorsError, model.simulators == nil {
                NoticeView(level: .critical, title: L("sim.error"), message: e.code.rawValue)
            } else if model.simulators != nil {
                FilterBar(rows: rows)
                let visible = SimulatorBrowser.apply(model.simulatorQuery, search: model.simulatorSearch, to: rows)
                if visible.isEmpty {
                    emptyState
                } else {
                    LazyVStack(spacing: 2) {
                        ForEach(visible) { r in
                            DeviceRow(row: r, selected: selection == r.id, pinned: model.pins.contains(r.udid)) {
                                focused = true
                                selection = selection == r.id ? nil : r.id
                            }
                        }
                    }
                    .padding(.horizontal, -DS.Space.s)
                    .focusable()
                    .focused($focused)
                    .focusEffectDisabled()
                    .onKeyPress(.downArrow) { move(1, visible) }
                    .onKeyPress(.upArrow) { move(-1, visible) }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(L("sim.devices.title"))
                }
                if model.simulators?.isPartial == true { NoticeView(level: .warning, title: L("sim.partial")) }
                Divider()
                HStack(spacing: DS.Space.s) {
                    MeasureBar()
                    HelpTip(title: L("sim.devices.title"), text: L("sim.devices.note"))
                }
            } else {
                LoadingStateView(text: L("state.loading"))
            }
        }
    }

    private func move(_ step: Int, _ visible: [SimulatorRow]) -> KeyPress.Result {
        let at = visible.firstIndex { $0.id == selection }
        let next = at.map { min(visible.count - 1, max(0, $0 + step)) } ?? 0
        selection = visible[next].id
        return .handled
    }

    @ViewBuilder private var emptyState: some View {
        let q = model.simulatorQuery
        let narrowed = !model.simulatorSearch.isEmpty || q.runtime != nil || q.deviceType != nil
        if let r = q.refinement {
            EmptyStateView(symbol: "line.3.horizontal.decrease.circle",
                           title: L("sim.empty.refine", SimText.refinement(r)), message: refinementMessage(r),
                           actionTitle: L("sim.action.clearFilters")) {
                model.simulatorQuery = SimulatorBrowser.selecting(nil, in: model.simulatorQuery)
                model.simulatorSearch = ""
            }
        } else if narrowed {
            EmptyStateView(symbol: "magnifyingglass", title: L("sim.empty.noMatch"), message: L("sim.empty.noMatch.message"),
                           actionTitle: L("sim.action.clearFilters")) {
                model.simulatorSearch = ""
                model.simulatorQuery.runtime = nil
                model.simulatorQuery.deviceType = nil
            }
        } else if q.filter == .running {
            EmptyStateView(symbol: "iphone.slash", title: L("sim.empty.running"), message: L("sim.empty.running.message"),
                           actionTitle: L("sim.action.showAll")) { model.simulatorQuery.filter = .all }
        } else if q.filter == .managed && !model.daemonObserved {
            EmptyStateView(symbol: "questionmark.circle", title: L("sim.empty.managedUnknown"),
                           message: L("sim.empty.managedUnknown.message"),
                           actionTitle: L("sim.action.showAll")) { model.simulatorQuery.filter = .all }
        } else {
            EmptyStateView(symbol: "iphone.slash", title: L("sim.empty.filter", SimText.filter(q.filter)),
                           message: L("sim.empty.filter.message"),
                           actionTitle: L("sim.action.showAll")) { model.simulatorQuery.filter = .all }
        }
    }
}

extension DeviceList {
    @MainActor func refinementMessage(_ r: SimulatorRefinement) -> String {
        switch r {
        case .testClones:
            let n = model.appPresence?.census.testDevices
            return L("sim.empty.refine.clones", n.map { Fmt.count($0) } ?? L("state.unknown"))
        case .withApps, .empty:
            return model.appPresence == nil ? L("sim.empty.refine.appsUnknown") : L("sim.empty.refine.message")
        case .recentlyUsed:
            return L("sim.empty.refine.recent")
        }
    }
}

private struct FilterBar: View {
    @Environment(AppModel.self) private var model
    let rows: [SimulatorRow]

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: DS.Space.s) {
            Picker(L("sim.filter.label"), selection: $model.simulatorQuery.filter) {
                ForEach(SimulatorFilter.allCases, id: \.self) { f in
                    Text("\(SimText.filter(f)) \(count(f))").tag(f)
                }
            }
            .pickerStyle(.segmented).labelsHidden()
            .help(L("sim.filter.help"))
            Flow {
                HStack(spacing: DS.Space.xs) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField(L("sim.search.placeholder"), text: $model.simulatorSearch)
                        .textFieldStyle(.plain)
                        .accessibilityLabel(L("sim.search.placeholder"))
                    if !model.simulatorSearch.isEmpty {
                        Button { model.simulatorSearch = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.borderless).foregroundStyle(.secondary).accessibilityLabel(L("sim.search.clear"))
                    }
                }
                .padding(.horizontal, DS.Space.s).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6).fill(DS.Palette.surfaceSunken))
                .frame(width: 190)
                Picker("", selection: $model.simulatorQuery.runtime) {
                    Text(L("sim.filter.allRuntimes")).tag(String?.none)
                    ForEach(SimulatorBrowser.runtimeOptions(rows), id: \.id) { Text($0.name).tag(String?.some($0.id)) }
                }
                .labelsHidden().frame(maxWidth: 170).accessibilityLabel(L("col.runtime"))
                Picker("", selection: $model.simulatorQuery.deviceType) {
                    Text(L("sim.filter.allDeviceTypes")).tag(String?.none)
                    ForEach(SimulatorBrowser.deviceTypeOptions(rows), id: \.id) { Text($0.name).tag(String?.some($0.id)) }
                }
                .labelsHidden().frame(maxWidth: 190).accessibilityLabel(L("sim.col.deviceType"))
                refinementMenu
                sortMenu
            }
        }
    }

    private var sortMenu: some View {
        let q = model.simulatorQuery
        let keys: [(SimulatorSortKey, String)] = [(.name, L("col.name")), (.runtime, L("col.runtime")), (.state, L("col.state")), (.storage, L("sim.col.storage"))]
        return Menu {
            ForEach(keys, id: \.0) { key, title in
                Toggle(title, isOn: Binding(get: { q.sort == key }, set: { _ in model.simulatorQuery.sort = key }))
            }
            Divider()
            Toggle(L("sim.sort.ascending"), isOn: Binding(get: { q.ascending }, set: { model.simulatorQuery.ascending = $0 }))
        } label: {
            Label(keys.first { $0.0 == q.sort }?.1 ?? "", systemImage: q.ascending ? "arrow.up" : "arrow.down")
        }
        .fixedSize()
        .help(L("sim.sort"))
        .accessibilityLabel(L("sim.sort"))
    }

    /// Compact secondary filters (M7-C); one at a time, on top of the main filter.
    private var refinementMenu: some View {
        let current = model.simulatorQuery.refinement
        return Menu {
            Button { model.simulatorQuery = SimulatorBrowser.selecting(nil, in: model.simulatorQuery) } label: {
                if current == nil { Label(L("sim.refine.none"), systemImage: "checkmark") } else { Text(L("sim.refine.none")) }
            }
            Divider()
            ForEach(SimulatorRefinement.allCases, id: \.self) { r in
                Button { model.simulatorQuery = SimulatorBrowser.selecting(r, in: model.simulatorQuery) } label: {
                    let title = SimText.refinement(r) + refinementCount(r)
                    if current == r { Label(title, systemImage: "checkmark") } else { Text(title) }
                }
            }
            // Separate Xcode device sets are only counted: informational, not selectable, never rows.
            Divider()
            Section(L("sim.refine.sets")) {
                Text(L("sim.refine.sets.preview", censusText(model.appPresence?.census.previewDevices)))
                Text(L("sim.refine.sets.tests", censusText(model.appPresence?.census.testDevices)))
            }
            .disabled(true)
        } label: {
            Label(current.map(SimText.refinement) ?? L("sim.refine.more"),
                  systemImage: current == nil ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }
        .fixedSize()
        .help(L("sim.refine.help"))
    }

    private func censusText(_ n: Int?) -> String { n.map { Fmt.count($0) } ?? L("state.unknown") }

    private func refinementCount(_ r: SimulatorRefinement) -> String {
        if (r == .withApps || r == .empty) && model.appPresence == nil { return "" }
        let now = Date()
        return " (\(rows.filter { SimulatorBrowser.matches($0, refinement: r, now: now) }.count))"
    }

    private func count(_ f: SimulatorFilter) -> String {
        if f == .managed && !model.daemonObserved { return "" }
        return "(\(rows.filter { SimulatorBrowser.matches($0, filter: f) }.count))"
    }
}

private struct DeviceRow: View {
    let row: SimulatorRow
    let selected: Bool
    let pinned: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Space.m) {
                DeviceGlyph(row: row, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: DS.Space.xs) {
                        Text(row.name).font(DS.Font.bodyStrong).lineLimit(1).truncationMode(.middle)
                        if pinned { Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(.secondary).accessibilityLabel(L("sim.detail.pin")) }
                    }
                    Text(subtitle).font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: DS.Space.s)
                if row.isUnavailable {
                    StatusPill(level: .warning, text: SimText.availability(row.availability)).help(unavailableReason ?? L("sim.availability.help"))
                } else if row.state != .shutdown {
                    StatusPill(level: SimText.stateLevel(row), text: DeviceStateText.text(row.state.rawValue), showsSymbol: false)
                }
                if case .managed = row.management {
                    StatusPill(level: SimText.managementLevel(row.management), text: SimText.management(row.management), showsSymbol: false)
                        .help(L("sim.management.help"))
                }
                storage.frame(minWidth: 74, alignment: .trailing)
            }
            .padding(.horizontal, DS.Space.s).padding(.vertical, 7)
            .background(selected ? DS.Palette.accent.opacity(0.16) : hovered ? DS.Palette.surfaceSunken : .clear,
                        in: RoundedRectangle(cornerRadius: DS.Radius.control + 2, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var subtitle: String {
        [row.runtimeName, row.deviceTypeName.flatMap { $0 == row.name ? nil : $0 }, row.lease.map { L("overview.sim.leased", $0.project) }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private var unavailableReason: String? {
        if case .unavailable(let reason) = row.availability { return reason }
        return nil
    }

    @ViewBuilder private var storage: some View {
        let text = Text(SimText.storage(row.storage)).font(DS.Font.body).monospacedDigit().lineLimit(1)
        Group {
            switch row.storage {
            case .measured(_, _, _, _, let stale):
                HStack(spacing: 3) {
                    text
                    if stale {
                        Image(systemName: "clock").font(.system(size: 9)).foregroundStyle(.secondary)
                            .accessibilityLabel(L("sim.storage.stale"))
                    }
                }
            case .reported: text.italic().foregroundStyle(.secondary)
            case .incomplete, .unknown: text.foregroundStyle(.secondary)
            }
        }
        .help(SimText.storageHelp(row.storage))
    }
}

/// On-demand per-device storage measurement (D-135): manual, cancellable, refused under pressure.
private struct MeasureBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: DS.Space.s) {
            if model.deviceStorageMeasuring {
                ProgressView().controlSize(.small)
                Text(L("sim.measure.running")).font(DS.Font.caption).foregroundStyle(.secondary)
                Button(L("sim.measure.cancel")) { model.cancelDeviceStorageMeasurement() }.controlSize(.small)
            } else {
                Button {
                    model.measureDeviceStorage()
                } label: {
                    Label(model.deviceStorage == nil ? L("sim.measure.start") : L("sim.measure.again"),
                          systemImage: "internaldrive")
                }
                .controlSize(.small)
                .disabled(model.isDemo)
                .help(L("sim.measure.help"))
                if let e = model.deviceStorageProblem {
                    Text(SimText.problem(e)).font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(2)
                } else if model.isDemo {
                    Text(L("sim.measure.demo")).font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(2)
                } else if let c = model.deviceStorage {
                    Text(L("sim.measure.last", Fmt.dateTime(c.lastRunAt)))
                        .font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Detail

private struct DeviceInspector: View {
    @Environment(AppModel.self) private var model
    let row: SimulatorRow
    let close: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.l) {
                header
                Divider()
                SimulatorOptimizationSection(udid: row.udid)
                Divider()
                section(L("sim.detail.storage")) { storageRows }
                Divider()
                InstalledAppsSection(row: row)
                Divider()
                section(L("sim.detail.lease")) { leaseRows }
                Divider()
                section(L("sim.detail.identity")) {
                    KeyValueRow(key: L("sim.col.deviceType"), value: row.deviceTypeName ?? row.deviceTypeIdentifier ?? L("state.unknown"))
                    KeyValueRow(key: L("sim.detail.runtimeAvailability"), value: availabilityText)
                    KeyValueRow(key: L("col.management"), value: SimText.management(row.management))
                    KeyValueRow(key: L("sim.detail.lastUsed"), value: row.lastUsedDate.map { Fmt.dateTime($0) } ?? L("state.unknown"))
                        .help(L("sim.detail.lastUsed.help"))
                    udidRow
                }
                Divider()
                cleanupSection
            }
            .padding(DS.Space.l)
        }
        .background(DS.Palette.surface)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            HStack(alignment: .center, spacing: DS.Space.m) {
                DeviceGlyph(row: row, size: 64)
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    Text(row.name).font(DS.Font.sectionHeadline).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                    Text(row.runtimeName).font(DS.Font.body).foregroundStyle(.secondary)
                    StatusPill(level: SimText.stateLevel(row), text: DeviceStateText.text(row.state.rawValue), showsSymbol: false)
                }
                Spacer(minLength: 0)
                Button(action: close) { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)) }
                    .buttonStyle(.borderless).keyboardShortcut(.cancelAction)
                    .help(L("sim.detail.close")).accessibilityLabel(L("sim.detail.close"))
                    .frame(maxHeight: .infinity, alignment: .top)
            }
            HStack(spacing: DS.Space.s) {
                let pinned = model.pins.contains(row.udid)
                Button { model.togglePin(row.udid) } label: {
                    Label(pinned ? L("sim.detail.unpin") : L("sim.detail.pin"), systemImage: pinned ? "pin.slash" : "pin")
                }
                .help(L("sim.detail.pin.help"))
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(row.udid, forType: .string)
                } label: { Label(L("sim.detail.copyUDID"), systemImage: "doc.on.doc") }
                Button { model.revealDeviceDirectory(udid: row.udid) } label: { Image(systemName: "folder") }
                    .disabled(model.isDemo).help(L("sim.detail.reveal") + ". " + L("sim.detail.reveal.help")).accessibilityLabel(L("sim.detail.reveal"))
            }
            .controlSize(.small)
        }
    }

    private var availabilityText: String {
        if case .unavailable(let reason) = row.availability, let reason, !reason.isEmpty {
            return SimText.availability(row.availability) + " · " + reason
        }
        return SimText.availability(row.availability)
    }

    private var udidRow: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("UDID").font(DS.Font.body).foregroundStyle(.secondary)
            Spacer()
            Text(row.udid).font(DS.Font.mono).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                .help(row.udid)
        }
    }

    @ViewBuilder private var storageRows: some View {
        switch row.storage {
        case .measured(let a, let l, let p, let at, let stale):
            KeyValueRow(key: L("sim.storage.measuredAllocated"), value: Fmt.diskBytes(a))
                .help(L("sim.storage.measuredAllocated.help"))
            KeyValueRow(key: L("sim.storage.reclaimable"), value: L("sim.storage.reclaimable.value", Fmt.diskBytes(a)))
                .help(L("sim.storage.reclaimable.help"))
            KeyValueRow(key: L("sim.storage.measuredAt"),
                        value: Fmt.relative(at) + (stale ? " · " + L("sim.storage.stale") : ""))
            technical(logical: l, privateBytes: p)
        case .incomplete(let at, let reasons):
            KeyValueRow(key: L("sim.storage.measuredAllocated"), value: L("sim.storage.incomplete"))
                .help(reasons.joined(separator: ", "))
            KeyValueRow(key: L("sim.storage.measuredAt"), value: Fmt.relative(at))
            technical(logical: nil, privateBytes: nil)
        case .reported(let l):
            KeyValueRow(key: L("sim.storage.approximate"), value: L("sim.storage.reportedValue", Fmt.diskBytes(l)))
                .help(L("sim.storage.help.reported"))
            KeyValueRow(key: L("sim.storage.measuredAllocated"), value: L("storage.notMeasured"))
            technical(logical: nil, privateBytes: nil)
        case .unknown:
            KeyValueRow(key: L("sim.storage.measuredAllocated"), value: L("storage.notMeasured"))
            technical(logical: nil, privateBytes: nil)
        }
        KeyValueRow(key: L("col.protection"), value: L("storage.protection.\(row.protection.status.rawValue)"))
    }

    /// Secondary measurements and semantics, collapsed by default.
    private func technical(logical: UInt64?, privateBytes: UInt64?) -> some View {
        DisclosureGroup(L("sim.detail.technical")) {
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                if let logical { KeyValueRow(key: L("sim.storage.logical"), value: Fmt.diskBytes(logical)) }
                if let privateBytes { KeyValueRow(key: L("sim.storage.private"), value: Fmt.diskBytes(privateBytes)) }
                Text(L("sim.storage.semantics")).font(DS.Font.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, DS.Space.xs)
        }
        .font(DS.Font.caption)
    }

    @ViewBuilder private var leaseRows: some View {
        if let l = row.lease {
            KeyValueRow(key: L("col.lease"), value: l.leaseId)
            KeyValueRow(key: L("col.project"), value: l.project)
            KeyValueRow(key: L("sim.detail.participant"), value: participant(l))
                .help(L("sim.detail.participant.note"))
            KeyValueRow(key: L("col.expires"), value: Fmt.relative(l.expiresAt))
        } else {
            switch row.management {
            case .unknown:
                Text(L("sim.detail.lease.unknown")).font(DS.Font.body).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .unmanaged:
                Text(L("sim.detail.lease.unmanaged")).font(DS.Font.body).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .managed:
                Text(L("sim.detail.lease.none")).font(DS.Font.body).foregroundStyle(.secondary)
            }
        }
    }

    private func participant(_ l: DeviceLeaseInfo) -> String {
        let parts = [l.sessionLabel, l.clientKind].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? L("state.unknown") : parts.joined(separator: " · ")
    }

    @ViewBuilder private var cleanupSection: some View {
        let c = CleanupReadiness.observe(row)
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            HStack(spacing: DS.Space.xs) {
                Text(L("sim.cleanup.title")).font(DS.Font.sectionTitle).accessibilityAddTraits(.isHeader)
                StatusPill(level: .neutral, text: L("sim.cleanup.notEvaluated"), showsSymbol: false)
                    .help(L("sim.cleanup.note"))
            }
            if !c.signals.isEmpty {
                line(L("sim.cleanup.signals"), c.signals.map { L("sim.cleanup.signal.\($0.rawValue)") })
            }
            if !c.constraints.isEmpty {
                line(L("sim.cleanup.constraints"), c.constraints.map { L("sim.cleanup.constraint.\($0.rawValue)") })
            }
            line(L("sim.cleanup.unknowns"), c.unknowns.map { L("sim.cleanup.unknown.\($0.rawValue)") })
            if model.maintenanceOffer.offersShutdown(name: row.name), row.isRunning {
                Button(L("approve.shutdown.ask")) { model.approving = .shutDown(udid: row.udid) }.disabled(model.cleanupExecuting).padding(.top, DS.Space.xs)
            }
            if model.maintenanceOffer.offersReset(name: row.name) {
                Button(L("approve.reset.ask")) { model.approving = .reset(udid: row.udid) }.disabled(model.cleanupExecuting).padding(.top, DS.Space.xs)
            }
        }
    }

    private func line(_ title: String, _ items: [String]) -> some View {
        Text("\(Text(title + ":").foregroundStyle(.secondary)) \(items.joined(separator: " · "))")
            .font(DS.Font.caption).fixedSize(horizontal: false, vertical: true)
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            Text(title).font(DS.Font.sectionTitle).accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

// MARK: - Managed pool

/// Devices the daemon manages.
private struct ManagedPoolCard: View {
    @Environment(AppModel.self) private var model

    struct Row: Identifiable {
        let id: String
        let name: String
        let pool: String
        let availability: DeviceAvailability
        let reason: LeaseReasonCode
        let lease: String
    }

    var body: some View {
        Card {
            CardHeader(title: L("sim.managedPool"), symbol: "square.grid.3x3") {
                ProvenanceBadge(freshness: model.daemonFreshness)
            }
            let rows = (model.pool?.devices ?? []).map {
                Row(id: $0.device.id, name: $0.device.name, pool: $0.device.pool, availability: $0.effectiveAvailability,
                    reason: $0.effectiveReason, lease: $0.activeLeaseId ?? "—")
            }
            if rows.isEmpty {
                EmptyStateView(symbol: "square.grid.3x3", title: L("sim.managedPool.empty"),
                               message: L("sim.managedPool.empty.message"))
            } else {
                Table(rows) {
                    TableColumn(L("col.name")) { Text($0.name).lineLimit(1).help($0.name) }
                    TableColumn(L("col.pool")) { Text($0.pool).font(DS.Font.mono) }.width(70)
                    TableColumn(L("col.availability")) {
                        StatusPill(level: ReasonText.availabilityLevel($0.availability),
                                   text: ReasonText.availability($0.availability))
                    }.width(min: 110, ideal: 120)
                    TableColumn(L("col.reason")) { Text(ReasonText.lease($0.reason)).lineLimit(2).help($0.reason.rawValue) }
                    TableColumn(L("col.lease")) { Text($0.lease).font(DS.Font.mono).lineLimit(1) }.width(min: 80, ideal: 120)
                }
                .quietTable().frame(minHeight: tableHeight(rows.count))
            }
        }
    }
}

// MARK: - Runtimes

private struct RuntimesCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card {
            CardHeader(L("sim.runtimes.title"), help: L("sim.runtimes.note"))
            if let inv = model.simulators {
                let listed: RuntimeDependencyModel? = model.storage?.runtimes
                let rows = RuntimeAssessor.assess(inventory: inv, images: listed.map { $0.runtimes.flatMap(\.images) + $0.unmatchedImages },
                                                  requiredBuilds: OptimizationCompatibility.requiredBuilds)
                if rows.isEmpty {
                    EmptyStateView(symbol: "shippingbox", title: L("sim.runtimes.empty"), message: L("sim.runtimes.empty.message"))
                } else {
                    VStack(spacing: 0) {
                        ForEach(rows) { r in
                            RuntimeRow(runtime: r, info: inv.runtimes.first { $0.identifier == r.runtimeIdentifier })
                            if r.id != rows.last?.id { Divider() }
                        }
                    }
                }
                // Why there is no button here, and where the way is (M21).
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    Text(L(model.maintenanceOffer.runtimeRemoval ? "sim.runtimes.manage.offered" : "sim.runtimes.manage")).font(DS.Font.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button(L("sim.runtimes.openXcode")) { Self.openXcode() }.disabled(Showcase.isActive || Self.xcode == nil)
                        .help(L("sim.runtimes.openXcode.help"))
                }
            } else {
                LoadingStateView(text: L("state.loading"))
            }
        }
    }

    private static var xcode: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.dt.Xcode") }
    private static func openXcode() {
        guard let xcode else { return }
        NSWorkspace.shared.openApplication(at: xcode, configuration: NSWorkspace.OpenConfiguration())
    }
}

private struct RuntimeRow: View {
    @Environment(AppModel.self) private var model
    let runtime: RuntimeAssessment
    let info: SimulatorRuntime?

    private var level: StatusLevel {
        switch runtime.use {
        case .inUse: .normal
        case .unused, .protected: .neutral
        case .unavailable: .critical
        case .unknown: .warning
        }
    }

    /// What was found, not what follows from it. One sentence per fact that speaks against a removal.
    private var why: String {
        var out: [String] = []
        if !runtime.devices.isEmpty {
            out.append(L("sim.runtimes.usedBy", runtime.devices.prefix(4).formatted(.list(type: .and).locale(Loc.locale))
                + (runtime.devices.count > 4 ? L("sim.runtimes.more", Fmt.count(runtime.devices.count - 4)) : "")))
        }
        out += runtime.blockers.filter { $0 != .deviceReference && $0 != .simulatorBooted }.map { L("sim.runtimes.why.\($0.rawValue)") }
        if runtime.use == .unused { out.append(L("sim.runtimes.why.unused")) }
        return out.joined(separator: " ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: DS.Space.s) {
                    Text(info?.name ?? runtime.runtimeIdentifier).font(DS.Font.bodyStrong).lineLimit(1).help(runtime.runtimeIdentifier)
                    if let b = info?.buildVersion ?? runtime.image?.build { Text(b).font(DS.Font.mono).foregroundStyle(.secondary) }
                    StatusPill(level: level, text: L("sim.runtimes.use.\(runtime.use.rawValue)"), showsSymbol: false).fixedSize()
                }
                Text(why).font(DS.Font.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: DS.Space.s)
            Text(runtime.reportedBytes.map { Fmt.diskBytes($0) } ?? L("state.unknown")).font(DS.Font.body).monospacedDigit().foregroundStyle(.secondary)
                .help(L("sim.summary.runtimeStorage.help"))
                .accessibilityElement(children: .combine)
            if let image = runtime.image, runtime.use == .unused, model.maintenanceOffer.runtimeRemoval {
                Button(L("approve.runtime.ask")) { model.approving = .removeRuntime(imageID: image.imageID) }.disabled(model.cleanupExecuting)
            }
        }
        .padding(.vertical, DS.Space.s)
        .accessibilityElement(children: .contain)
    }
}

/// Optional optimization provider (SimSlim): installation and version. Operations are per simulator, in its details.
private struct ProviderCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card {
            CardHeader(L("sim.provider.title"), symbol: "wand.and.stars")
            if let p = model.provider {
                KeyValueRow(key: L("sim.provider.name"), value: p.displayName)
                HStack {
                    Text(L("sim.provider.availability")).font(DS.Font.body).foregroundStyle(.secondary)
                    Spacer()
                    StatusPill(level: p.availability == .available ? .normal : (p.availability == .notInstalled ? .neutral : .warning),
                               text: L("provider.availability.\(p.availability.rawValue)"))
                }
                if let v = p.version {
                    KeyValueRow(key: L("daemon.version"), value: "\(v) · \(L("provider.compat.\(p.compatibility.rawValue)"))")
                }
                Text(L("sim.provider.note")).font(DS.Font.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                LoadingStateView(text: L("state.loading"))
            }
        }
    }
}
