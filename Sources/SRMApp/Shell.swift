import SRMAppCore
import SRMCore
import SwiftUI

// M13: the window around every page: sidebar with live counts, toolbar, service status, ⌘K.

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 196, ideal: 214, max: 270)
        } detail: {
            // The page lies in an overlay, so that the window does not measure all of it for its smallest size on every
            // refresh: that was almost half of the app's work (M20). The window has a fixed smallest size anyway.
            Color.clear.overlay(alignment: .topLeading) {
                VStack(spacing: 0) {
                    if model.isDemo { DemoBanner() }
                    #if DEBUG
                    if Showcase.isActive { ShowcaseBanner() }
                    #endif
                    detail(model.selection)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .background(DS.Palette.canvas.ignoresSafeArea())
            .toolbar { MainToolbar() }
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        }
        .toolbar(removing: .title)
        .navigationTitle(L(model.selection.titleKey))
        .overlay { if model.paletteOpen { CommandPalette() } }
        .sheet(item: $model.approving) { ApprovalSheet(target: $0).environment(model).tint(DS.Brand.accent) }
        .sheet(isPresented: $model.welcomeOpen) { WelcomeView().environment(model).tint(DS.Brand.accent) }
    }

    @ViewBuilder private func detail(_ d: Destination) -> some View {
        switch d {
        case .overview: OverviewView()
        case .resources: ResourcesView()
        case .simulators: SimulatorsView()
        case .storage: StorageView()
        case .aiWorkspace: AIWorkspaceView()
        case .recommendations: RecommendationsView()
        case .production: ProductionView()
        case .workloads, .queue: WorkView()
        case .policies: PoliciesView()
        case .sessions: SessionsView()
        case .integrations: IntegrationsView()
        case .settings: SettingsPage()
        case .about: AboutView()
        }
    }
}

// MARK: - Sidebar

extension Destination {
    /// The sidebar entry a page belongs to: the queue is a view of Work, About is reached from the app menu and Settings.
    var sidebarEntry: Destination {
        switch self {
        case .queue: .workloads
        case .about: .settings
        default: self
        }
    }

    static func sidebar(_ list: [Destination]) -> [Destination] { list.filter { $0.sidebarEntry == $0 } }
}

private struct Sidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let selection = Binding<Destination?>(get: { model.selection.sidebarEntry },
                                              set: { if let d = $0, d != model.selection.sidebarEntry { model.selection = d } })
        List(selection: selection) {
            Section { rows(Destination.monitor) }
            Section(L("nav.section.coordinate")) { rows([.workloads, .production, .sessions, .policies]) }
            Section(L("nav.section.app")) { rows(Destination.app) }
        }
        .safeAreaInset(edge: .top) {
            HStack(spacing: DS.Space.s + 2) {
                BrandSymbol(size: 26)
                Text(SRMIdentity.productName).font(.system(size: 15, weight: .bold).width(.expanded))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DS.Space.l)
            .padding(.vertical, DS.Space.s)
            .accessibilityElement(children: .combine)
        }
    }

    private func rows(_ items: [Destination]) -> some View {
        ForEach(Destination.sidebar(items)) { d in
            Label(d == .workloads ? L("nav.work") : L(d.titleKey), systemImage: d.symbol)
                .badge(badge(d))
                .listItemTint(DS.Palette.accent)
                .tag(d)
        }
    }

    /// Counts of things that exist now. Unknown shows nothing rather than zero.
    private func badge(_ d: Destination) -> Text? {
        func text(_ n: Int?) -> Text? { n.flatMap { $0 > 0 ? Text(Fmt.count($0)).monospacedDigit() : nil } }
        let live = model.connection.isConnected ? model.coordinationFacts : nil
        return switch d {
        case .recommendations: text(model.advice?.recommendations.count)
        case .simulators: text(model.simulators?.devices.filter { $0.state == .booted }.count)
        case .workloads: text(live.map { ($0.activeWorkloads ?? 0) + ($0.queuedWorkloads ?? 0) })
        case .production: text(live?.pendingApprovals)
        default: nil
        }
    }
}

/// Persistent, clearly labeled demo indicator (synthetic data never looks like production data).
struct DemoBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: DS.Space.s) {
            Image(systemName: StatusLevel.demo.symbol)
            Text(L("demo.banner.title")).font(DS.Font.bodyStrong)
            Text(L("demo.banner.message")).font(DS.Font.body).lineLimit(1).truncationMode(.tail)
            Spacer()
            Button(L("demo.exit")) { model.exitDemo() }.controlSize(.small)
        }
        .foregroundStyle(DS.Palette.demo)
        .padding(.horizontal, DS.Space.xl)
        .padding(.vertical, DS.Space.s)
        .background(DS.Palette.demo.opacity(0.07))
    }
}

