import IPCKit
import LeaseKit
import SRMAppCore
import SRMCore
import ServiceManagement
import SwiftUI

extension SessionRecord: Identifiable {}
extension LeaseRecord: Identifiable {}
extension WorkloadRecord: Identifiable {}

private enum SettingsPane: String, CaseIterable, Identifiable {
    case general, menuBar, notifications, service, advanced
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .menuBar: "menubar.rectangle"
        case .notifications: "bell"
        case .service: "server.rack"
        case .advanced: "wrench.and.screwdriver"
        }
    }
}

/// Settings inside the main window.
struct SettingsPage: View {
    var body: some View {
        SettingsView().frame(maxWidth: 820).frame(maxWidth: .infinity).background(DS.Palette.canvas)
    }
}

/// Settings in panes; the same view serves the main window and the Settings window (⌘,).
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var pane: SettingsPane = .general

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom) {
                Text(L("nav.settings")).font(DS.Font.pageTitle).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(L("menu.about")) { model.show(.about) }.buttonStyle(.borderless)
            }
            .padding(.horizontal, DS.Space.xl).padding(.top, DS.Space.l).padding(.bottom, DS.Space.m)
            Picker(L("nav.settings"), selection: $pane) {
                ForEach(SettingsPane.allCases) { p in Text(L("settings.pane.\(p.rawValue)")).tag(p) }
            }
            .pickerStyle(.segmented).labelsHidden().padding(.horizontal, DS.Space.xl)
            Form { content }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
        }
        .background(DS.Palette.canvas)
    }

    @ViewBuilder private var content: some View {
        @Bindable var model = model
        switch pane {
        case .general:
            Section(L("settings.general")) {
                Picker(L("settings.language"), selection: $model.preferences.language) {
                    Text(L("settings.language.system")).tag(AppLanguage.system)
                    Text("English").tag(AppLanguage.english)
                    Text("Türkçe").tag(AppLanguage.turkish)
                }
                Picker(L("settings.appearance"), selection: $model.preferences.appearance) {
                    Text(L("settings.appearance.system")).tag(AppAppearance.system)
                    Text(L("settings.appearance.light")).tag(AppAppearance.light)
                    Text(L("settings.appearance.dark")).tag(AppAppearance.dark)
                }
                Picker(L("settings.refresh"), selection: $model.preferences.refreshInterval) {
                    ForEach([1.0, 2, 5, 10], id: \.self) { s in Text(Fmt.duration(seconds: s)).tag(s) }
                }
                note(L("settings.refresh.note"))
            }
            StartupSettingsSection()
        case .menuBar:
            Section(L("settings.menuBar")) {
                Toggle(L("settings.menuBar.show"), isOn: $model.preferences.menuBarEnabled)
                Picker(L("settings.menuBar.display"), selection: $model.preferences.menuBarDisplay) {
                    ForEach(MenuBarDisplay.allCases, id: \.self) { d in Text(L("settings.menuBar.display.\(d.rawValue)")).tag(d) }
                }
                .disabled(!model.preferences.menuBarEnabled)
                note(L("settings.menuBar.note"))
            }
        case .notifications:
            NotificationSettingsSection()
        case .service:
            Section(L("settings.daemon")) {
                HStack {
                    StatusDot(level: ConnectionPresentation.level(model.connection))
                    Text(ConnectionPresentation.title(model.connection))
                    Spacer()
                    if model.connection.isConnected {
                        if model.launchedForTarget != nil {
                            Button(L("daemon.stopLaunched")) { model.stopLaunchedDaemon() }
                        }
                    } else {
                        Button(L("daemon.start")) { model.startDaemon() }.disabled(model.startingDaemon)
                    }
                    if let log = model.launchedForTarget?.logPath {
                        Button(L("settings.revealLog")) {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: log)])
                        }
                    }
                }
                if model.connection.isConnected, model.launchedForTarget == nil { note(L("settings.daemon.external")) }
                Toggle(L("settings.stopOnQuit"), isOn: $model.preferences.stopLaunchedDaemonOnQuit)
                note(L("settings.stopOnQuit.note"))
            }
            // M8-E, M8-F.2A: AI history state, read-only (no preference can authorize the production store upgrade).
            Section(L("settings.aiHistory")) {
                LabeledContent(L("settings.aiHistory.state")) {
                    Text(model.aiHistoryAvailability.isDevelopment ? L("ai.history.dev.title")
                         : model.aiHistoryAvailability.isAvailable ? L("ai.history.service.title") : L("ai.history.unavailable.title"))
                }
                note(L("settings.aiHistory.note"))
            }
        case .advanced:
            Section(L("settings.demo")) {
                Toggle(L("settings.demo.toggle"), isOn: Binding(get: { model.isDemo },
                                                                set: { $0 ? model.enterDemo() : model.exitDemo() }))
                note(L("settings.demo.note", model.demoPaths.root))
            }
            Section(L("settings.advanced")) {
                LabeledContent(L("settings.protocol")) {
                    Text("\(IPCProtocol.minimumSupportedVersion)–\(IPCProtocol.maximumSupportedVersion)").font(DS.Font.mono)
                }
                LabeledContent(L("settings.socket")) {
                    Text(model.socketPath).font(DS.Font.mono).textSelection(.enabled).lineLimit(2)
                }
                LabeledContent(L("settings.executable")) {
                    Text(DaemonLocator.locate()?.path ?? L("launch.notFound")).font(DS.Font.mono).textSelection(.enabled)
                        .lineLimit(2)
                }
            }
        }
    }

    private func note(_ s: String) -> some View { Text(s).font(DS.Font.caption).foregroundStyle(.secondary) }
}

