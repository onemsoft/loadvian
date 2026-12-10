import Foundation

/// Evidence-based compatibility status. "Not mentioned upstream" is never treated as compatible.
public enum CompatibilityStatus: String, Sendable, Hashable, Codable {
    /// Verified on a booted simulator by loadvian (none yet in Phase 02).
    case verifiedCompatible = "verified_compatible"
    /// Upstream source explicitly disables a daemon that backs the capability.
    case verifiedAffected = "verified_affected"
    /// No backing daemon is in the upstream allowlist (SimSlim only disables allowlisted labels); not tested on device.
    case likelyCompatible = "likely_compatible"
    case unknown
    /// Depends on the simulator runtime version.
    case runtimeDependent = "runtime_dependent"
}

public struct CompatibilityEntry: Sendable, Hashable, Codable {
    public var capability: String
    public var status: CompatibilityStatus
    /// Upstream daemons (launchd labels) that the evidence refers to.
    public var daemons: [String]
    /// SimSlim categories to keep enabled (`--except`) to preserve the capability.
    public var keepCategories: [String]
    public var evidence: String
}

public enum CompatibilityProfileID: String, Sendable, Hashable, Codable, CaseIterable {
    /// Stock simulator: no provider changes. Full fidelity for QA and release checks.
    case standard
    /// SimSlim default slimming (all categories disabled). For day-to-day UI/logic development.
    case lightweightDevelopment = "lightweight_development"
}

public struct CompatibilityProfile: Sendable, Hashable, Codable {
    public var id: CompatibilityProfileID
    public var name: String
    public var summary: String
    public var providerID: String?
    public var evidenceSource: String
    public var entries: [CompatibilityEntry]
}

public enum CompatibilityProfiles {
    public static let evidenceSource = "SimSlim v0.16.0 source (profiles.go, features.go, slim.go) and README, reviewed 2026-12-09; no on-device verification yet"

    public static let standard = CompatibilityProfile(
        id: .standard, name: "Standard / Full-fidelity QA",
        summary: "Stock simulator with no provider changes. Use for QA, release checks and anything listed as affected below.",
        providerID: nil, evidenceSource: "Apple simulator baseline", entries: [])

    private static func e(_ capability: String, _ status: CompatibilityStatus, _ daemons: [String],
                          keep: [String] = [], _ evidence: String) -> CompatibilityEntry {
        CompatibilityEntry(capability: capability, status: status, daemons: daemons, keepCategories: keep, evidence: evidence)
    }

    private static func e(_ capability: String, _ status: CompatibilityStatus, _ evidence: String) -> CompatibilityEntry {
        CompatibilityEntry(capability: capability, status: status, daemons: [], keepCategories: [], evidence: evidence)
    }

    private static let allowlistOnly = "SimSlim disables allowlisted labels only; no backing daemon is in the v0.16.0 allowlist. Not tested on a device."

    public static let lightweightDevelopment = CompatibilityProfile(
        id: .lightweightDevelopment, name: "Lightweight Development",
        summary: "SimSlim default profile (all categories disabled). Faster, lighter simulator for UI and logic work; not for QA of the affected capabilities.",
        providerID: "simslim", evidenceSource: evidenceSource,
        entries: [
            e("SwiftUI", .likelyCompatible, allowlistOnly + " Upstream keeps core workflow daemons running."),
            e("UIKit", .likelyCompatible, allowlistOnly + " Upstream keeps core workflow daemons running."),
            e("SpriteKit", .likelyCompatible, "Renders in-process. " + allowlistOnly),
            e("StoreKit / in-app purchase", .verifiedAffected, ["com.apple.storekitd"], keep: ["store"],
              "storekitd is in the store category; listed upstream under what you lose."),
            e("Push notifications (remote)", .verifiedAffected, ["com.apple.apsd"], keep: ["store"],
              "apsd is in the store category in v0.16.0; upstream feature check 'push'."),
            e("Local notifications", .likelyCompatible, allowlistOnly),
            e("CloudKit / iCloud sync", .verifiedAffected, ["com.apple.cloudd"], keep: ["icloud"],
              "cloudd is in the icloud category; upstream feature check 'icloud'."),
            e("Core Location", .likelyCompatible, allowlistOnly + " Simulated locations are set by simctl/Xcode."),
            e("MapKit (map display)", .likelyCompatible, allowlistOnly + " Maps background sync (mapssyncd) is disabled."),
            e("Widgets (WidgetKit)", .verifiedAffected, ["com.apple.chronod"], keep: ["widgets"],
              "chronod is in the widgets category; upstream: widgets stop updating."),
            e("Live Activities", .verifiedAffected, ["com.apple.liveactivitiesd"], keep: ["widgets"],
              "liveactivitiesd is in the widgets category."),
            e("Background tasks (BGTaskScheduler)", .unknown,
              "Scheduling daemons are not in the allowlist, but delivery depends on other services; no evidence either way."),
            e("Accessibility APIs / VoiceOver", .likelyCompatible, allowlistOnly),
            e("Accessibility asset downloads", .verifiedAffected, ["com.apple.accessibility.axassetsd"],
              "axassetsd is disabled; upstream lists accessibility asset downloads under what you lose."),
            e("Photos library and pickers", .verifiedAffected, ["com.apple.assetsd", "com.apple.photoanalysisd"], keep: ["photos"],
              "assetsd is in the photos category; upstream lists Photos/Contacts/Calendar pickers under what you lose."),
            e("Audio/video playback", .likelyCompatible, allowlistOnly),
            e("WebKit page rendering", .likelyCompatible, allowlistOnly),
            e("Web Push, Safe Browsing, Safari sync", .verifiedAffected,
              ["com.apple.webkit.webpushd", "com.apple.Safari.SafeBrowsing.Service"], keep: ["web"],
              "Listed in the web category."),
            e("Universal links / associated domains", .verifiedAffected, ["com.apple.swcd"], keep: ["web"],
              "swcd is in the web category; upstream feature check 'universal-links'."),
            e("Networking (URLSession)", .likelyCompatible, allowlistOnly),
            e("Slimming persistence across simulator reboot", .runtimeDependent,
              "Persistent on iOS/tvOS 18.5+, watchOS 11.5+, visionOS 2.5+; older runtimes are session-only (--no-reboot)."),
        ])

    public static let all: [CompatibilityProfile] = [standard, lightweightDevelopment]
}