// MARK: - Toolbar

struct MainToolbar: ToolbarContent {
    @Environment(AppModel.self) private var model

    var body: some ToolbarContent {
        ToolbarSpacer(.flexible)
        ToolbarItem(placement: .primaryAction) {
            Button { model.paletteOpen = true } label: { Label(L("palette.open"), systemImage: "magnifyingglass") }
                .help(L("palette.open") + " (⌘K)")
        }
        ToolbarItem(placement: .primaryAction) {
            Button { model.refreshNow() } label: { Label(L("action.refresh"), systemImage: "arrow.clockwise") }
                .help(L("action.refresh.help") + " (⌘R)")
        }
        ToolbarItem(placement: .primaryAction) { ServiceButton() }
    }
}

/// Connection status; its popover holds the service details and the explicit lifecycle actions.
private struct ServiceButton: View {
    @Environment(AppModel.self) private var model
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: DS.Space.xs + 2) {
                StatusDot(level: ConnectionPresentation.level(model.connection))
                Text(ConnectionPresentation.short(model.connection)).font(DS.Font.label)
            }
            .padding(.horizontal, DS.Space.xs)
        }
        .help(L("daemon.menu.help"))
        .popover(isPresented: $open, arrowEdge: .bottom) { ServicePanel().environment(model).tint(DS.Brand.accent) }
    }
}

struct ServicePanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            HStack(spacing: DS.Space.s) {
                Text(L("overview.daemon")).font(DS.Font.sectionTitle)
                Spacer()
                ProvenanceBadge(freshness: model.daemonFreshness)
            }
            NoticeView(level: ConnectionPresentation.level(model.connection), title: ConnectionPresentation.title(model.connection),
                       message: ConnectionPresentation.detail(model.connection)
                           ?? (model.connection.canStartService ? L("daemon.notRunning.explain") : nil))
            if let s = model.daemonStatus {
                VStack(spacing: DS.Space.xxs) {
                    KeyValueRow(key: L("daemon.namespace"), value: s.namespaceKind == .test ? L("daemon.namespace.test") : L("daemon.namespace.default"))
                    KeyValueRow(key: L("daemon.uptime"), value: Fmt.duration(seconds: s.uptimeSeconds))
                    KeyValueRow(key: L("daemon.sessions"), value: Fmt.count(s.activeSessions))
                    KeyValueRow(key: L("daemon.version"), value: "\(s.daemonVersion) · \(L("daemon.protocol")) \(s.protocolVersion)")
                    KeyValueRow(key: L("daemon.footprint"), value: Fmt.bytes(s.process.physFootprintBytes))
                    if let launched = model.launchedForTarget { KeyValueRow(key: L("daemon.launchedByApp"), value: "PID \(launched.pid)") }
                }
            }
            HStack(spacing: DS.Space.s) {
                if model.connection.canStartService {
                    Button(L("daemon.start")) { model.startDaemon() }.buttonStyle(.borderedProminent).disabled(model.startingDaemon)
                }
                if model.launchedForTarget != nil { Button(L("daemon.stopLaunched")) { model.stopLaunchedDaemon() } }
                Spacer()
                if model.isDemo { Button(L("demo.exit")) { model.exitDemo() } } else { Button(L("demo.enter")) { model.enterDemo() } }
            }
        }
        .padding(DS.Space.l)
        .frame(width: 380)
    }
}

// MARK: - Command palette

