import Foundation

/// App language choice (D-045): follow the system by default, or force English or Turkish.
public enum AppLanguage: String, Sendable, Hashable, CaseIterable, Codable {
    case system
    case english = "en"
    case turkish = "tr"

    /// Officially supported localizations; English is the primary language and the fallback.
    public static let supported = ["en", "tr"]

    /// The localization to use. `system` picks the first supported language in the user's
    /// preferred-language order (`tr-TR` → `tr`), otherwise English.
    public func resolved(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        switch self {
        case .english: return "en"
        case .turkish: return "tr"
        case .system:
            for tag in preferredLanguages {
                let code = Locale(identifier: tag).language.languageCode?.identifier
                    ?? String(tag.prefix(2)).lowercased()
                if Self.supported.contains(code) { return code }
            }
            return "en"
        }
    }
}

public enum AppAppearance: String, Sendable, Hashable, CaseIterable, Codable {
    case system, light, dark
}

/// Persisted user preferences (UserDefaults; nothing else is written by the preference layer).
public struct AppPreferences: Sendable, Hashable {
    public var language: AppLanguage
    public var appearance: AppAppearance
    /// Foreground host sampling interval in seconds (1–10).
    public var refreshInterval: Double
    /// Terminate a daemon this app started when the app quits (never one it did not start).
    public var stopLaunchedDaemonOnQuit: Bool
    /// M4-C: show the menu bar extra (the app keeps running with its main window closed).
    public var menuBarEnabled: Bool
    public var menuBarDisplay: MenuBarDisplay
    public var notifications: NotificationSettings
    /// M5-C: start the standard background service when the app opens (off by default; never the demo).
    public var startServiceOnLaunch: Bool

    public init(language: AppLanguage = .system, appearance: AppAppearance = .system, refreshInterval: Double = 2,
                stopLaunchedDaemonOnQuit: Bool = true, menuBarEnabled: Bool = true, menuBarDisplay: MenuBarDisplay = .icon,
                notifications: NotificationSettings = NotificationSettings(), startServiceOnLaunch: Bool = false) {
        self.startServiceOnLaunch = startServiceOnLaunch
        self.language = language
        self.appearance = appearance
        self.refreshInterval = refreshInterval
        self.stopLaunchedDaemonOnQuit = stopLaunchedDaemonOnQuit
        self.menuBarEnabled = menuBarEnabled
        self.menuBarDisplay = menuBarDisplay
        self.notifications = notifications
    }

    enum Key {
        static let language = "loadvian.language"
        static let appearance = "loadvian.appearance"
        static let refresh = "loadvian.refreshInterval"
        static let stopOnQuit = "loadvian.stopLaunchedDaemonOnQuit"
        static let menuBar = "loadvian.menuBarEnabled"
        static let menuBarDisplay = "loadvian.menuBarDisplay"
        static let notifications = "loadvian.notifications"
        static let startService = "loadvian.startServiceOnLaunch"
    }

    public static func load(_ d: UserDefaults = .standard) -> AppPreferences {
        var p = AppPreferences()
        if let l = d.string(forKey: Key.language).flatMap(AppLanguage.init(rawValue:)) { p.language = l }
        if let a = d.string(forKey: Key.appearance).flatMap(AppAppearance.init(rawValue:)) { p.appearance = a }
        let r = d.double(forKey: Key.refresh)
        if r >= 1 && r <= 10 { p.refreshInterval = r }
        if d.object(forKey: Key.stopOnQuit) != nil { p.stopLaunchedDaemonOnQuit = d.bool(forKey: Key.stopOnQuit) }
        if d.object(forKey: Key.menuBar) != nil { p.menuBarEnabled = d.bool(forKey: Key.menuBar) }
        if let m = d.string(forKey: Key.menuBarDisplay).flatMap(MenuBarDisplay.init(rawValue:)) { p.menuBarDisplay = m }
        if d.object(forKey: Key.startService) != nil { p.startServiceOnLaunch = d.bool(forKey: Key.startService) }
        if let data = d.data(forKey: Key.notifications),
           let n = try? JSONDecoder().decode(NotificationSettings.self, from: data) {
            p.notifications = n.sanitized
        }
        return p
    }

    public func save(_ d: UserDefaults = .standard) {
        d.set(language.rawValue, forKey: Key.language)
        d.set(appearance.rawValue, forKey: Key.appearance)
        d.set(min(10, max(1, refreshInterval)), forKey: Key.refresh)
        d.set(stopLaunchedDaemonOnQuit, forKey: Key.stopOnQuit)
        d.set(menuBarEnabled, forKey: Key.menuBar)
        d.set(menuBarDisplay.rawValue, forKey: Key.menuBarDisplay)
        d.set(startServiceOnLaunch, forKey: Key.startService)
        if let data = try? JSONEncoder().encode(notifications.sanitized) { d.set(data, forKey: Key.notifications) }
    }
}
