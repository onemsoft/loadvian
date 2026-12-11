import Foundation

/// The fixed AI provider roots validated in M8-A (D-168, restricted to metadata inventory).
///
/// Evidence: Claude Code layout from https://code.claude.com/docs/en/claude-directory (2026-12-11);
/// Codex from https://learn.chatgpt.com/docs/config-file/ and github.com/openai/codex `codex-rs/state`
/// (`main`, not the installed build, Q-054); Cursor and both desktop apps from local observation only
/// (Cursor documentation was unreachable, Q-053). These roots are separate from `StorageRoot.all`, so no
/// cleanup planner or executor can consume them.
public enum AIRootCatalog {
    private typealias C = AIArtifactCategory
    private typealias R = AIClassificationRule

    // MARK: Shared web-engine categories (Electron/Chromium profiles of the desktop apps)

    private static func webState(_ family: String) -> R {
        R([.path("Cookies"), .path("Cookies-journal"), .path("Local Storage"), .path("Session Storage"),
           .path("IndexedDB"), .path("Partitions"), .path("WebStorage"), .prefix("Trust Tokens"),
           .path("TransportSecurity"), .prefix("DIPS"), .prefix("SharedStorage"), .path("Network Persistent State"),
           .path("Service Worker"), .path("Default"), .path("File System"), .path("Extension State")],
          C("\(family).web-and-account-state", .p0, "Embedded web engine profile: cookies, storage, sign-in state",
            .localObservation))
    }

    private static func webCache(_ family: String) -> R {
        R([.path("Cache"), .path("Cache.noindex"), .path("Code Cache"), .path("GPUCache"), .path("GPUPersistentCache"),
           .path("DawnGraphiteCache"), .path("DawnWebGPUCache"), .path("GraphiteDawnCache"), .path("GrShaderCache"),
           .path("ShaderCache"), .path("Shared Dictionary"), .path("blob_storage"), .path("VideoDecodeStats"),
           .path("CachedData"), .path("CachedExtensionVSIXs"), .path("CachedProfilesData"), .path("component_crx_cache")],
          C("\(family).web-engine-cache", .px,
            "Embedded web engine caches; regenerability not verified for this version", .localObservation))
    }

    private static func crashReports(_ family: String) -> R {
        R([.path("Crashpad"), .path("sentry")],
          C("\(family).crash-reports", .px, "Crash reporter state", .localObservation))
    }

    // MARK: Claude

    static let claudeHome = AIStorageRootSpec(
        id: "claude-home", homeRelativePath: ".claude", kind: .directory,
        owners: [.claudeCodeCLI, .claudeDesktop], groupDepth: 1,
        defaultCategory: C("claude.unclassified", .px, "Undocumented Claude Code data", .localObservation),
        rules: [
            R([.path(".credentials.json")], C("claude.credentials", .p0, "Login credentials", .officialDocumentation)),
            R([.path("projects")], C("claude.sessions", .p1, "Session transcripts and per-project memory", .officialDocumentation)),
            R([.path("history.jsonl")], C("claude.prompt-history", .p1, "Prompt history", .officialDocumentation)),
            R([.path("sessions"), .path("tasks"), .path("plans"), .path("todos"), .path("agent-memory"), .path("jobs"),
               .path("daemon")],
              C("claude.session-state", .p1, "Running-session markers, tasks, plans, agent memory, background jobs",
                .officialDocumentation)),
            R([.path("file-history")], C("claude.checkpoints", .p2, "Checkpoint pre-edit snapshots", .officialDocumentation)),
            R([.path("backups")], C("claude.state-backups", .p2, "Backups of the account state file", .officialDocumentation)),
            R([.path("settings.json"), .path("settings.local.json"), .path("CLAUDE.md"), .path("keybindings.json"),
               .path("plugins"), .path("skills"), .path("agents"), .path("commands"), .path("rules"), .path("workflows"),
               .path("output-styles"), .path("themes"), .path("hooks")],
              C("claude.configuration-and-extensions", .p3, "User settings, instructions, plugins, skills, agents",
                .officialDocumentation)),
            R([.path("debug")], C("claude.debug-logs", .p5, "Debug logs", .officialDocumentation)),
            R([.path("shell-snapshots")], C("claude.shell-snapshots", .p6, "Shell environment snapshots", .officialDocumentation)),
            R([.path("cache"), .path("stats-cache.json")],
              C("claude.cache", .px, "Documented cache files; regenerability not verified", .officialDocumentation)),
            R([.path("statsig"), .path("logs")], C("claude.legacy", .px, "Legacy data, no longer written", .officialDocumentation)),
        ],
        overrideVariable: "CLAUDE_CONFIG_DIR")

