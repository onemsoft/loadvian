import AppKit
import SRMAppCore
import SRMCore
import SwiftUI

/// Loadvian (D-111): main window, menu bar extra and local notifications over one shared model.
@main
struct SimulatorResourceManagerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let model = AppModel.shared

    var body: some Scene {
        Window(SRMIdentity.productName, id: "main") {
            RootView()
                .environment(model)
                .tint(DS.Brand.accent)
                .id(model.languageCode)
                .frame(minWidth: 920, minHeight: 600)
                .onAppear {
                    model.start()
                    model.setVisible(true)
                }
        }
        .defaultSize(width: 1180, height: 780)
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu(L("menu.view.navigate")) {
                ForEach(Array(Destination.allCases.enumerated()), id: \.element) { index, d in
                    // ⌘1…⌘9 and ⌘0 for the first ten destinations; no duplicate equivalents.
                    Button(L(d.titleKey)) { model.show(d) }
                        .keyboardShortcut(index < 10 ? KeyboardShortcut(KeyEquivalent(Character("\((index + 1) % 10)")),
                                                                         modifiers: .command) : nil)
                }
            }
            CommandGroup(after: .toolbar) {
                Button(L("action.refresh")) { model.refreshNow() }.keyboardShortcut("r", modifiers: .command)
            }
        }

        Settings {
            SettingsView()
                .environment(model)
                .tint(DS.Brand.accent)
                .id(model.languageCode)
                .frame(width: 520)
                .padding(DS.Space.l)
        }

        // M4-C: the menu bar extra. Its panel content is built only while it is open.
        // SwiftUI writes this binding back on every scene update: assign only real changes, or the
        // preference write re-invalidates the scene and loops.
        MenuBarExtra(isInserted: Binding(get: { model.preferences.menuBarEnabled },
                                         set: { if model.preferences.menuBarEnabled != $0 { model.preferences.menuBarEnabled = $0 } })) {
            MenuBarPanel()
                .environment(model)
                .tint(DS.Brand.accent)
                .id(model.languageCode)
        } label: {
            MenuBarLabel().environment(model)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel { AppModel.shared }
    private var observers: [NSObjectProtocol] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A SwiftPM executable starts as an accessory process; make it a regular app with a Dock icon.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        // Start here, not in a window: the app keeps working from the menu bar with no window open.
        model.start()
        Task { await model.notifier.refreshAuthorization() }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didChangeOcclusionStateNotification,
                                            object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppModel.shared.setVisible(Self.mainWindowVisible(excluding: nil)) }
        })
        observers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            let closing = note.object as? NSWindow
            MainActor.assumeIsolated {
                guard let closing, Self.isMainContentWindow(closing) else { return }
                // Last main window closed: keep running in the menu bar without a Dock icon.
                if AppModel.shared.preferences.menuBarEnabled, !Self.anyMainWindowVisible(excluding: closing) {
                    NSApp.setActivationPolicy(.accessory)
                }
                AppModel.shared.setVisible(Self.mainWindowVisible(excluding: closing))
            }
        })
    }

    /// Without the menu bar extra the app keeps its Alpha behaviour and quits with its last window.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !model.preferences.menuBarEnabled
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { model.show(model.selection) }
        return true
    }

    /// Quitting in the middle of a simulator change would leave it unverified and reserved.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.optimization.running != nil else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = L("opt.quit.title")
        alert.informativeText = L("opt.quit.message")
        alert.addButton(withTitle: L("opt.quit.keep"))
        alert.addButton(withTitle: L("opt.quit.anyway"))
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.shutdown()
    }

    /// Ordinary titled windows (main window, Settings); the status item panel is not one.
    private static func isMainContentWindow(_ w: NSWindow) -> Bool {
        w.styleMask.contains(.titled) && !(w is NSPanel) && w.canBecomeMain
    }

    private static func anyMainWindowVisible(excluding: NSWindow?) -> Bool {
        NSApp.windows.contains { $0 !== excluding && $0.isVisible && isMainContentWindow($0) }
    }

    private static func mainWindowVisible(excluding: NSWindow?) -> Bool {
        NSApp.windows.contains {
            $0 !== excluding && isMainContentWindow($0) && $0.occlusionState.contains(.visible)
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: $model.selection) {
                Section(L("nav.section.monitor")) { rows(Destination.monitor) }
                Section(L("nav.section.coordinate")) { rows(Destination.coordinate) }
                Section(L("nav.section.app")) { rows(Destination.app) }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
            .safeAreaInset(edge: .top) { SidebarBrand() }
            .safeAreaInset(edge: .bottom) { SidebarFooter().padding(DS.Space.m) }
        } detail: {
            VStack(spacing: 0) {
                if model.isDemo { DemoBanner() }
                #if DEBUG
                if Showcase.isActive { ShowcaseBanner() }
                #endif
                detail(model.selection)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .toolbar { MainToolbar() }
        }
        .navigationTitle(L(model.selection.titleKey))
    }

    @ViewBuilder private func rows(_ items: [Destination]) -> some View {
        ForEach(items) { d in
            Label(L(d.titleKey), systemImage: d.symbol).tag(d)
        }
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
        case .workloads: WorkloadsView()
        case .queue: QueueView()
        case .policies: PoliciesView()
        case .sessions: SessionsView()
        case .integrations: IntegrationsView()
        case .settings: ScrollView { SettingsView().padding(DS.Space.xl).frame(maxWidth: 720, alignment: .leading) }
        case .about: AboutView()
        }
    }
}

