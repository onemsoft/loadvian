import CryptoKit
import Darwin
import Foundation
import SRMCore

// M19: download caches of package tools. Loadvian measures them (metadata only, no names kept) and, where the tool's own command
// was checked to change nothing but one folder, runs that command after an approval (`docs/m19-all-in-one-plan.md` §4). It never
// deletes in these folders itself.

/// How far Loadvian goes with something another tool owns.
public enum PackageSupport: String, Sendable, Hashable, Codable {
    /// Loadvian runs the tool's own command after an approval, bound to one folder and one checked version.
    case native
    /// Measured; the user runs the tool's own command (`GuidedCleanup`).
    case command
    /// Measured; cleaning it can break projects, so nothing is offered.
    case protected
}

public enum PackageTool: String, Sendable, Hashable, Codable, CaseIterable {
    case swiftpm, npm, pnpm
    case yarn
    /// Yarn 2 and later: Plug'n'Play projects read packages straight from this cache.
    case yarnBerry = "yarn-berry"
    case composer, pip, uv, homebrew

    public var name: String {
        switch self {
        case .swiftpm: "Swift packages"
        case .npm: "npm"
        case .pnpm: "pnpm"
        case .yarn: "Yarn 1"
        case .yarnBerry: "Yarn 2+"
        case .composer: "Composer"
        case .pip: "pip"
        case .uv: "uv"
        case .homebrew: "Homebrew"
        }
    }

    public var support: PackageSupport {
        switch self {
        case .swiftpm, .npm, .yarn, .composer, .pip, .uv: .native
        case .pnpm, .homebrew: .command
        case .yarnBerry: .protected
        }
    }

    /// The tool's default folder, relative to the home directory. A folder set elsewhere is not looked for: that would mean
    /// reading configuration files that can hold credentials.
    public var relativePath: String {
        switch self {
        case .swiftpm: "Library/Caches/org.swift.swiftpm"
        // Only this part is the cache; logs and tools that `npx` installed lie next to it.
        case .npm: ".npm/_cacache"
        case .pnpm: "Library/pnpm/store"
        case .yarn: "Library/Caches/Yarn"
        case .yarnBerry: ".yarn/berry/cache"
        case .composer: "Library/Caches/composer"
        case .pip: "Library/Caches/pip"
        case .uv: ".cache/uv"
        case .homebrew: "Library/Caches/Homebrew"
        }
    }

    public var displayLocation: String { "~/" + relativePath }

    /// Versions whose command was checked on synthetic data (plan §4.1). Another major version can mean something else.
    /// Swift is covered by `BuildToolchain.verified`.
    func isVerified(_ version: String) -> Bool {
        let v = version.split(separator: ".").compactMap { Int($0.prefix { $0.isNumber }) }
        guard v.count >= 2 else { return false }
        switch self {
        case .npm: return v[0] == 11
        case .yarn: return v[0] == 1 && v[1] == 22
        case .composer: return v[0] == 2 && v[1] >= 11
        case .pip: return v[0] == 21 && v[1] >= 2
        case .uv: return v[0] == 0 && v[1] == 14
        case .swiftpm, .pnpm, .yarnBerry, .homebrew: return false
        }
    }
}

/// The program that would run, as it was when the user reviewed it. An update or a replaced file needs a new approval.
public struct PackageToolIdentity: Sendable, Hashable, Codable {
    public var version: String
    /// Program and script, by absolute path. Never looked up through `PATH`.
    public var files: [String]
    /// File system identity, size and change time of `files`.
    public var stamp: String

    public init(version: String, files: [String], stamp: String) {
        self.version = version
        self.files = files
        self.stamp = stamp
    }
}

// MARK: - Measuring