/// ⌘K: goes to a page or a simulator, or runs a harmless command. It never offers a change to a simulator, a file or an
/// approval; those keep their own pages and confirmations.
struct CommandPalette: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var index = 0
    @FocusState private var focused: Bool

    private struct Item: Identifiable {
        let id: String
        let title: String
        let detail: String
        let symbol: String
        let run: () -> Void
    }

    var body: some View {
        let items = matches
        ZStack(alignment: .top) {
            Color.black.opacity(0.28).ignoresSafeArea().onTapGesture(perform: close).accessibilityHidden(true)
            VStack(spacing: 0) {
                HStack(spacing: DS.Space.m) {
                    Image(systemName: "magnifyingglass").font(.system(size: 16)).foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField(L("palette.placeholder"), text: $query)
                        .textFieldStyle(.plain).font(.system(size: 17)).focused($focused)
                        .onSubmit { run(items) }
                        .onKeyPress(.downArrow) { index = min(items.count - 1, index + 1); return .handled }
                        .onKeyPress(.upArrow) { index = max(0, index - 1); return .handled }
                        .onKeyPress(.escape) { close(); return .handled }
                }
                .padding(DS.Space.l)
                Divider()
                if items.isEmpty {
                    Text(L("palette.none")).font(DS.Font.body).foregroundStyle(.secondary).padding(DS.Space.xl)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(spacing: 2) { ForEach(Array(items.enumerated()), id: \.element.id) { i, item in row(item, i == index) } }
                                .padding(DS.Space.s)
                        }
                        .frame(maxHeight: 340)
                        .fixedSize(horizontal: false, vertical: true)
                        .onChange(of: index) { _, i in if items.indices.contains(i) { proxy.scrollTo(items[i].id) } }
                    }
                }
            }
            .frame(width: 560)
            .background(DS.Palette.surface, in: RoundedRectangle(cornerRadius: DS.Radius.card + 2, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.card + 2, style: .continuous).strokeBorder(DS.Palette.stroke))
            .shadow(color: .black.opacity(0.35), radius: 30, y: 14)
            .padding(.top, 70)
            .accessibilityAddTraits(.isModal)
        }
        .onAppear { focused = true }
        .onChange(of: query) { index = 0 }
    }

    private func row(_ item: Item, _ active: Bool) -> some View {
        Button { close(); item.run() } label: {
            HStack(spacing: DS.Space.m) {
                Image(systemName: item.symbol).frame(width: 22).foregroundStyle(active ? DS.Palette.accent : .secondary)
                Text(item.title).font(DS.Font.body).lineLimit(1)
                Spacer(minLength: DS.Space.m)
                Text(item.detail).font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, DS.Space.m).padding(.vertical, DS.Space.s)
            .background(active ? DS.Palette.accent.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func run(_ items: [Item]) {
        guard items.indices.contains(index) else { return }
        close()
        items[index].run()
    }

    private func close() { model.paletteOpen = false }

    private var matches: [Item] {
        var all = (Destination.monitor + Destination.coordinate + Destination.app).map { d in
            Item(id: "page." + d.rawValue, title: L(d.titleKey), detail: L("palette.kind.page"), symbol: d.symbol) { model.show(d) }
        }
        all += AIWorkspaceTab.allCases.filter { $0 != .overview }.map { t in
            Item(id: "ai." + t.rawValue, title: L("nav.aiWorkspace") + ": " + L(t.titleKey), detail: L("palette.kind.page"),
                 symbol: Destination.aiWorkspace.symbol) { model.aiTab = t; model.show(.aiWorkspace) }
        }
        all.append(Item(id: "cmd.refresh", title: L("action.refresh"), detail: L("palette.kind.command"), symbol: "arrow.clockwise") { model.refreshNow() })
        all.append(Item(id: "cmd.welcome", title: L("menu.welcome"), detail: L("palette.kind.command"), symbol: "hand.wave") { model.welcomeOpen = true })
        let q = query.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty {
            all += model.simulatorRows.map { r in
                Item(id: "sim." + r.udid, title: r.name, detail: r.runtimeName + " · " + DeviceStateText.text(r.state.rawValue), symbol: "iphone") {
                    model.simulatorToShow = r.udid.uppercased()
                    model.show(.simulators)
                }
            }
            all = all.filter { $0.title.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
        return Array(all.prefix(40))
    }
}

// MARK: - Welcome

/// First start (M13): what Loadvian does, what it never does by itself, and two optional choices. Reopened from the Help menu.
struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: DS.Space.m) {
                BrandSymbol(size: 52)
                Text(L("welcome.title")).font(DS.Font.pageTitle).fixedSize(horizontal: false, vertical: true)
                Text(L("welcome.message")).font(.system(size: 14)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(DS.Space.xxl)
            .frame(maxWidth: .infinity, alignment: .leading)
            .midnight(0)
            VStack(alignment: .leading, spacing: DS.Space.l) {
                point("gauge.with.dots.needle.33percent", "welcome.see")
                point("iphone", "welcome.share")
                point("hand.raised", "welcome.control")
                Divider()
                Toggle(L("settings.startup.service"), isOn: $model.preferences.startServiceOnLaunch)
                Toggle(L("settings.menuBar.show"), isOn: $model.preferences.menuBarEnabled)
                HStack {
                    Button(L("welcome.demo")) { dismiss(); model.enterDemo() }
                    Spacer()
                    Button(L("welcome.start")) { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
                .controlSize(.large)
                .padding(.top, DS.Space.xs)
            }
            .padding(DS.Space.xxl)
        }
        .frame(width: 560)
        .background(DS.Palette.canvas)
    }

    private func point(_ symbol: String, _ key: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.m) {
            Image(systemName: symbol).font(.system(size: 16, weight: .medium)).foregroundStyle(DS.Palette.accent).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(L(key + ".title")).font(DS.Font.bodyStrong)
                Text(L(key + ".body")).font(DS.Font.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
