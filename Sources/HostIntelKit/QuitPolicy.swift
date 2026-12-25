import Foundation

// M19 (D-289 item 6): which open app the user may be offered to quit. Pure. The app then sends the ordinary quit request, the
// same as ⌘Q; there is no other way to end a program in Loadvian.

public enum QuitRefusal: String, Sendable, Hashable, CaseIterable {
    /// Its process could not be read, belongs to another user or is another one by now.
    case unidentified
    case system
    case developerTool = "developer_tool"
    case aiTool = "ai_tool"
    /// The app does not say what kind it is, or a kind that developer tools use too.
    case unknownKind = "unknown_kind"
    /// A program that is not part of the app runs below it, such as a shell, a build or a script.
    case workBelow = "work_below"
    /// M21: the only foreign programs below a browser are known helpers of AI apps. They run as long as the browser does, so
    /// they say nothing about whether an agent uses the browser right now. Still a refusal.
    case aiIntegration = "ai_integration"
}

/// The three answers the user sees (M21-D).
public enum QuitState: String, Sendable, Hashable, CaseIterable {
    case safeToAsk = "safe_to_ask"
    /// Known AI integration, activity unknown.
    case aiIntegration = "ai_integration"
    /// Active work, an unknown helper, or an app Loadvian does not offer.
    case blocked
}

/// An AI app whose browser extension keeps a helper program running below the browser.
public enum BrowserIntegration: String, Sendable, Hashable, CaseIterable, Comparable {
    case claude, chatGPT = "chatgpt"

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    /// Signatures of the helpers, read on the reference Mac on 2026-12-25. Claude Code can be such a helper too, but it is the same
    /// program as a working session, so it is not in the list and counts as work.
    static func of(_ s: CodeSigner) -> BrowserIntegration? {
        switch (s.team, s.identifier) {
        case ("Q6L2SF6YDW", "chrome-native-host"): .claude
        case ("2DC432GLL2", "extension-host"): .chatGPT
        default: nil
        }
    }
}

/// What macOS says about one open app.
public struct OpenApp: Sendable, Hashable {
    public var pid: Int32
    public var bundleIdentifier: String?
    /// Path of the `.app` folder.
    public var bundlePath: String?
    /// `LSApplicationCategoryType` of its Info.plist.
    public var category: String?

    public init(pid: Int32, bundleIdentifier: String?, bundlePath: String?, category: String?) {
        self.pid = pid
        self.bundleIdentifier = bundleIdentifier
        self.bundlePath = bundlePath
        self.category = category
    }
}

public struct QuitAssessment: Sendable, Hashable {
    /// The process this holds for. It has to be the same one when the request is sent.
    public var identity: ProcessIdentity?
    public var refusal: QuitRefusal?
    /// The app and the processes it started. Helpers that macOS started for it are missing, so it is a lower bound.
    public var memoryBytes: UInt64?
    /// With `aiIntegration` only.
    public var integrations: [BrowserIntegration]

    public init(identity: ProcessIdentity? = nil, refusal: QuitRefusal? = nil, memoryBytes: UInt64? = nil, integrations: [BrowserIntegration] = []) {
        self.identity = identity
        self.refusal = refusal
        self.memoryBytes = memoryBytes
        self.integrations = integrations
    }

    public var state: QuitState { refusal == nil ? .safeToAsk : refusal == .aiIntegration ? .aiIntegration : .blocked }

    /// Large enough that the user should see why it is not offered, without asking for the whole list.
    public static let significantBytes: UInt64 = 500_000_000
    public var isSignificantRefusal: Bool { refusal != nil && refusal != .system && (memoryBytes ?? 0) >= Self.significantBytes }
}

public enum QuitPolicy {
    static let ai = ["com.anthropic.", "com.openai.", "com.todesktop.", "ai.x.", "com.exafunction.", "com.github.copilot"]
    /// Developer tools that do not all say so in their category.
    static let developer = ["com.apple.dt.", "com.apple.iphonesimulator", "com.apple.Terminal", "com.apple.Instruments", "com.googlecode.iterm2", "dev.warp.", "com.mitchellh.ghostty",
                            "net.kovidgoyal.kitty", "org.alacritty", "io.alacritty", "com.github.wez.wezterm", "co.zeit.hyper", "org.tabby", "com.microsoft.VSCode", "com.vscodium", "com.jetbrains.",
                            "com.google.android.studio", "com.sublimetext.", "com.sublimemerge", "dev.zed.", "com.panic.", "com.barebones.bbedit", "com.macromates.", "org.vim.", "org.gnu.Emacs",
                            "com.docker.", "dev.kdrag0n.MacVirt", "dev.orbstack.", "com.utmapp.", "com.parallels.", "com.vmware.", "org.virtualbox.", "com.github.GitHubClient", "com.beyondcode.",
                            "de.beyondco.", "com.tinyapp.", "com.sequel-ace.", "com.postmanlabs."]
    /// Kinds of apps that are offered. Everything else, such as utilities, may be a tool that a list of names misses.
    static let ordinary: Set<String> = Set(["books", "business", "education", "entertainment", "finance", "food-and-drink", "games", "graphics-design", "healthcare-fitness", "lifestyle",
                                            "medical", "music", "news", "photography", "productivity", "reference", "social-networking", "sports", "travel", "video", "weather"]
        .map { "public.app-category." + $0 })
    /// Browsers and mail that name another kind or none.
    static let known: Set<String> = ["com.apple.Safari", "com.apple.mail", "com.google.Chrome", "com.brave.Browser", "org.mozilla.firefox", "com.microsoft.edgemac", "com.operasoftware.Opera",
                                     "com.vivaldi.Vivaldi", "company.thebrowser.Browser"]
    public static func isBrowser(_ id: String) -> Bool { known.contains(id) && id != "com.apple.mail" }
    /// Who has to have signed a browser, where that was checked (2026-12-25). Safari is part of macOS and has no team.
    static let browserTeams = ["com.google.Chrome": "EQHXZ8M8AV", "com.brave.Browser": "KL8N8XSYF4", "org.mozilla.firefox": "43AQ936H96"]
    static let system: Set<String> = ["com.apple.finder", "com.apple.dock", "com.apple.systempreferences", "com.apple.ActivityMonitor", "com.apple.loginwindow", "com.onemsoft.labs.loadvian"]