/// One cache as it was found. Sizes are nil unless everything was read.
public struct PackageCacheFinding: Sendable, Hashable, Codable, Identifiable {
    public var id: String { tool.rawValue }
    public var tool: PackageTool
    public var content: BuildTreeSummary?
    /// Newest change of anything in the folder: the last time packages were downloaded, not the last time they were used.
    public var newest: Date?
    public var problem: CleanupPathProblem?
    public var measuredAt: Date
    /// Loadvian found the program that would clean it.
    public var programFound: Bool

    public init(tool: PackageTool, content: BuildTreeSummary?, newest: Date?, problem: CleanupPathProblem?, measuredAt: Date, programFound: Bool) {
        self.programFound = programFound
        self.tool = tool
        self.content = content
        self.newest = newest
        self.problem = problem
        self.measuredAt = measuredAt
    }
}

/// Reads one cache folder: names, sizes and times of the entries, no contents. Nothing of a name is kept but a digest.
public enum PackageCacheInspector {
    public static let maxEntries = 2_000_000
    /// A cache that changed this recently may be in use by a running install.
    public static let quietPeriod: TimeInterval = 10 * 60

    public struct Observation: Sendable, Hashable {
        public var path: String
        public var cache: FileIdentity
        public var parent: FileIdentity
        public var content: BuildTreeSummary
        public var newest: Date
    }

    public static func observe(_ tool: PackageTool, home: String, isCancelled: () -> Bool = { false }) -> Result<Observation, CleanupPathProblem> {
        let path = home + "/" + tool.relativePath
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else {
            return .failure(errno == ENOENT ? .missing : errno == ELOOP ? .symbolicLink : errno == ENOTDIR ? .notDirectory : .unreadable)
        }
        defer { close(fd) }
        var st = stat()
        var up = stat()
        guard fstat(fd, &st) == 0, fstatat(fd, "..", &up, AT_SYMLINK_NOFOLLOW) == 0 else { return .failure(.unreadable) }
        guard st.st_uid == getuid() else { return .failure(.notOwned) }
        guard st.st_dev == up.st_dev else { return .failure(.differentVolume) }
        var walk = Walk(device: st.st_dev)
        walk.note(st)
        if let p = walk.directory(fd, path: "", depth: 0, isCancelled: isCancelled) { return .failure(p) }
        walk.summary.digest = walk.hash.finalize().map { String(format: "%02x", $0) }.joined()
        return .success(Observation(path: path, cache: StagingArea.identity(st), parent: StagingArea.identity(up), content: walk.summary,
                                    newest: Date(timeIntervalSince1970: walk.newest)))
    }

    /// Every cache that exists, one after the other.
    public static func measureAll(home: String, locator: PackageToolLocator, tools: [PackageTool] = PackageTool.allCases, at now: Date, isCancelled: () -> Bool = { false }) -> [PackageCacheFinding] {
        tools.compactMap { tool in
            let found = tool.support == .native && locator.locate(tool) != nil
            switch observe(tool, home: home, isCancelled: isCancelled) {
            case .success(let o): return PackageCacheFinding(tool: tool, content: o.content, newest: o.newest, problem: nil, measuredAt: now, programFound: found)
            case .failure(.missing): return nil
            case .failure(let p): return PackageCacheFinding(tool: tool, content: nil, newest: nil, problem: p, measuredAt: now, programFound: found)
            }
        }
    }

    private struct Walk {
        let device: dev_t
        var summary = BuildTreeSummary()
        var hash = SHA256()
        var newest: Double = 0

        init(device: dev_t) { self.device = device }

        mutating func note(_ st: stat) { newest = max(newest, Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9) }

