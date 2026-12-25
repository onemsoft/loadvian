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
            Group {
                if model.windowOpen { RootView().id(model.languageCode) } else { Color.clear }
            }
                .environment(model)
                .environment(\.locale, Loc.locale)
                .tint(DS.Brand.accent)
                .frame(minWidth: 920, minHeight: 600)
                .onAppear {
                    model.start()
                    model.setVisible(true)
                }
        }
        .defaultSize(width: 1240, height: 840)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .appInfo) {
                Button(L("menu.about")) { model.show(.about) }
            }
            CommandGroup(replacing: .help) {
                Button(L("menu.welcome")) { model.welcomeOpen = true; model.show(model.selection) }
            }
            CommandMenu(L("menu.view.navigate")) {
                Button(L("palette.open")) { model.paletteOpen = true; model.show(model.selection) }
                    .keyboardShortcut("k", modifiers: .command)
                Divider()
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
                .environment(\.locale, Loc.locale)
                .tint(DS.Brand.accent)
                .id(model.languageCode)
                .frame(width: 660, height: 560)
        }

        // M4-C: the menu bar extra. Its panel content is built only while it is open.
        // SwiftUI writes this binding back on every scene update: assign only real changes, or the
        // preference write re-invalidates the scene and loops.
        MenuBarExtra(isInserted: Binding(get: { model.preferences.menuBarEnabled },
                                         set: { if model.preferences.menuBarEnabled != $0 { model.preferences.menuBarEnabled = $0 } })) {
            MenuBarPanel()
                .environment(model)
                .environment(\.locale, Loc.locale)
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
        // Per window: the menu bar item keeps the application itself visible, so its own notification does not tell when
        // the main window is covered or uncovered.
        for name in [NSApplication.didChangeOcclusionStateNotification, NSWindow.didChangeOcclusionStateNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { AppModel.shared.setVisible(Self.mainWindowVisible(excluding: nil)) }
            })
        }
        // However the window comes back: the panel, the Dock, the Window menu or a notification.
        observers.append(center.addObserver(forName: NSWindow.didBecomeMainNotification, object: nil, queue: .main) { note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated { if let window, Self.isDashboard(window) { AppModel.shared.setWindowOpen(true) } }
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
                if Self.isDashboard(closing) { AppModel.shared.setWindowOpen(false) }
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

    /// The main window, not Settings. SwiftUI names it after its scene.
    private static func isDashboard(_ w: NSWindow) -> Bool { isMainContentWindow(w) && w.identifier?.rawValue.hasPrefix("main") == true }

    private static func anyMainWindowVisible(excluding: NSWindow?) -> Bool {
        NSApp.windows.contains { $0 !== excluding && $0.isVisible && isMainContentWindow($0) }
    }

    private static func mainWindowVisible(excluding: NSWindow?) -> Bool {
        NSApp.windows.contains {
            $0 !== excluding && isMainContentWindow($0) && $0.occlusionState.contains(.visible)
        }
    }
}