/// Persistent, clearly labeled demo indicator (synthetic data never looks like production data).
struct DemoBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: DS.Space.s) {
            Image(systemName: StatusLevel.demo.symbol)
            Text(L("demo.banner.title")).font(DS.Font.body.weight(.semibold))
            Text(L("demo.banner.message")).font(DS.Font.body).lineLimit(1).truncationMode(.tail)
            Spacer()
            Button(L("demo.exit")) { model.exitDemo() }.controlSize(.small)
        }
        .foregroundStyle(DS.Palette.demo)
        .padding(.horizontal, DS.Space.l)
        .padding(.vertical, DS.Space.s)
        .background(DS.Palette.demo.opacity(0.10))
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// Product identity at the top of the sidebar (M5-B): symbol and name, nothing interactive.
struct SidebarBrand: View {
    var body: some View {
        HStack(spacing: DS.Space.s) {
            BrandSymbol(size: 22)
            Text(SRMIdentity.productName).font(.system(size: 14, weight: .semibold))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.Space.l)
        .padding(.top, DS.Space.xs)
        .padding(.bottom, DS.Space.s)
        .accessibilityElement(children: .combine)
    }
}

struct SidebarFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: DS.Space.s) {
            StatusDot(level: ConnectionPresentation.level(model.connection))
            VStack(alignment: .leading, spacing: 0) {
                Text(ConnectionPresentation.title(model.connection)).font(DS.Font.label)
                Text(model.isDemo ? L("target.demo") : L("target.standard")).font(DS.Font.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(DS.Space.s)
        .background(DS.Palette.surface, in: RoundedRectangle(cornerRadius: DS.Radius.control))
    }
}

struct MainToolbar: ToolbarContent {
    @Environment(AppModel.self) private var model

    var body: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            DaemonMenu()
        }
        ToolbarItem(placement: .primaryAction) {
            Button { model.refreshNow() } label: { Label(L("action.refresh"), systemImage: "arrow.clockwise") }
                .help(L("action.refresh.help"))
        }
    }
}

/// Connection status and the explicit daemon lifecycle actions.
struct DaemonMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            Section(ConnectionPresentation.title(model.connection)) {
                if model.connection.canStartService {
                    Button(L("daemon.start")) { model.startDaemon() }
                        .disabled(model.startingDaemon)
                }
                if model.launchedForTarget != nil {
                    Button(L("daemon.stopLaunched")) { model.stopLaunchedDaemon() }
                }
            }
            Section {
                if model.isDemo {
                    Button(L("demo.exit")) { model.exitDemo() }
                } else {
                    Button(L("demo.enter")) { model.enterDemo() }
                }
            }
        } label: {
            HStack(spacing: DS.Space.xs) {
                StatusDot(level: ConnectionPresentation.level(model.connection))
                Text(ConnectionPresentation.short(model.connection)).font(DS.Font.label)
            }
        }
        .menuIndicator(.visible)
        .fixedSize()
        .help(L("daemon.menu.help"))
    }
}
