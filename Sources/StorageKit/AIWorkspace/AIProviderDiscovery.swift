import Darwin
import Foundation

/// One installed copy of a provider variant.
public struct AIInstallation: Sendable, Hashable, Codable {
    public enum Kind: String, Sendable, Hashable, Codable {
        case applicationBundle = "application-bundle"
        /// CLI shipped inside an application bundle (not on `PATH`).
        case embeddedCLI = "embedded-cli"
        /// Native installer launcher (`~/.local/bin/claude` → versioned build).
        case nativeLauncher = "native-launcher"
        /// An executable at a fixed standalone location; never executed, so its version is unknown.
        case standaloneCLI = "standalone-cli"
    }

    public var kind: Kind
    /// Fixed display location (`/Applications/X.app`, `~/...`). Never a user-supplied path.
    public var location: String
    public var bundleIdentifier: String?
    public var version: String?
    public var build: String?
    /// How the version was obtained (`Info.plist`, launcher link target, package metadata) or why it is unknown.
    public var versionSource: String
    /// Builds of an embedded runtime observed next to the app (Claude Desktop bundles Claude Code builds).
    public var embeddedRuntimeVersions: [String]

    public init(kind: Kind, location: String, bundleIdentifier: String? = nil, version: String? = nil,
                build: String? = nil, versionSource: String, embeddedRuntimeVersions: [String] = []) {
        self.kind = kind
        self.location = location
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.build = build
        self.versionSource = versionSource
        self.embeddedRuntimeVersions = embeddedRuntimeVersions
    }
}

public enum AIInstallStatus: String, Sendable, Hashable, Codable {
    case installed
    case installedVersionUnknown = "installed_version_unknown"
    case notInstalled = "not_installed"
}

public struct AIVariantDiscovery: Sendable, Hashable, Codable {
    public var variant: AIProviderVariant
    public var family: AIProviderFamily
    public var status: AIInstallStatus
    public var installations: [AIInstallation]
    public var discoveredAt: Date
    /// Scope notes (for example which install locations were checked).
    public var notes: [String]

    /// Versions this variant may write with (all installations plus embedded runtimes).
    public var writerVersions: [String] {
        Array(Set(installations.compactMap(\.version) + installations.flatMap(\.embeddedRuntimeVersions))).sorted()
    }
}

/// Discovers installed provider variants without launching, executing, installing or updating anything.
/// Sources: application `Info.plist` (bundle identifier must match), the native Claude launcher's link
/// target, a bundled CLI's package metadata, directory names of bundled runtimes, and fixed-path existence.
/// No process, environment, command line or provider data file is read.
public struct AIProviderDiscovery: Sendable {
    public var homeDirectory: String
    public var applicationDirectories: [String]
    /// Fixed standalone Codex CLI locations (existence only; never executed).
    public var standaloneCodexLocations: [String]

    public init(homeDirectory: String, applicationDirectories: [String]? = nil,
                standaloneCodexLocations: [String]? = nil) {
        self.homeDirectory = homeDirectory
        self.applicationDirectories = applicationDirectories ?? ["/Applications", homeDirectory + "/Applications"]
        self.standaloneCodexLocations = standaloneCodexLocations
            ?? ["/opt/homebrew/bin/codex", "/usr/local/bin/codex", homeDirectory + "/.local/bin/codex"]
    }

    static let claudeDesktopBundleID = "com.anthropic.claudefordesktop"
    static let cursorBundleID = "com.todesktop.230313mzl4w4u92"
    static let codexDesktopBundleID = "com.openai.codex"
    static let maxMetadataBytes = 256 * 1024

    public func discover(at now: Date) -> [AIVariantDiscovery] {
        AIProviderVariant.allCases.map { discover($0, at: now) }
    }

