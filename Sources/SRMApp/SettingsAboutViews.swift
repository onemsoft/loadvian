import IPCKit
import LeaseKit
import SRMAppCore
import SRMCore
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
            Section(L("settings.daemon")) {
                LabeledContent(L("settings.socket")) {
                    Text(model.socketPath).font(DS.Font.mono).textSelection(.enabled).lineLimit(2)
                }
                LabeledContent(L("settings.executable")) {
                    Text(DaemonLocator.locate()?.path ?? L("launch.notFound")).font(DS.Font.mono).textSelection(.enabled)
                        .lineLimit(2)
                }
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
            Section(L("settings.demo")) {
                Toggle(L("settings.demo.toggle"), isOn: Binding(get: { model.isDemo },
                                                                set: { $0 ? model.enterDemo() : model.exitDemo() }))
                Text(L("settings.demo.note", model.demoPaths.root)).font(DS.Font.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct AboutView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Page(title: L("nav.about")) {
            Card {
                HStack(spacing: DS.Space.l) {
                    Image(systemName: "square.stack.3d.down.right.fill")
                        .font(.system(size: 40, weight: .regular)).foregroundStyle(DS.Palette.accent)
                    VStack(alignment: .leading, spacing: DS.Space.xs) {
                        Text(SRMIdentity.productName).font(DS.Font.pageTitle)
                        Text(L("about.tagline")).font(DS.Font.body).foregroundStyle(.secondary)
                        HStack(spacing: DS.Space.s) {
                            StatusPill(level: .info, text: "Alpha", showsSymbol: false)
                            Text("\(L("daemon.version")) \(SRMIdentity.version) · \(L("daemon.protocol")) \(IPCProtocol.minimumSupportedVersion)–\(IPCProtocol.maximumSupportedVersion)")
                                .font(DS.Font.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Text(L("about.name.note")).font(DS.Font.caption).foregroundStyle(.secondary)
                Text("Onemsoft Labs").font(DS.Font.body.weight(.semibold))
            }
            Card {
                CardHeader(L("about.safety"), symbol: "lock.shield")
                ForEach(["about.safety.readonly", "about.safety.noMutations", "about.safety.noCleanup",
                         "about.safety.daemon", "about.safety.local"], id: \.self) { k in
                    Label(L(k), systemImage: "checkmark").font(DS.Font.body)
                }
            }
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