    static let claudeStateFile = AIStorageRootSpec(
        id: "claude-state-file", homeRelativePath: ".claude.json", kind: .file,
        owners: [.claudeCodeCLI, .claudeDesktop], groupDepth: 0,
        defaultCategory: C("claude.account-state", .p0, "Account details, project trust, personal MCP servers",
                           .officialDocumentation),
        overrideVariable: "CLAUDE_CONFIG_DIR")

    static let claudeCLIInstall = AIStorageRootSpec(
        id: "claude-cli-install", homeRelativePath: ".local/share/claude", kind: .directory,
        owners: [.claudeCodeCLI], groupDepth: 1,
        defaultCategory: C("claude.cli-binaries", .p3, "Installed Claude Code CLI builds", .localObservation))

    static let claudeCLICache = AIStorageRootSpec(
        id: "claude-cli-cache", homeRelativePath: "Library/Caches/claude-cli-nodejs", kind: .directory,
        owners: [.claudeCodeCLI], groupDepth: 0,
        defaultCategory: C("claude.cli-path-cache", .px, "Per-working-directory cache keyed by encoded paths",
                           .localObservation))

    static let claudeDesktopSupport = AIStorageRootSpec(
        id: "claude-desktop-support", homeRelativePath: "Library/Application Support/Claude", kind: .directory,
        owners: [.claudeDesktop], groupDepth: 1,
        defaultCategory: C("claude-desktop.unclassified", .px, "Undocumented Claude Desktop data", .localObservation),
        rules: [
            webState("claude-desktop"), webCache("claude-desktop"), crashReports("claude-desktop"),
            R([.path("buddy-tokens.json"), .path("ant-did"), .path("ant-device-registry.json"),
               .path("claude_desktop_config.json")],
              C("claude-desktop.account-and-mcp-config", .p0, "Device identity, tokens and MCP server configuration",
                .localObservation)),
            R([.path("claude-code-sessions"), .path("local-agent-mode-sessions"), .path("side-session-notes")],
              C("claude-desktop.sessions", .p1, "Desktop session state", .localObservation)),
            R([.path("vm_bundles")],
              C("claude-desktop.vm-bundles", .p3, "VM images used by the app; purpose not documented (Q-056)",
                .localObservation)),
            R([.prefix("claude-code")],
              C("claude-desktop.bundled-claude-code", .p3, "Claude Code builds bundled per channel", .localObservation)),
            R([.path("config.json"), .path("Preferences"), .path("Local State"), .path("window-state.json")],
              C("claude-desktop.configuration", .p3, "Application configuration", .localObservation)),
        ])

    static let claudeDesktopLogs = AIStorageRootSpec(
        id: "claude-desktop-logs", homeRelativePath: "Library/Logs/Claude", kind: .directory,
        owners: [.claudeDesktop], groupDepth: 0,
        defaultCategory: C("claude-desktop.logs", .p5, "Application logs", .localObservation))

    static let claudeDesktopCaches = AIStorageRootSpec(
        id: "claude-desktop-caches", homeRelativePath: "Library/Caches/com.anthropic.claudefordesktop", kind: .directory,
        owners: [.claudeDesktop], groupDepth: 0,
        defaultCategory: C("claude-desktop.cache", .px, "Application cache; regenerability not verified", .localObservation))

    static let claudeDesktopUpdater = AIStorageRootSpec(
        id: "claude-desktop-updater", homeRelativePath: "Library/Caches/com.anthropic.claudefordesktop.ShipIt",
        kind: .directory, owners: [.claudeDesktop], groupDepth: 0,
        defaultCategory: C("claude-desktop.updater", .px, "Updater state", .localObservation))

    static let claudeDesktopHTTP = AIStorageRootSpec(
        id: "claude-desktop-http", homeRelativePath: "Library/HTTPStorages/com.anthropic.claudefordesktop",
        kind: .directory, owners: [.claudeDesktop], groupDepth: 0,
        defaultCategory: C("claude-desktop.http-storage", .p0, "HTTP cookies and storage", .localObservation))

