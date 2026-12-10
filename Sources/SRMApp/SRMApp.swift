import AppKit
import SRMAppCore
import SRMCore
import SwiftUI

/// Simulator Resource Manager (temporary product name, Q-001), M3 Alpha.
@main
struct SimulatorResourceManagerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()

    var body: some Scene {
        Window(SRMIdentity.productName, id: "main") {
            RootView()
                .environment(model)
                .id(model.languageCode)
                .frame(minWidth: 920, minHeight: 600)
                .onAppear {
                    delegate.model = model
                    model.start()
                }
        }
        .defaultSize(width: 1180, height: 780)
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu(L("menu.view.navigate")) {
                ForEach(Array(Destination.allCases.enumerated()), id: \.element) { index, d in
                    Button(L(d.titleKey)) { model.selection = d }
                        .keyboardShortcut(index < 9 ? KeyEquivalent(Character("\(index + 1)")) : "0", modifiers: .command)
                }
            }
            CommandGroup(after: .toolbar) {
                Button(L("action.refresh")) { model.refreshNow() }.keyboardShortcut("r", modifiers: .command)
            }
        }

        Settings {
            SettingsView()
                .environment(model)
                .id(model.languageCode)
                .frame(width: 520)
                .padding(DS.Space.l)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?
    private var observer: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A SwiftPM executable starts as an accessory process; make it a regular app with a Dock icon.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeOcclusionStateNotification,
                                                          object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let delegate = NSApp.delegate as? AppDelegate
                delegate?.model?.setVisible(NSApp.occlusionState.contains(.visible))
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        model?.shutdown()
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
            .safeAreaInset(edge: .bottom) { SidebarFooter().padding(DS.Space.m) }
        } detail: {
            VStack(spacing: 0) {
                if model.isDemo { DemoBanner() }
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
        case .production: ProductionView()
        case .workloads: WorkloadsView()
        case .queue: QueueView()
        case .policies: PoliciesView()
        case .sessions: SessionsView()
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
                if !model.connection.isConnected {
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
