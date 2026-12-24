import Foundation

/// Known application groups. Raw values are part of the JSON contract.
public enum ApplicationKind: String, Sendable, Hashable, Codable, CaseIterable {
    case claudeCodeCLI = "claude_code_cli"
    case claudeDesktop = "claude_desktop"
    case codex
    case cursor
    case xcode
    case xcodebuild
    case xctest
    case simulatorApp = "simulator_app"
    /// CoreSimulator host services shared by all devices. Never divided among devices.
    case coreSimulatorServices = "core_simulator_services"
    /// Processes of one simulator device (launchd_sim subtree matched to a booted UDID).
    case simulatorDevice = "simulator_device"
    /// Simulator runtime processes whose device could not be resolved.
    case simulatorUnresolved = "simulator_unresolved"
    case chrome
    case brave
    /// Another application bundle, grouped by bundle identifier.
    case otherApplication = "other_application"
    /// Same-user macOS services from system locations (/System, /usr/libexec, ...). Some serve an
    /// application (for example WebKit content processes) whose responsible process is not resolved.
    case macosServices = "macos_services"
    /// Interpreters (node, python, ...) with no known ancestor: owner unknown without reading arguments.
    case ambiguousRuntime = "ambiguous_runtime"
    /// Same-user process that matched nothing.
    case unattributed
    /// Processes of other users (root, system daemons): footprint not readable without privileges.
    case otherUsers = "other_users"

    public var label: String {
        switch self {
        case .claudeCodeCLI: "Claude Code CLI"
        case .claudeDesktop: "Claude Desktop"
        case .codex: "Codex"
        case .cursor: "Cursor / Grok Build"
        case .xcode: "Xcode"
        case .xcodebuild: "xcodebuild"
        case .xctest: "XCTest"
        case .simulatorApp: "Simulator.app"
        case .coreSimulatorServices: "CoreSimulator services (shared)"
        case .simulatorDevice: "Simulator device"
        case .simulatorUnresolved: "Simulator runtime (device unresolved)"
        case .chrome: "Google Chrome"
        case .brave: "Brave"
        case .otherApplication: "Other application"
        case .macosServices: "macOS services (same user)"
        case .ambiguousRuntime: "Interpreter (owner unknown)"
        case .unattributed: "Unattributed (same user)"
        case .otherUsers: "Other users / system"
        }
    }

    /// Whether non-bundle child processes may inherit this group through a verified parent chain.
    var isInheritable: Bool {
        switch self {
        case .claudeCodeCLI, .claudeDesktop, .codex, .cursor, .xcode, .xcodebuild, .xctest: true
        default: false
        }
    }
}

/// How a process was matched. Ordered by strength.
public enum MatchBasis: String, Sendable, Hashable, Codable {
    case simulatorSubtree = "simulator_subtree"
    case executableName = "executable_name"
    case bundleMainExecutable = "bundle_main_executable"
    case frameworkPath = "framework_path"
    case inheritedFromAncestor = "inherited_from_ancestor"
    case enclosingBundle = "enclosing_bundle"
    case interpreterWithoutOwner = "interpreter_without_owner"
    case systemPath = "system_path"
    case none
}

/// Ordered, data-only matching rules. Executable-name rules run before bundle rules so that,
/// for example, `xcodebuild` (inside Xcode.app) is never counted as Xcode.
public struct ApplicationRules: Sendable {
    public struct BundleRule: Sendable, Hashable {
        public var kind: ApplicationKind
        public var bundleIdentifiers: Set<String>
        /// Fallback when the Info.plist is unreadable: the `.app` directory name.
        public var bundleNames: Set<String>
    }

    public var executableNames: [(name: String, kind: ApplicationKind)]
    public var bundleRules: [BundleRule]
    /// Path fragments of CoreSimulator host services.
    public var coreSimulatorPathFragments: [String]
    /// Path fragments of simulator runtime roots (processes running inside a device).
    public var simulatorRuntimePathFragments: [String]
    /// Path fragments of a native Claude Code CLI install whose executable is named by version.
    public var claudeCodeInstallPathFragments: [String]
    public var interpreters: Set<String>
    /// Path prefixes of macOS system locations (shells and /usr/bin tools are deliberately excluded).
    public var systemPathPrefixes: [String] = ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/Library/Apple/"]

    public static let standard = ApplicationRules(
        executableNames: [
            ("xcodebuild", .xcodebuild),
            ("xctest", .xctest),
            ("claude", .claudeCodeCLI),
            ("codex", .codex),
            ("cursor-agent", .cursor),
        ],
        bundleRules: [
            BundleRule(kind: .simulatorApp, bundleIdentifiers: ["com.apple.iphonesimulator"], bundleNames: ["Simulator.app"]),
            BundleRule(kind: .xcode, bundleIdentifiers: ["com.apple.dt.Xcode"], bundleNames: ["Xcode.app", "Xcode-beta.app"]),
            BundleRule(kind: .claudeDesktop, bundleIdentifiers: ["com.anthropic.claudefordesktop"], bundleNames: ["Claude.app"]),
            // Cursor ships under a ToDesktop bundle identifier.
            BundleRule(kind: .cursor, bundleIdentifiers: ["com.todesktop.230313mzl4w4u92"], bundleNames: ["Cursor.app", "Grok Build.app"]),
            // Assumption (not verified on the reference host): Codex desktop bundle id.
            BundleRule(kind: .codex, bundleIdentifiers: ["com.openai.codex"], bundleNames: ["Codex.app"]),
            BundleRule(kind: .chrome, bundleIdentifiers: ["com.google.Chrome"], bundleNames: ["Google Chrome.app"]),
            BundleRule(kind: .brave, bundleIdentifiers: ["com.brave.Browser"], bundleNames: ["Brave Browser.app"]),
        ],
        coreSimulatorPathFragments: ["/CoreSimulator.framework/", "/Library/Developer/PrivateFrameworks/CoreSimulator"],
        simulatorRuntimePathFragments: ["/RuntimeRoot/", "/Library/Developer/CoreSimulator/Volumes/",
                                        "/Library/Developer/CoreSimulator/Profiles/Runtimes/"],
        claudeCodeInstallPathFragments: ["/.local/share/claude/versions/", "/.claude/local/"],
        interpreters: ["node", "python", "python3", "ruby", "bun", "deno", "java", "uv", "npx", "npm"]
    )

    public init(executableNames: [(name: String, kind: ApplicationKind)], bundleRules: [BundleRule],
                coreSimulatorPathFragments: [String], simulatorRuntimePathFragments: [String],
                claudeCodeInstallPathFragments: [String], interpreters: Set<String>) {
        self.executableNames = executableNames
        self.bundleRules = bundleRules
        self.coreSimulatorPathFragments = coreSimulatorPathFragments
        self.simulatorRuntimePathFragments = simulatorRuntimePathFragments
        self.claudeCodeInstallPathFragments = claudeCodeInstallPathFragments
        self.interpreters = interpreters
    }

    /// `.app` bundle directories in a path, innermost first.
    static func appBundles(in path: String) -> [String] {
        var bundles: [String] = []
        var current = ""
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            current += "/" + component
            if component.hasSuffix(".app") { bundles.append(current) }
        }
        return bundles.reversed()
    }

    func bundleRule(identifier: String?, bundlePath: String) -> BundleRule? {
        let name = (bundlePath as NSString).lastPathComponent
        // The directory name is a fallback only when the Info.plist could not be read.
        if let identifier { return bundleRules.first(where: { $0.bundleIdentifiers.contains(identifier) }) }
        return bundleRules.first(where: { $0.bundleNames.contains(name) })
    }
}
