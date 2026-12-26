import AdvisorKit
import Foundation

/// Pages of the main window.
public enum Destination: String, CaseIterable, Identifiable, Hashable, Sendable {
    // M8-E: `aiWorkspace` and (M11) `recommendations` are declared last so the existing ⌘1…⌘0 navigation shortcuts keep their order; the
    // sidebar lists them in the Monitor section.
    case overview, resources, simulators, storage, production, workloads, queue, policies, sessions, integrations, settings,
         about, aiWorkspace, recommendations

    public var id: String { rawValue }

    public var symbol: String {
        switch self {
        case .overview: "gauge.with.dots.needle.33percent"
        case .resources: "memorychip"
        case .simulators: "iphone"
        case .storage: "internaldrive"
        case .aiWorkspace: "sparkles.rectangle.stack"
        case .recommendations: "lightbulb"
        case .production: "checkmark.shield"
        case .workloads: "hammer"
        case .queue: "list.number"
        case .policies: "checklist"
        case .sessions: "person.2"
        case .integrations: "puzzlepiece.extension"
        case .settings: "gearshape"
        case .about: "info.circle"
        }
    }

    public var titleKey: String { "nav.\(rawValue)" }

    public static let monitor: [Destination] = [.overview, .recommendations, .resources, .simulators, .storage, .aiWorkspace]
    public static let coordinate: [Destination] = [.production, .workloads, .queue, .policies, .sessions]
    public static let app: [Destination] = [.integrations, .settings, .about]
}

/// Sub-views of the single AI Workspace destination (M8-E, D-191).
public enum AIWorkspaceTab: String, CaseIterable, Identifiable, Hashable, Sendable {
    case overview, providers, growth, projects, cleanup, compatibility
    public var id: String { rawValue }
    public var titleKey: String { "ai.tab.\(rawValue)" }
}

/// Where an advisor action continues in the app (M11): an existing page and what to open on it. Navigation only.
public struct AdvisorRoute: Sendable, Hashable {
    public var page: Destination
    public var aiTab: AIWorkspaceTab?
    public var opensCleanupReview = false
    public var opensMap = false
    public var opensProjects = false
    /// Simulator to select on the Simulators page.
    public var simulator: String?

    public static func make(_ action: RecommendedAction, subjects: [RecommendationSubject] = []) -> AdvisorRoute {
        switch action.destination {
        case .overview: AdvisorRoute(page: .overview)
        case .resources: AdvisorRoute(page: .resources)
        case .simulators: AdvisorRoute(page: .simulators, simulator: subjects.first?.id)
        case .storage: AdvisorRoute(page: .storage, opensCleanupReview: action.kind == .reviewCleanupPlan, opensMap: action.kind == .reviewRecoveryPlan,
                                      opensProjects: action.kind == .searchProjects)
        case .production: AdvisorRoute(page: .production)
        case .queue: AdvisorRoute(page: .queue)
        case .policies: AdvisorRoute(page: .policies)
        case .integrations: AdvisorRoute(page: .integrations)
        case .aiOverview: AdvisorRoute(page: .aiWorkspace, aiTab: .overview)
        case .aiGrowth: AdvisorRoute(page: .aiWorkspace, aiTab: .growth)
        case .aiProjects: AdvisorRoute(page: .aiWorkspace, aiTab: .projects)
        case .aiCleanup: AdvisorRoute(page: .aiWorkspace, aiTab: .cleanup)
        case .aiCompatibility: AdvisorRoute(page: .aiWorkspace, aiTab: .compatibility)
        }
    }
}