    public func discover(_ variant: AIProviderVariant, at now: Date) -> AIVariantDiscovery {
        var installs: [AIInstallation] = []
        var notes: [String] = []
        switch variant {
        case .claudeCodeCLI:
            notes.append("only the native installer launcher ~/.local/bin/claude is checked; other install methods are not discovered")
            if let i = claudeLauncher() { installs.append(i) }
        case .claudeDesktop:
            installs += bundles(names: ["Claude.app"], bundleID: Self.claudeDesktopBundleID).map { app in
                var app = app
                app.embeddedRuntimeVersions = versionNamedChildren(
                    ["Library/Application Support/Claude/claude-code", "Library/Application Support/Claude/claude-code-vm"])
                return app
            }
        case .cursorIDE:
            // Renamed to Grok Build on 2026-11-30; same bundle identifier and data folders, updated installs keep the old name (D-301).
            installs += bundles(names: ["Cursor.app", "Grok Build.app"], bundleID: Self.cursorBundleID)
        case .codexDesktop:
            installs += bundles(names: ["ChatGPT.app", "Codex.app"], bundleID: Self.codexDesktopBundleID)
        case .codexCLI:
            notes.append("standalone CLIs are detected by fixed location only and never executed")
            for app in bundles(names: ["ChatGPT.app", "Codex.app"], bundleID: Self.codexDesktopBundleID) {
                let appPath = app.location
                let meta = appPath + "/Contents/Resources/codex-cli/codex-package.json"
                let exe = appPath + "/Contents/Resources/codex-cli/bin/codex"
                guard Self.isRegularFile(exe) else { continue }
                let version = Self.readJSONString(meta, key: "version")
                installs.append(AIInstallation(kind: .embeddedCLI, location: appPath + "/Contents/Resources/codex-cli",
                                               version: version,
                                               versionSource: version != nil ? "codex-package.json" : "package metadata unavailable"))
            }
            for path in standaloneCodexLocations where Self.isExecutableEntry(path) {
                installs.append(AIInstallation(kind: .standaloneCLI, location: display(path),
                                               versionSource: "not executed; version unknown"))
            }
        }
        let status: AIInstallStatus = installs.isEmpty ? .notInstalled
            : (installs.contains { $0.version != nil } ? .installed : .installedVersionUnknown)
        return AIVariantDiscovery(variant: variant, family: variant.family, status: status, installations: installs,
                                  discoveredAt: now, notes: notes)
    }

    // MARK: - Sources

    private func display(_ path: String) -> String {
        AIRootPolicy.isSameOrDescendant(path, of: homeDirectory) ? "~" + path.dropFirst(homeDirectory.count) : path
    }