    // MARK: Cursor (local observation only, Q-053)

    static let cursorSupport = AIStorageRootSpec(
        id: "cursor-support", homeRelativePath: "Library/Application Support/Cursor", kind: .directory,
        owners: [.cursorIDE], groupDepth: 2,
        defaultCategory: C("cursor.unclassified", .px, "Unclassified Cursor application data", .localObservation),
        rules: [
            webState("cursor"), webCache("cursor"), crashReports("cursor"),
            R([.path("machineid")], C("cursor.device-identity", .p0, "Device identifier", .localObservation)),
            R([.path("User/globalStorage")],
              C("cursor.global-state", .p1, "Global state database and agent stores; may contain chat history",
                .localObservation)),
            R([.path("AgentStores"), .path("agent-harness")],
              C("cursor.agent-state", .p1, "Agent state", .localObservation)),
            R([.path("snapshots")],
              C("cursor.snapshots", .p2, "Snapshot object stores and per-workspace roots (checkpoints, shared)",
                .localObservation)),
            R([.path("User/History")], C("cursor.local-history", .p2, "Local file edit history", .localObservation)),
            R([.path("Backups"), .path("emergency-profiles")], C("cursor.backups", .p2, "Backups", .localObservation)),
            R([.path("User/workspaceStorage")],
              C("cursor.workspace-state", .p3, "Per-workspace state", .localObservation)),
            R([.path("User/settings.json"), .path("User/keybindings.json"), .path("User/snippets"),
               .path("Preferences"), .path("Local State"), .path("languagepacks.json")],
              C("cursor.configuration", .p3, "User configuration", .localObservation)),
            R([.path("logs")], C("cursor.logs", .p5, "Application logs", .localObservation)),
        ])

    static let cursorHome = AIStorageRootSpec(
        id: "cursor-home", homeRelativePath: ".cursor", kind: .directory,
        owners: [.cursorIDE], groupDepth: 1,
        defaultCategory: C("cursor.home-unclassified", .px, "Unclassified Cursor user data", .localObservation),
        rules: [
            R([.path("mcp.json"), .path("mcp.json.bak"), .path("cli-config.json")],
              C("cursor.mcp-and-cli-config", .p0, "MCP and CLI configuration (may hold secrets)", .localObservation)),
            R([.path("projects"), .path("plans"), .path("ai-tracking")],
              C("cursor.project-agent-data", .p1, "Per-project agent data, plans, tracking", .localObservation)),
            R([.path("extensions"), .path("plugins"), .path("skills"), .path("skills-cursor"), .path("agents"),
               .path("hooks"), .path("hooks.json"), .path("sandbox-policies"), .path("argv.json"),
               .path("ide_state.json"), .path("agent-cli-state.json")],
              C("cursor.extensions-and-configuration", .p3, "Extensions, plugins and configuration", .localObservation)),
            R([.path("browser-logs")], C("cursor.browser-logs", .p5, "Browser logs", .localObservation)),
        ])

    static let cursorCaches = AIStorageRootSpec(
        id: "cursor-caches", homeRelativePath: "Library/Caches/com.todesktop.230313mzl4w4u92", kind: .directory,
        owners: [.cursorIDE], groupDepth: 0,
        defaultCategory: C("cursor.cache", .px, "Application cache; regenerability not verified", .localObservation))

    static let cursorUpdater = AIStorageRootSpec(
        id: "cursor-updater", homeRelativePath: "Library/Caches/com.todesktop.230313mzl4w4u92.ShipIt", kind: .directory,
        owners: [.cursorIDE], groupDepth: 0,
        defaultCategory: C("cursor.updater", .px, "Updater state", .localObservation))

    static let cursorCompileCache = AIStorageRootSpec(
        id: "cursor-compile-cache", homeRelativePath: "Library/Caches/cursor-compile-cache", kind: .directory,
        owners: [.cursorIDE], groupDepth: 0,
        defaultCategory: C("cursor.compile-cache", .px, "Compile cache; regenerability not verified", .localObservation))

    static let cursorHTTP = AIStorageRootSpec(
        id: "cursor-http", homeRelativePath: "Library/HTTPStorages/com.todesktop.230313mzl4w4u92", kind: .directory,
        owners: [.cursorIDE], groupDepth: 0,
        defaultCategory: C("cursor.http-storage", .p0, "HTTP cookies and storage", .localObservation))

    // MARK: Codex

