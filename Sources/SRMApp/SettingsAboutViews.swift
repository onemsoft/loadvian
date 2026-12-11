import IPCKit
import LeaseKit
import SRMAppCore
import SRMCore
import ServiceManagement
import SwiftUI

extension SessionRecord: Identifiable {}
extension LeaseRecord: Identifiable {}
extension WorkloadRecord: Identifiable {}

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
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
                Text(L("settings.refresh.note")).font(DS.Font.caption).foregroundStyle(.secondary)
            }
            Section(L("settings.menuBar")) {
                Toggle(L("settings.menuBar.show"), isOn: $model.preferences.menuBarEnabled)
                Picker(L("settings.menuBar.display"), selection: $model.preferences.menuBarDisplay) {
                    ForEach(MenuBarDisplay.allCases, id: \.self) { d in Text(L("settings.menuBar.display.\(d.rawValue)")).tag(d) }
                }
                .disabled(!model.preferences.menuBarEnabled)
                Text(L("settings.menuBar.note")).font(DS.Font.caption).foregroundStyle(.secondary)
            }
            StartupSettingsSection()
            NotificationSettingsSection()
            Section(L("settings.daemon")) {
                Toggle(L("settings.stopOnQuit"), isOn: $model.preferences.stopLaunchedDaemonOnQuit)
                Text(L("settings.stopOnQuit.note")).font(DS.Font.caption).foregroundStyle(.secondary)
                HStack {
                    if model.connection.isConnected {
                        if model.launchedForTarget != nil {
                            Button(L("daemon.stopLaunched")) { model.stopLaunchedDaemon() }
                        } else {
                            Text(L("settings.daemon.external")).font(DS.Font.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        Button(L("daemon.start")) { model.startDaemon() }.disabled(model.startingDaemon)
                    }
                    Spacer()
                    if let log = model.launchedForTarget?.logPath {
                        Button(L("settings.revealLog")) {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: log)])
                        }
                    }
                }
            }
            // M8-E, M8-F.2A: AI history state, read-only (no preference can authorize the production store upgrade).
            Section(L("settings.aiHistory")) {
                LabeledContent(L("settings.aiHistory.state")) {
                    Text(model.aiHistoryAvailability.isDevelopment ? L("ai.history.dev.title")
                         : model.aiHistoryAvailability.isAvailable ? L("ai.history.service.title") : L("ai.history.unavailable.title"))
                }
                Text(L("settings.aiHistory.note")).font(DS.Font.caption).foregroundStyle(.secondary)
            }
            Section(L("settings.demo")) {
                Toggle(L("settings.demo.toggle"), isOn: Binding(get: { model.isDemo },
                                                                set: { $0 ? model.enterDemo() : model.exitDemo() }))
                Text(L("settings.demo.note", model.demoPaths.root)).font(DS.Font.caption).foregroundStyle(.secondary)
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
        .formStyle(.grouped)
    }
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
            Card {
                HStack(alignment: .center, spacing: DS.Space.xl) {
                    BrandSymbol(size: 72)
                    VStack(alignment: .leading, spacing: DS.Space.xs) {
                        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                            Text(SRMIdentity.productName).font(.system(size: 26, weight: .semibold))
                        }
                        Text(L("about.byline")).font(DS.Font.body.weight(.medium)).foregroundStyle(.secondary)
                        Text(L("about.tagline")).font(DS.Font.body).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("\(L("daemon.version")) \(SRMIdentity.version)")
                            .font(DS.Font.caption).foregroundStyle(.tertiary).textSelection(.enabled)
                    }
                    Spacer(minLength: 0)
                }
            }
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
