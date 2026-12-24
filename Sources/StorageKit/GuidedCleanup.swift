/// Caches that another tool owns (M16, D-300). Loadvian does not run these: none of the commands says exactly
/// what it will remove, so an approval in Loadvian could not be bound to it. The user copies the owner's own command.
/// No row says how much it frees.
public struct GuidedCleanup: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var name: String
    /// Shows what would go; removes nothing.
    public var previewCommand: String?
    /// Nil when the way is not a command.
    public var command: String?
    /// What it removes and what comes after (English; the app has its own texts by `id`).
    public var effect: String

    /// Checked on 2026-12-24 against the tools' own help (Homebrew, npm 11, Composer 2, pip 21, Xcode 27.3) and the documentation of pnpm and uv.
    /// Yarn is left out: Plug'n'Play projects read packages straight from its cache.
    public static let all: [GuidedCleanup] = [
        .init(id: "homebrew", name: "Homebrew", previewCommand: "brew cleanup --dry-run", command: "brew cleanup",
              effect: "Removes old downloads and also old installed versions of your packages. You cannot switch back to those versions without installing them again."),
        .init(id: "npm", name: "npm", previewCommand: nil, command: "npm cache verify",
              effect: "Checks the download cache and removes data that nothing refers to. Installed packages in projects stay."),
        .init(id: "pnpm", name: "pnpm", previewCommand: nil, command: "pnpm store prune",
              effect: "Removes packages that no project uses any more. They are downloaded again when a project needs them."),
        .init(id: "composer", name: "Composer", previewCommand: nil, command: "composer clear-cache --gc",
              effect: "Removes old entries of the download cache. Installed packages in projects stay."),
        .init(id: "pip", name: "pip", previewCommand: "python3 -m pip cache info", command: "python3 -m pip cache purge",
              effect: "Removes downloaded and built packages of this Python. Installed packages stay; they are downloaded again when a project needs them."),
        .init(id: "uv", name: "uv", previewCommand: "uv cache dir", command: "uv cache prune",
              effect: "Removes entries that are not used any more, and environments that uv keeps in its cache. uv creates those again when a project needs them."),
        .init(id: "swiftpm", name: "Swift packages", previewCommand: nil, command: "swift package purge-cache",
              effect: "Removes the whole shared download cache. The next resolve downloads the packages again."),
        .init(id: "runtimes", name: "Simulator runtimes", previewCommand: "xcrun simctl runtime delete --notUsedSinceDays 90 --dry-run", command: nil,
              effect: "Shows runtimes that were not used for 90 days. Remove one in Xcode under Settings > Components. Its simulators stop working until it is installed again."),
    ]
}