        mutating func directory(_ fd: Int32, path: String, depth: Int, isCancelled: () -> Bool) -> CleanupPathProblem? {
            guard depth <= BuildTreeInspector.maxDepth else { return .tooLarge }
            guard let names = BuildTreeInspector.names(fd) else { return .unreadable }
            for name in names {
                if isCancelled() { return .cancelled }
                var st = stat()
                guard fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { return .unreadable }
                guard st.st_dev == device else { return .differentVolume }
                let relative = path.isEmpty ? name : path + "/" + name
                hash.update(data: BuildManifest.line(relative, st))
                note(st)
                switch st.st_mode & S_IFMT {
                case S_IFDIR:
                    summary.directories += 1
                    let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard child >= 0 else { return .unreadable }
                    defer { close(child) }
                    if let p = directory(child, path: relative, depth: depth + 1, isCancelled: isCancelled) { return p }
                case S_IFREG:
                    summary.files += 1
                    if st.st_nlink > 1 {
                        summary.hardLinkedFiles += 1
                    } else {
                        summary.logicalBytes &+= UInt64(max(st.st_size, 0))
                        summary.allocatedBytes &+= UInt64(max(st.st_blocks, 0)) * 512
                    }
                case S_IFLNK: summary.symbolicLinks += 1
                default: return .unexpectedContent
                }
                if summary.entries > PackageCacheInspector.maxEntries { return .tooLarge }
            }
            return nil
        }
    }
}

// MARK: - The tool and its command

/// Where a tool's program lies. Found by fixed places only.
public struct PackageToolProgram: Sendable, Hashable {
    /// Absolute paths: the program, then a script it runs, if any.
    public var files: [String]
    /// Known without starting anything (npm, Yarn); otherwise the tool is asked.
    public var version: String?

    public init(files: [String], version: String? = nil) {
        self.files = files
        self.version = version
    }
}

public struct PackageToolLocator: Sendable {
    let home: String
    let prefixes: [String]
    let overrides: [PackageTool: PackageToolProgram]

    /// - Parameter overrides: programs to use instead of the installed ones (isolated tests).
    public init(home: String, prefixes: [String] = ["/opt/homebrew", "/usr/local"], overrides: [PackageTool: PackageToolProgram] = [:]) {
        self.home = home
        self.prefixes = prefixes
        self.overrides = overrides
    }

    /// Every installation at the fixed places, the ones with a checked version first.
    public func installations(_ tool: PackageTool) -> [PackageToolProgram] {
        if let o = overrides[tool] { return [o] }
        let found = candidates(tool).filter { $0.files.allSatisfy(Self.isRunnable) }
        func fits(_ p: PackageToolProgram) -> Bool { p.version.map(tool.isVerified) ?? true }
        return found.filter(fits) + found.filter { !fits($0) }
    }

    public func locate(_ tool: PackageTool) -> PackageToolProgram? { installations(tool).first }

    private func candidates(_ tool: PackageTool) -> [PackageToolProgram] {
        switch tool {
        case .swiftpm: return [PackageToolProgram(files: ["/usr/bin/xcrun"])]
        case .npm: return nodes().map { node($0, "npm", "bin/npm-cli.js") }
        case .yarn:
            return nodes().map { node($0, "yarn", "bin/yarn.js") } + prefixes.map {
                PackageToolProgram(files: [$0 + "/bin/node", $0 + "/opt/yarn/libexec/bin/yarn.js"], version: Self.packageVersion($0 + "/opt/yarn/libexec"))
            }
        case .composer:
            let herd = home + "/Library/Application Support/Herd/bin/"
            return [PackageToolProgram(files: [herd + "php", herd + "composer"]), PackageToolProgram(files: [herd + "php84", herd + "composer"])]
                + prefixes.map { PackageToolProgram(files: [$0 + "/bin/php", $0 + "/bin/composer"]) }
        case .pip:
            return (prefixes.map { $0 + "/bin/python3" } + ["/Applications/Xcode.app/Contents/Developer/usr/bin/python3"]).map { PackageToolProgram(files: [$0]) }
        case .uv: return ([home + "/.local/bin/uv", home + "/.cargo/bin/uv"] + prefixes.map { $0 + "/bin/uv" }).map { PackageToolProgram(files: [$0]) }
        case .pnpm, .yarnBerry, .homebrew: return []
        }
    }

