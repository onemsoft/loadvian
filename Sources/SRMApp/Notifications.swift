import AppKit
import Observation
import SRMAppCore
import UserNotifications

/// Native local notifications (M4-C) through `UNUserNotificationCenter`. Local only: no remote
/// notification registration, no telemetry. Permission is requested only after the user turns
/// notifications on. Content is localized at delivery time and limited to category, workload kind,
/// a short opaque id, a simulator name or an approval operation (no paths, labels or processes).
@MainActor
@Observable
final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    enum Authorization: Equatable {
        /// Not a bundled app (e.g. `swift run`): the notification center needs a bundle identity.
        case unsupported
        case notDetermined
        case denied
        case authorized
    }

    private(set) var authorization: Authorization = .unsupported
    private(set) var delivered = 0
    @ObservationIgnored private let center: UNUserNotificationCenter?

    /// The notification center requires a real `.app` bundle with an identifier.
    static var isSupported: Bool {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    override init() {
        center = Self.isSupported ? UNUserNotificationCenter.current() : nil
        super.init()
        center?.delegate = self
        if center != nil { authorization = .notDetermined }
    }

    func refreshAuthorization() async {
        guard let center else { return }
        let settings = await center.notificationSettings()
        authorization = switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: .authorized
        case .denied: .denied
        case .notDetermined: .notDetermined
        @unknown default: .denied
        }
    }

    /// Explicit permission request (alerts and sounds; no badge, no remote registration).
    func requestAuthorization() async {
        guard let center else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
        await refreshAuthorization()
    }

    func deliver(_ events: [NotificationEvent], demo: Bool) {
        guard let center, authorization == .authorized else { return }
        for e in events {
            let content = UNMutableNotificationContent()
            let title = L("notify.\(e.category.rawValue).title")
            content.title = demo ? L("notify.demoPrefix", title) : title
            content.body = e.isBatch ? L("notify.batch", Self.render(e.args).first ?? "")
                                     : Self.format(L("notify.\(e.category.rawValue).body"), Self.render(e.args))
            content.threadIdentifier = e.category.rawValue
            content.userInfo = ["destination": e.destination.rawValue]
            content.sound = Self.withSound.contains(e.category) ? .default : nil
            add(center, UNNotificationRequest(identifier: e.identifier, content: content, trigger: nil))
        }
    }

    /// A clearly labeled synthetic notification for checking permission and appearance.
    func deliverTest() {
        guard let center, authorization == .authorized else { return }
        let content = UNMutableNotificationContent()
        content.title = L("notify.test.title")
        content.body = L("notify.test.body")
        content.threadIdentifier = "test"
        content.userInfo = ["destination": NotificationDestination.overview.rawValue]
        add(center, UNNotificationRequest(identifier: "loadvian.test", content: content, trigger: nil))
    }

    private func add(_ center: UNUserNotificationCenter, _ request: UNNotificationRequest) {
        center.add(request) { error in
            if error == nil { Task { @MainActor in self.delivered += 1 } }
        }
    }

    private static let withSound: Set<NotificationCategory> = [.criticalPressure, .buildFailed, .approvalPending, .daemonLost]

    private static func render(_ args: [NotificationArgument]) -> [String] {
        args.map { a in
            switch a {
            case .count(let n): Fmt.count(n)
            case .minutes(let m): Fmt.duration(seconds: Double(m) * 60)
            case .category(let c): ReasonText.category(c)
            case .operation(let o): L("approval.operation.\(o.rawValue)")
            case .deviceName(let n): n
            case .shortId(let s): s
            }
        }
    }

    private static func format(_ template: String, _ args: [String]) -> String {
        String(format: template, locale: Loc.locale, arguments: args.map { $0 as CVarArg })
    }

    // MARK: UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    /// Opening a notification only navigates to the matching screen; it never acts.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let raw = response.notification.request.content.userInfo["destination"] as? String
        await MainActor.run {
            let destination = raw.flatMap(Destination.init(rawValue:)) ?? .overview
            AppModel.shared.show(destination)
        }
    }
}