    /// - Parameters:
    ///   - processes: the process table read just now.
    ///   - signer: who signed a running program. Without an answer nothing is recognized, which refuses as before.
    public static func assess(_ app: OpenApp, processes: [Int32: ProcessRecord], currentUID: UInt32, rules: ApplicationRules = .standard,
                              signer: (ProcessRecord) -> CodeSigner? = { _ in nil }) -> QuitAssessment {
        guard let p = processes[app.pid], p.uid == currentUID, let id = app.bundleIdentifier, let bundle = app.bundlePath, p.executablePath?.hasPrefix(bundle + "/") == true else {
            return QuitAssessment(identity: nil, refusal: .unidentified, memoryBytes: nil)
        }
        var below: [ProcessRecord] = []
        var seen: Set<Int32> = [app.pid]
        // Helpers inside the app that macOS started for it hang below launchd; what they run counts as well.
        let helpers = processes.values.filter { $0.identity.pid != app.pid && $0.executablePath?.hasPrefix(bundle + "/") == true && seen.insert($0.identity.pid).inserted }
        below += helpers
        var level = [app.pid] + helpers.map(\.identity.pid)
        let children = Dictionary(grouping: processes.values, by: \.parentPID)
        while !level.isEmpty {
            let next = level.flatMap { children[$0] ?? [] }.filter { seen.insert($0.identity.pid).inserted }
            below += next
            level = next.map(\.identity.pid)
        }
        var out = QuitAssessment(identity: p.identity, refusal: nil, memoryBytes: nil)
        let sizes = ([p] + below).map { $0.footprintBytes.isValid ? $0.footprintBytes.value : nil }
        if !sizes.contains(nil) { out.memoryBytes = sizes.compactMap { $0 }.reduce(0) { $0 &+ $1 } }
        out.refusal = refusal(id, bundle: bundle, category: app.category, below: below, rules: rules)
        guard out.refusal == nil || out.refusal == .workBelow, let team = browserTeams[id] else { return out }
        if let s = signer(p), s.team != team || s.identifier != id {
            // Something else under the name of a browser.
            out.refusal = .unidentified
        } else if out.refusal == .workBelow, signer(p) != nil {
            let foreign = below.filter { !isOwn($0, bundle, rules) }
            // A helper that runs something itself is doing work.
            let found = foreign.map { h in children[h.identity.pid] == nil ? signer(h).flatMap(BrowserIntegration.of) : nil }
            if !found.contains(nil) {
                out.refusal = .aiIntegration
                out.integrations = Set(found.compactMap { $0 }).sorted()
            }
        }
        return out
    }

    private static func isOwn(_ p: ProcessRecord, _ bundle: String, _ rules: ApplicationRules) -> Bool {
        guard let path = p.executablePath else { return false }
        return path.hasPrefix(bundle + "/") || rules.systemPathPrefixes.contains { path.hasPrefix($0) }
    }

    private static func refusal(_ id: String, bundle: String, category: String?, below: [ProcessRecord], rules: ApplicationRules) -> QuitRefusal? {
        func has(_ list: [String]) -> Bool { list.contains { id.lowercased().hasPrefix($0.lowercased()) } }
        if system.contains(id) { return .system }
        if has(ai) { return .aiTool }
        let name = (bundle as NSString).lastPathComponent
        for r in rules.bundleRules where r.bundleIdentifiers.contains(id) || r.bundleNames.contains(name) {
            switch r.kind {
            case .chrome, .brave: break
            case .claudeDesktop, .cursor, .codex: return .aiTool
            default: return .developerTool
            }
        }
        if has(developer) || category == "public.app-category.developer-tools" { return .developerTool }
        if !below.allSatisfy({ isOwn($0, bundle, rules) }) { return .workBelow }
        return category.map(ordinary.contains) == true || known.contains(id) || category?.hasSuffix("-games") == true ? nil : .unknownKind
    }
}