    /// Installations of Node.js: newest nvm version first, then the fixed prefixes.
    private func nodes() -> [String] {
        let nvm = home + "/.nvm/versions/node"
        let versions = ((try? FileManager.default.contentsOfDirectory(atPath: nvm)) ?? []).filter { $0.hasPrefix("v") }
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        return versions.map { nvm + "/" + $0 } + prefixes
    }

    private func node(_ prefix: String, _ package: String, _ script: String) -> PackageToolProgram {
        let root = prefix + "/lib/node_modules/" + package
        return PackageToolProgram(files: [prefix + "/bin/node", root + "/" + script], version: Self.packageVersion(root))
    }

    private static func packageVersion(_ root: String) -> String? {
        struct Package: Decodable { var version: String }
        guard let data = FileManager.default.contents(atPath: root + "/package.json"), data.count < 1_000_000 else { return nil }
        return (try? JSONDecoder().decode(Package.self, from: data))?.version
    }

    /// A regular file of this user or the system that nobody else can change, in a folder that not everybody can change.
    /// Homebrew's folders belong to the group of administrators; that is accepted.
    static func isRunnable(_ path: String) -> Bool {
        guard let real = realpath(path, nil) else { return false }
        defer { free(real) }
        let file = String(cString: real)
        func check(_ p: String, _ kind: mode_t, _ others: mode_t) -> Bool {
            var st = stat()
            return lstat(p, &st) == 0 && st.st_mode & S_IFMT == kind && (st.st_uid == getuid() || st.st_uid == 0) && st.st_mode & others == 0
        }
        return check(file, S_IFREG, S_IWOTH | S_IWGRP) && check((file as NSString).deletingLastPathComponent, S_IFDIR, S_IWOTH)
    }