    private func claudeLauncher() -> AIInstallation? {
        let launcher = homeDirectory + "/.local/bin/claude"
        var st = stat()
        guard lstat(launcher, &st) == 0 else { return nil }
        let versionsDir = homeDirectory + "/.local/share/claude/versions/"
        if (st.st_mode & S_IFMT) == S_IFLNK {
            var buf = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
            let n = readlink(launcher, &buf, buf.count - 1)
            guard n > 0 else {
                return AIInstallation(kind: .nativeLauncher, location: "~/.local/bin/claude", versionSource: "launcher link unreadable")
            }
            let target = String(decoding: buf.prefix(n).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            let name = (target as NSString).lastPathComponent
            if target == versionsDir + name, Self.isVersion(name), Self.isRegularFile(versionsDir + name) {
                return AIInstallation(kind: .nativeLauncher, location: "~/.local/bin/claude", version: name,
                                      versionSource: "launcher link target")
            }
            // Claude Desktop keeps its own build and points the launcher at it: <version>/<build>/claude.app/Contents/MacOS/claude.
            let managed = homeDirectory + "/Library/Application Support/Claude/claude-code/"
            let parts = target.hasPrefix(managed) ? target.dropFirst(managed.count).split(separator: "/", omittingEmptySubsequences: false) : []
            if parts.count == 6, Self.isVersion(String(parts[0])), !parts.contains(".."), parts[2...].joined(separator: "/") == "claude.app/Contents/MacOS/claude",
               Self.isRegularFile(target) {
                return AIInstallation(kind: .nativeLauncher, location: "~/.local/bin/claude", version: String(parts[0]),
                                      versionSource: "launcher link target (managed by Claude Desktop)")
            }
            return AIInstallation(kind: .nativeLauncher, location: "~/.local/bin/claude",
                                  versionSource: "launcher target outside the native versions directory; version unknown")
        }
        return AIInstallation(kind: .nativeLauncher, location: "~/.local/bin/claude",
                              versionSource: "launcher is not a link; version unknown (not executed)")
    }

    private func bundles(names: [String], bundleID: String) -> [AIInstallation] {
        var out: [AIInstallation] = []
        for dir in applicationDirectories {
            for name in names {
                let app = dir + "/" + name
                guard let info = Self.readPlist(app + "/Contents/Info.plist"),
                      info["CFBundleIdentifier"] as? String == bundleID else { continue }
                let version = (info["CFBundleShortVersionString"] as? String).flatMap { Self.isVersion($0) ? $0 : nil }
                let build = (info["CFBundleVersion"] as? String).flatMap { Self.isBuild($0) ? $0 : nil }
                out.append(AIInstallation(kind: .applicationBundle, location: display(app), bundleIdentifier: bundleID,
                                          version: version, build: build,
                                          versionSource: version != nil ? "Info.plist" : "Info.plist without a version"))
            }
        }
        return out
    }

    /// Names of child directories that look like versions (directory listing only).
    private func versionNamedChildren(_ relativeDirs: [String]) -> [String] {
        var found = Set<String>()
        for rel in relativeDirs {
            let path = homeDirectory + "/" + rel
            let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | FileTreeScanner.oNoFollowAny)
            guard fd >= 0, let dir = fdopendir(fd) else {
                if fd >= 0 { close(fd) }
                continue
            }
            defer { closedir(dir) }
            var n = 0
            while let e = readdir(dir), n < 1_000 {
                n += 1
                let p = UnsafeMutableRawPointer(e).advanced(by: MemoryLayout<dirent>.offset(of: \dirent.d_name)!)
                    .assumingMemoryBound(to: CChar.self)
                let name = String(cString: p)
                if Self.isVersion(name) { found.insert(name) }
            }
        }
        return found.sorted { $0.compare($1, options: .numeric) == .orderedAscending }
    }

    // MARK: - Bounded, symlink-free metadata reads (application metadata only, never provider data)

    /// `major.minor[.patch][-suffix]`, digits first, at most 64 characters.
    static func isVersion(_ s: String) -> Bool {
        guard (1...64).contains(s.count), let first = s.unicodeScalars.first,
              CharacterSet.decimalDigits.contains(first), s.contains(".") else { return false }
        let allowed = CharacterSet(charactersIn: "0123456789.-+abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
        return s.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    /// Build identifiers may lack a dot (`38623`); same character rules as versions.
    static func isBuild(_ s: String) -> Bool { isVersion(s) || isVersion(s + ".0") }

    static func isRegularFile(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
    }

    static func isExecutableEntry(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        let t = st.st_mode & S_IFMT
        return t == S_IFREG || t == S_IFLNK
    }

    static func readBounded(_ path: String) -> Data? {
        let fd = open(path, O_RDONLY | O_CLOEXEC | FileTreeScanner.oNoFollowAny)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size <= maxMetadataBytes else { return nil }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while data.count <= maxMetadataBytes {
            let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n < 0 { if errno == EINTR { continue }; return nil }
            if n == 0 { break }
            data.append(contentsOf: buffer[0..<n])
        }
        return data.count <= maxMetadataBytes ? data : nil
    }

    static func readPlist(_ path: String) -> [String: Any]? {
        guard let data = readBounded(path) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
    }

    static func readJSONString(_ path: String, key: String) -> String? {
        guard let data = readBounded(path),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let value = object[key] as? String, isVersion(value) else { return nil }
        return value
    }
}