/// M4-C notification preferences: master switch (asks for permission when turned on), per-category
/// switches, cooldown and the prolonged-wait threshold, plus a labeled synthetic test notification.
struct NotificationSettingsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let n = $model.preferences.notifications
        let notifier = model.notifier
        Section(L("settings.notifications")) {
            Toggle(L("settings.notifications.enable"), isOn: n.enabled)
            HStack(spacing: DS.Space.s) {
                StatusDot(level: authorizationLevel(notifier.authorization))
                Text(L("settings.notifications.permission.\(authorizationKey(notifier.authorization))"))
                    .font(DS.Font.caption).foregroundStyle(.secondary)
                Spacer()
                if notifier.authorization == .notDetermined {
                    Button(L("settings.notifications.request")) { Task { await notifier.requestAuthorization() } }
                        .controlSize(.small)
                }
                if notifier.authorization == .denied {
                    Button(L("settings.notifications.openSystem")) {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .controlSize(.small)
                }
                if notifier.authorization == .authorized {
                    Button(L("settings.notifications.test")) { notifier.deliverTest() }.controlSize(.small)
                }
            }
            if model.preferences.notifications.enabled {
                ForEach(NotificationCategory.allCases, id: \.self) { c in
                    Toggle(L("notify.\(c.rawValue).setting"), isOn: Binding(
                        get: { model.preferences.notifications.categories.contains(c) },
                        set: { on in
                            if on { model.preferences.notifications.categories.insert(c) }
                            else { model.preferences.notifications.categories.remove(c) }
                        }))
                }
                Picker(L("settings.notifications.cooldown"), selection: n.cooldownSeconds) {
                    ForEach(NotificationSettings.cooldownChoices, id: \.self) { s in Text(Fmt.duration(seconds: s)).tag(s) }
                }
                Picker(L("settings.notifications.wait"), selection: n.prolongedWaitSeconds) {
                    ForEach(NotificationSettings.waitChoices, id: \.self) { s in Text(Fmt.duration(seconds: s)).tag(s) }
                }
            }
            Text(L("settings.notifications.note")).font(DS.Font.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .task { await notifier.refreshAuthorization() }
    }

    private func authorizationKey(_ a: NotificationService.Authorization) -> String {
        switch a {
        case .unsupported: "unsupported"
        case .notDetermined: "notDetermined"
        case .denied: "denied"
        case .authorized: "authorized"
        }
    }

    private func authorizationLevel(_ a: NotificationService.Authorization) -> StatusLevel {
        switch a {
        case .authorized: .normal
        case .denied: .warning
        case .notDetermined, .unsupported: .unknown
        }
    }
}

struct AboutView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Page(title: L("nav.about")) {
            HStack(alignment: .center, spacing: DS.Space.xl) {
                BrandSymbol(size: 72)
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    Text(SRMIdentity.productName).font(DS.Font.hero)
                    Text(L("about.tagline")).font(DS.Font.body).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("\(L("daemon.version")) \(SRMIdentity.version) · \(L("about.byline"))")
                        .font(DS.Font.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer(minLength: 0)
            }
            .padding(DS.Space.xl)
            .midnight()
            Card {
                CardHeader(L("about.safety"), symbol: "lock.shield")
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    ForEach(["about.safety.readonly", "about.safety.production", "about.safety.noMutations",
                             "about.safety.builds", "about.safety.noCleanup", "about.safety.daemon",
                             "about.safety.local"], id: \.self) { k in
                        Label {
                            Text(L(k)).font(DS.Font.body).fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(DS.Palette.normal)
                        }
                    }
                }
            }
            HStack(alignment: .top, spacing: DS.Space.l) {
                Card {
                    CardHeader(L("about.distribution"), symbol: "shippingbox")
                    Text(L("about.distribution.body")).font(DS.Font.body).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Card {
                    CardHeader(L("about.limitations"), symbol: "exclamationmark.bubble")
                    Text(L("about.limitations.body")).font(DS.Font.body).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// M5-C: optional login startup through `SMAppService.mainApp` (the documented API; the app itself is
/// the login item, listed in System Settings → General → Login Items). Off unless the user turns it on;
/// the state shown is always read back from the system, never assumed. Nothing else persists.
struct StartupSettingsSection: View {
    @Environment(AppModel.self) private var model
    @State private var status: SMAppService.Status = SMAppService.mainApp.status
    @State private var failed = false

    var body: some View {
        @Bindable var model = model
        Section(L("settings.startup")) {
            Toggle(L("settings.startup.login"), isOn: Binding(get: { status == .enabled || status == .requiresApproval },
                                                                set: { setLogin($0) }))
            if status == .requiresApproval {
                HStack {
                    Text(L("settings.startup.approval")).font(DS.Font.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(L("settings.notifications.openSystem")) { SMAppService.openSystemSettingsLoginItems() }
                }
            }
            if failed {
                Text(L("settings.startup.failed")).font(DS.Font.caption).foregroundStyle(.secondary)
            }
            Toggle(L("settings.startup.service"), isOn: $model.preferences.startServiceOnLaunch)
            Text(L("settings.startup.note")).font(DS.Font.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { status = SMAppService.mainApp.status }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = SMAppService.mainApp.status  // the user may have approved it in System Settings
        }
    }

    private func setLogin(_ on: Bool) {
        failed = false
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            failed = true
        }
        status = SMAppService.mainApp.status
    }
}