    static func stamp(_ files: [String]) -> String? {
        var hash = SHA256()
        for f in files {
            var st = stat()
            guard isRunnable(f), let real = realpath(f, nil) else { return nil }
            defer { free(real) }
            guard stat(real, &st) == 0 else { return nil }
            hash.update(data: Data("\(String(cString: real))\0\(st.st_dev)\0\(st.st_ino)\0\(st.st_size)\0\(st.st_ctimespec.tv_sec).\(st.st_ctimespec.tv_nsec)\n".utf8))
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// How a run of a tool's command ended, judged by the folder and not by what the tool said.
public enum PackageCacheCleanResult: Sendable, Hashable {
    /// Nothing was started.
    case refused(String)
    /// The tool ran and the folder is as before.
    case unchanged(String)
    case cleaned(CleanupRemovalStats)
    /// The tool stopped early; the rest is still a working cache.
    case partial(CleanupRemovalStats, String)
    case uncertain(String)
}

public enum PackageCacheReconcileResult: Sendable, Hashable {
    /// Nothing uses the folder any more. `changed`: it is not as it was approved.
    case ended(changed: Bool)
    case unknown(String)
}

/// Runs the checked command of a tool on one folder, in an environment of its own: private home, configuration and temporary
/// folder, so that no setting of the user can point it elsewhere.
public struct PackageCacheCleaner: Sendable {
    let home: String
    let runner: any CommandRunner
    let locator: PackageToolLocator
    let toolchain: @Sendable () async -> BuildToolchain?
    let now: @Sendable () -> Date
    let openUse: @Sendable (String) -> OpenUse
    static let timeout: Duration = .seconds(900)

    public init(home: String, runner: any CommandRunner, locator: PackageToolLocator, toolchain: @escaping @Sendable () async -> BuildToolchain?,
                now: @escaping @Sendable () -> Date = { Date() }, openUse: @escaping @Sendable (String) -> OpenUse = OpenHandleScanner.scan) {
        self.home = home
        self.runner = runner
        self.locator = locator
        self.toolchain = toolchain
        self.now = now
        self.openUse = openUse
    }

    /// The program and its version, asked now.
    func identify(_ tool: PackageTool) async -> Result<(PackageToolProgram, PackageToolIdentity), CleanupPathProblem> {
        guard tool.support == .native else { return .failure(.toolMissing) }
        var problem = CleanupPathProblem.toolMissing
        for program in locator.installations(tool) {
            switch await identify(tool, program) {
            case .success(let v): return .success(v)
            case .failure(let p): problem = p
            }
        }
        return .failure(problem)
    }

    private func identify(_ tool: PackageTool, _ program: PackageToolProgram) async -> Result<(PackageToolProgram, PackageToolIdentity), CleanupPathProblem> {
        guard let stamp = PackageToolLocator.stamp(program.files) else { return .failure(.toolMissing) }
        var version = program.version
        if tool == .swiftpm {
            guard let x = await toolchain(), x.isVerified else { return .failure(.toolchainUnverified) }
            version = x.label
        } else {
            if version == nil { version = await ask(tool, program) }
            guard let version, tool.isVerified(version) else { return .failure(.toolUnverified) }
        }
        return .success((program, PackageToolIdentity(version: version!, files: program.files, stamp: stamp)))
    }

    private func ask(_ tool: PackageTool, _ program: PackageToolProgram) async -> String? {
        await withPrivateFolder { dir in
            var args = Array(program.files.dropFirst())
            if tool == .pip { args += ["-I", "-m", "pip"] }
            args.append("--version")
            let spec = CommandSpec(executablePath: program.files[0], arguments: args, label: tool.rawValue + " version", maxStdoutBytes: 64 * 1024,
                                   workingDirectory: dir, extraEnvironment: Self.environment(tool, dir, cache: dir + "/cache"))
            guard let r = try? await runner.run(spec), r.succeeded else { return nil }
            return Self.version(String(decoding: r.stdout, as: UTF8.self))
        } ?? nil
    }

    /// The first word that looks like a version: `Composer version 2.11.3 …`, `pip 21.2.4 from …`, `uv 0.14.0 (…)`.
    static func version(_ output: String) -> String? {
        output.split(whereSeparator: \.isWhitespace).map(String.init).first { w in
            let p = w.split(separator: ".")
            return p.count >= 2 && p.prefix(2).allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
        }
    }

    /// What an approval is bound to: the folder with everything in it and the program that would clean it.
    public func observe(_ tool: PackageTool, isCancelled: () -> Bool = { false }) async -> Result<CleanupIdentity, CleanupPathProblem> {
        let id: PackageToolIdentity
        switch await identify(tool) {
        case .success(let v): id = v.1
        case .failure(let p): return .failure(p)
        }
        let o: PackageCacheInspector.Observation
        switch PackageCacheInspector.observe(tool, home: home, isCancelled: isCancelled) {
        case .success(let v): o = v
        case .failure(let p): return .failure(p)
        }
        guard o.content.files > 0 else { return .failure(.alreadyEmpty) }
        if now().timeIntervalSince(o.newest) < PackageCacheInspector.quietPeriod { return .failure(.recentlyChanged) }
        return .success(.packageCache(tool: tool, canonicalPath: o.path, cache: o.cache, root: o.parent, content: o.content, program: id))
    }

    static func arguments(_ tool: PackageTool, script: [String], cache: String, work: String) -> [String] {
        script + {
            switch tool {
            // npm's cache is the folder above `_cacache`; the command removes `_cacache` only.
            case .npm: ["cache", "clean", "--force", "--cache", (cache as NSString).deletingLastPathComponent]
            case .yarn: ["cache", "clean", "--cache-folder", cache]
            case .composer: ["clear-cache", "--no-interaction", "--no-plugins", "--no-scripts", "--working-dir=" + work]
            case .pip: ["-I", "-m", "pip", "cache", "purge", "--isolated", "--disable-pip-version-check", "--cache-dir", cache]
            case .uv: ["cache", "clean", "--no-config", "--cache-dir", cache]
            case .swiftpm: ["swift", "package", "purge-cache", "--cache-path", cache, "--package-path", work]
            case .pnpm, .yarnBerry, .homebrew: []
            }
        }()
    }

    static func environment(_ tool: PackageTool, _ dir: String, cache: String) -> [String: String] {
        // Foundation, and with it SwiftPM, does not take the home folder from `HOME`.
        var e = ["HOME": dir, "CFFIXED_USER_HOME": dir, "TMPDIR": dir, "XDG_CACHE_HOME": dir, "XDG_CONFIG_HOME": dir, "XDG_DATA_HOME": dir, "XDG_STATE_HOME": dir]
        switch tool {
        case .composer: (e["COMPOSER_HOME"], e["COMPOSER_CACHE_DIR"]) = (dir + "/composer", cache)
        // Another uv process holds its lock: give up instead of waiting for minutes.
        case .uv: e["UV_LOCK_TIMEOUT"] = "5"
        // Without a log folder of its own npm would write into `_logs` next to the cache and delete the oldest logs there (V-4002).
        case .npm:
            (e["npm_config_userconfig"], e["npm_config_globalconfig"], e["npm_config_update_notifier"]) = (dir + "/none", dir + "/none-global", "false")
            e["npm_config_logs_dir"] = dir + "/logs"
        default: break
        }
        return e
    }

    /// - Parameters:
    ///   - busy: a stable code when something stands in the way right before the start.
    ///   - commit: records durably that the command starts, with the private folder it runs in.
    public func clean(_ tool: PackageTool, approved: CleanupIdentity, busy: @Sendable () -> String?, commit: (String) -> Bool) async -> PackageCacheCleanResult {
        guard case .packageCache(tool, let path, let cache, _, let before, let program) = approved else { return .refused("identity_changed") }
        // Starting the tool to ask for its version is over before the last look at the folder.
        guard case .success(let (found, now)) = await identify(tool), now == program else { return .refused("tool_changed") }
        let result: PackageCacheCleanResult? = await withPrivateFolder { dir in
            if tool == .swiftpm {
                // The command needs a package to stand in; its own output stays in the private folder.
                guard (try? "// swift-tools-version: 6.0\nimport PackageDescription\nlet package = Package(name: \"empty\")\n"
                    .write(toFile: dir + "/Package.swift", atomically: true, encoding: .utf8)) != nil else { return .refused("private_folder_failed") }
            }
            switch openUse(path) {
            case .none: break
            case .inUse: return .refused("open_files")
            case .unknown: return .refused("open_files_unknown")
            }
            if let b = busy() { return .refused(b) }
            guard case .success(let o) = PackageCacheInspector.observe(tool, home: home), o.path == path, o.cache == cache, o.content == before else {
                return .refused("content_changed")
            }
            guard commit(dir) else { return .refused("journal_failed") }
            let spec = CommandSpec(executablePath: found.files[0], arguments: Self.arguments(tool, script: Array(found.files.dropFirst()), cache: path, work: dir),
                                   label: tool.rawValue + " cache", timeout: Self.timeout, maxStdoutBytes: 64 * 1024,
                                   workingDirectory: dir, extraEnvironment: Self.environment(tool, dir, cache: path))
            // Not cancelled in the middle: the user can stop before the next item, like with every other operation.
            let runner = runner
            let code: String? = await Task.detached {
                do {
                    let r = try await runner.run(spec)
                    return r.succeeded ? nil : "tool_failed"
                } catch CommandError.timedOut { return "tool_timeout" } catch { return "tool_failed" }
            }.value
            // Something the tool started can outlive it. As long as it runs nobody can say what is gone.
            if isRunning(in: dir, sure: code == nil) { return .uncertain("tool_running") }
            return judge(tool, before: before, code: code)
        }
        return result ?? .refused("private_folder_failed")
    }

    private func judge(_ tool: PackageTool, before: BuildTreeSummary, code: String?) -> PackageCacheCleanResult {
        let after: BuildTreeSummary
        switch PackageCacheInspector.observe(tool, home: home) {
        case .success(let o): after = o.content
        case .failure(.missing): after = BuildTreeSummary()
        case .failure: return .uncertain("unreadable")
        }
        // Two complete listings are compared. Something added meanwhile makes the difference smaller, never larger.
        var s = CleanupRemovalStats()
        s.deleted = max(before.entries - after.entries, 0)
        s.logicalBytes = before.logicalBytes - min(before.logicalBytes, after.logicalBytes)
        s.allocatedBytes = before.allocatedBytes - min(before.allocatedBytes, after.allocatedBytes)
        if s.deleted == 0 { return .unchanged(code ?? "nothing_removed") }
        return code.map { .partial(s, $0) } ?? .cleaned(s)
    }

    /// Whether a process works in the private folder: the tool starts there, and what it starts inherits it.
    /// - Parameter sure: the tool ended by itself, so that one unreadable process of another program does not matter.
    private func isRunning(in dir: String, sure: Bool) -> Bool {
        switch openUse(dir) {
        case .none: false
        case .inUse: true
        case .unknown: !sure
        }
    }

    /// After an interruption: the tool may still run, because it is a process of its own.
    /// - Parameter folder: the private folder recorded before the tool started; nil when it was not started.
    public func reconcile(_ tool: PackageTool, recorded: CleanupIdentity, folder: String?) -> PackageCacheReconcileResult {
        if let folder {
            guard Self.isPrivateFolder(folder) else { return .unknown("identity_changed") }
            // Only Loadvian removes this folder, and only after the tool ended.
            if access(folder, F_OK) == 0 {
                switch openUse(folder) {
                case .none: break
                case .inUse: return .unknown("tool_running")
                case .unknown: return .unknown("open_files_unknown")
                }
            } else if errno != ENOENT { return .unknown("unreadable") }
        }
        let r = settle(tool, recorded: recorded)
        if let folder, case .ended = r { try? FileManager.default.removeItem(atPath: folder) }
        return r
    }

    private func settle(_ tool: PackageTool, recorded: CleanupIdentity) -> PackageCacheReconcileResult {
        guard case .packageCache(tool, let path, let cache, _, let before, _) = recorded else { return .unknown("identity_changed") }
        switch openUse(path) {
        case .none: break
        case .inUse: return .unknown("open_files")
        case .unknown: return .unknown("open_files_unknown")
        }
        switch PackageCacheInspector.observe(tool, home: home) {
        case .success(let o): return .ended(changed: o.cache != cache || o.content != before)
        case .failure(.missing): return .ended(changed: true)
        case .failure: return .unknown("unreadable")
        }
    }

    private func withPrivateFolder<T: Sendable>(_ body: (String) async -> T) async -> T? {
        var template = Array((NSTemporaryDirectory() + Self.folderPrefix + "XXXXXX").utf8CString)
        guard let made = mkdtemp(&template), let real = realpath(made, nil) else { return nil }
        let dir = String(cString: real)
        free(real)
        let r = await body(dir)
        // The folder is what tells later whether the tool still runs: it goes only when it is known that nothing uses it.
        if openUse(dir) == .none { try? FileManager.default.removeItem(atPath: dir) }
        return r
    }

    static let folderPrefix = "loadvian-tool."

    /// A path that `withPrivateFolder` can have made: right below this user's temporary folder, a real folder if it exists.
    static func isPrivateFolder(_ path: String) -> Bool {
        guard let real = realpath(NSTemporaryDirectory(), nil) else { return false }
        defer { free(real) }
        let name = (path as NSString).lastPathComponent
        guard path == String(cString: real) + "/" + name, name.hasPrefix(folderPrefix), name.count == folderPrefix.count + 6 else { return false }
        var st = stat()
        return lstat(path, &st) != 0 || (st.st_mode & S_IFMT == S_IFDIR && st.st_uid == getuid())
    }
}