    static let codexHome = AIStorageRootSpec(
        id: "codex-home", homeRelativePath: ".codex", kind: .directory,
        owners: [.codexCLI, .codexDesktop], groupDepth: 1,
        defaultCategory: C("codex.unclassified", .px, "Unclassified Codex data", .localObservation),
        rules: [
            R([.prefix("auth."), .path("auth.lock"), .path("mcp-oauth-locks"), .path("installation_id"),
               .path("config.toml"), .suffix(".config.toml")],
              C("codex.credentials-and-config", .p0, "Credentials and configuration (may hold secrets)",
                .officialDocumentation)),
            R([.path("sessions"), .path("archived_sessions"), .prefix("session_index"), .path("history.jsonl"),
               .path("thread-writer-locks"), .path("rollout-migrations")],
              C("codex.sessions", .p1, "Session rollouts, archives and history", .officialDocumentation)),
            R([.suffix(".sqlite"), .suffix(".sqlite-wal"), .suffix(".sqlite-shm"), .suffix(".sqlite-journal"),
               .path("sqlite"), .prefix(".sqlite-maintenance")],
              C("codex.databases", .p1, "State, thread, log, memory and queue databases with WAL/SHM files",
                .vendorSource)),
            R([.prefix("memories"), .path("goals"), .path("worktrees"), .path("generated_images"), .path("visualizations"),
               .path("attachments"), .path("dictation-history"), .path("transcription-history.jsonl"),
               .path("ambient-suggestions"), .path("plans")],
              C("codex.user-data", .p1, "Memories, worktrees and user-generated outputs", .localObservation)),
            R([.path("AGENTS.md"), .path("rules"), .path("skills"), .path("plugins"), .path("agents"),
               .path("vendor_imports"), .path("code-review-plugin"), .prefix(".codex-global-state.json"),
               .path("pets")],
              C("codex.configuration-and-extensions", .p3, "Instructions, skills, plugins and application state",
                .localObservation)),
            R([.path("log")], C("codex.logs", .p5, "Log directory", .officialDocumentation)),
            R([.path(".tmp"), .path("tmp"), .prefix("..codex-global-state.json.tmp-"), .path("shell_snapshots")],
              C("codex.temporary", .p6, "Temporary runtime artifacts; ownership and inactivity unverified",
                .localObservation)),
            R([.path("cache"), .path("models_cache.json")],
              C("codex.cache", .px, "Cache; regenerability not verified", .localObservation)),
        ],
        overrideVariable: "CODEX_HOME")

    static let codexDesktopSupport = AIStorageRootSpec(
        id: "codex-desktop-support", homeRelativePath: "Library/Application Support/Codex", kind: .directory,
        owners: [.codexDesktop], groupDepth: 1,
        defaultCategory: C("codex-desktop.unclassified", .px, "Unclassified Codex Desktop data", .localObservation),
        rules: [
            webState("codex-desktop"), webCache("codex-desktop"), crashReports("codex-desktop"),
            R([.path("artifact-sessions")], C("codex-desktop.artifact-sessions", .p1, "Artifact sessions", .localObservation)),
        ])

    static let codexDesktopAppSupport = AIStorageRootSpec(
        id: "codex-desktop-app-state", homeRelativePath: "Library/Application Support/com.openai.codex", kind: .directory,
        owners: [.codexDesktop], groupDepth: 0,
        defaultCategory: C("codex-desktop.app-state", .p3, "Application state", .localObservation))

    static let codexDesktopChatSupport = AIStorageRootSpec(
        id: "codex-desktop-chat-state", homeRelativePath: "Library/Application Support/com.openai.chat", kind: .directory,
        owners: [.codexDesktop], groupDepth: 0,
        defaultCategory: C("codex-desktop.chat-state", .px, "Undocumented application state", .localObservation))

    static let codexDesktopCaches = AIStorageRootSpec(
        id: "codex-desktop-caches", homeRelativePath: "Library/Caches/Codex", kind: .directory,
        owners: [.codexDesktop], groupDepth: 0,
        defaultCategory: C("codex-desktop.cache", .px, "Application cache; regenerability not verified", .localObservation))

    static let codexDesktopBundleCaches = AIStorageRootSpec(
        id: "codex-desktop-bundle-caches", homeRelativePath: "Library/Caches/com.openai.codex", kind: .directory,
        owners: [.codexDesktop], groupDepth: 0,
        defaultCategory: C("codex-desktop.cache", .px, "Application cache; regenerability not verified", .localObservation))

    static let codexComputerUseCaches = AIStorageRootSpec(
        id: "codex-computer-use-caches", homeRelativePath: "Library/Caches/com.openai.sky.CUAService", kind: .directory,
        owners: [.codexDesktop], groupDepth: 0,
        defaultCategory: C("codex-desktop.computer-use-cache", .px, "Computer-use service cache", .localObservation))

    static let codexComputerUseCLICaches = AIStorageRootSpec(
        id: "codex-computer-use-cli-caches", homeRelativePath: "Library/Caches/com.openai.sky.CUAService.cli",
        kind: .directory, owners: [.codexDesktop], groupDepth: 0,
        defaultCategory: C("codex-desktop.computer-use-cache", .px, "Computer-use service cache", .localObservation))

    static let codexDesktopLogs = AIStorageRootSpec(
        id: "codex-desktop-logs", homeRelativePath: "Library/Logs/com.openai.codex", kind: .directory,
        owners: [.codexDesktop], groupDepth: 0,
        defaultCategory: C("codex-desktop.logs", .p5, "Application logs", .localObservation))

    static let codexDesktopHTTP = AIStorageRootSpec(
        id: "codex-desktop-http", homeRelativePath: "Library/HTTPStorages/com.openai.codex", kind: .directory,
        owners: [.codexDesktop], groupDepth: 0,
        defaultCategory: C("codex-desktop.http-storage", .p0, "HTTP cookies and storage", .localObservation))

    static let codexDesktopCookies = AIStorageRootSpec(
        id: "codex-desktop-cookies", homeRelativePath: "Library/HTTPStorages/com.openai.codex.binarycookies", kind: .file,
        owners: [.codexDesktop], groupDepth: 0,
        defaultCategory: C("codex-desktop.http-storage", .p0, "HTTP cookies", .localObservation))

    /// Every supported root, in a stable order.
    public static let all: [AIStorageRootSpec] = [
        claudeHome, claudeStateFile, claudeCLIInstall, claudeCLICache,
        claudeDesktopSupport, claudeDesktopLogs, claudeDesktopCaches, claudeDesktopUpdater, claudeDesktopHTTP,
        cursorSupport, cursorHome, cursorCaches, cursorUpdater, cursorCompileCache, cursorHTTP,
        codexHome, codexDesktopSupport, codexDesktopAppSupport, codexDesktopChatSupport, codexDesktopCaches,
        codexDesktopBundleCaches, codexComputerUseCaches, codexComputerUseCLICaches, codexDesktopLogs,
        codexDesktopHTTP, codexDesktopCookies,
    ]

    /// M8-C (D-181): revision of this catalog (roots and classification rules). Recorded with every
    /// history snapshot; a different revision starts a new comparability window.
    public static let revision = "m8b-2026-12-11"

    /// Fingerprint of the compiled-in roots and rules of one family (detects an unrevised change).
    public static func fingerprint(_ family: AIProviderFamily) -> String {
        let text = all.filter { $0.family == family }.map { spec -> String in
            let rules = spec.rules.map { r in "\(r.matches)>\(r.category.id):\(r.category.artifactClass.rawValue)" }
            return [spec.id, spec.homeRelativePath, spec.kind.rawValue, spec.owners.map(\.rawValue).joined(separator: ","),
                    String(spec.groupDepth), spec.defaultCategory.id, spec.defaultCategory.artifactClass.rawValue,
                    rules.joined(separator: ";")].joined(separator: "|")
        }.joined(separator: "\n")
        return AIStableHash.hex(text)
    }

    /// M8-C (D-181): roots observed empty during M8-A and deliberately left out of the catalog. They are
    /// recorded for future root-coverage verification only; nothing reads or measures them. An empty
    /// observation does not prove they stay empty, so a complete traversal of the catalog never proves
    /// complete discovery.
    public static let pendingCoverage: [(family: AIProviderFamily, location: String)] = [
        (.claude, "~/.local/state/claude"),
        (.claude, "~/.cache/claude"),
        (.claude, "~/Library/Caches/claude-hostloop-plugins"),
    ]

    public static func roots(for families: Set<AIProviderFamily>) -> [AIStorageRootSpec] {
        families.isEmpty ? all : all.filter { families.contains($0.family) }
    }
}
