import CryptoKit
import Darwin
import Foundation

// M21-F: build output inside a project's own folder. Everything in this file only reads. A folder is recognized by what its
// build tool wrote into it, never by its name or by a `.gitignore`; whether it may be removed is a second question,
// answered by the release gate of its kind (`CleanupReleaseGate.developerArtifacts`).

public enum ArtifactProvider: String, Sendable, Hashable, Codable, CaseIterable {
    /// `xcodebuild -derivedDataPath`: the `Build` folder of a DerivedData folder that is kept inside a project.
    case xcodeBuild = "xcode_build"
    /// The compiled output inside `.build` of a Swift package, not `.build` itself: people keep logs and patches there, and
    /// `checkouts` holds repositories.
    case swiftPM = "swiftpm_build"
    /// `.next` of a Next.js project.
    case nextJS = "next_build"
    /// `node_modules` as npm installed it, in a project nobody worked on for 30 days (D-446).
    case nodeModules = "node_modules"
    /// A copy of a source tree that a Loadvian script made to build it elsewhere, by the marker the script wrote. Shown only.
    case buildCopy = "build_copy"

    /// Kinds this version has an engine for. A copy is shown and never removed.
    public var hasEngine: Bool { self != .buildCopy }
}

public enum ArtifactBlocker: String, Sendable, Hashable, Codable, CaseIterable {
    /// Something in it was not written by the build tool.
    case unexpectedContent = "unexpected_content"
    /// Repositories, archives, keys, databases or test results inside.
    case protectedContent = "protected_content"
    /// Debug symbols of a device or Mac build, or output that is made to be installed on a server.
    case distribution
    case trackedByGit = "tracked_by_git"
    case gitUnknown = "git_unknown"
    /// Changed within the last hour, itself or the project.
    case recentActivity = "recent_activity"
    case inUse = "in_use"
    case useUnknown = "use_unknown"
    case symbolicLink = "symbolic_link"
    case otherVolume = "other_volume"
    case notOwned = "not_owned"
    case unreadable
    case tooLarge = "too_large"
    case toolRunning = "tool_running"
    /// The build tool cannot be kept out while the folder is checked.
    case interlockUnavailable = "interlock_unavailable"
    /// The selected Xcode is unknown, or its build system was not checked by Loadvian.
    case toolchainUnverified = "toolchain_unverified"
    /// Loadvian cannot show that the package tool would make exactly this folder again.
    case notReproducible = "not_reproducible"
    /// Something in it was changed after the installation.
    case modifiedFiles = "modified_files"
    /// Somebody worked on the project within the last 30 days, or that is not known.
    case projectActive = "project_active"
    /// This kind is only shown.
    case displayOnly = "display_only"
}

/// One recognized folder: `container/name`. The container is the folder the tool owns or the project itself.
public struct ArtifactTarget: Sendable, Hashable, Codable, Identifiable {
    public var provider: ArtifactProvider
    public var project: String
    public var container: String
    public var name: String

    public var path: String { container + "/" + name }
    public var id: String { path }

    public init(provider: ArtifactProvider, project: String, container: String, name: String) {
        (self.provider, self.project, self.container, self.name) = (provider, project, container, name)
    }

    /// The name of the hold in the service: no path leaves this process.
    public var holdTarget: String { provider.rawValue + ":" + SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined() }

    public static func isHoldTarget(_ s: String) -> Bool {
        let p = s.split(separator: ":", omittingEmptySubsequences: false)
        return p.count == 2 && ArtifactProvider(rawValue: String(p[0])) != nil && p[1].utf8.count == 64 && p[1].allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }
}

/// What an approval is bound to.
public struct ArtifactIdentity: Sendable, Hashable, Codable {
    public var target: ArtifactTarget
    public var container: FileIdentity
    public var folder: FileIdentity
    /// The file that makes the project a project (`Package.swift`, `package.json`, the Xcode project): identity and change time.
    public var manifest: String
    /// The repository around it and the checksum of its index; nil when it lies in none. Any change of the index, also one that
    /// does not touch this folder, ends the approval (D-436).
    public var gitIndex: String?
    public var content: BuildTreeSummary

    public var digest: String {
        var h = SHA256()
        for f in [target.provider.rawValue, target.path, target.project, "\(container.device):\(container.inode)", "\(folder.device):\(folder.inode)", manifest, gitIndex ?? "-", content.digest] {
            h.update(data: Data("\(f.utf8.count):".utf8))
            h.update(data: Data(f.utf8))
        }
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

public struct ArtifactReview: Sendable, Hashable, Codable, Identifiable {
    public var target: ArtifactTarget
    public var blockers: [ArtifactBlocker]
    /// Nil while something keeps the folder from being read completely.
    public var identity: ArtifactIdentity?
    /// Without files that have a second name elsewhere. An upper bound: clones and snapshots keep their blocks.
    public var allocatedBytes: UInt64?
    public var logicalBytes: UInt64?

    public var id: String { target.id }
    public var isEligible: Bool { blockers.isEmpty && identity != nil }
}

extension ArtifactReview {
    /// Only its place; it was not read.
    public init(unread t: ArtifactTarget) { self.init(target: t, blockers: [], identity: nil, allocatedBytes: nil, logicalBytes: nil) }
}

public enum ArtifactRecognizer {
    static let maxManifestBytes = 1_048_576

    /// What build tools left in one project folder. Reads names and small files only.
    public static func targets(in project: String) -> [ArtifactTarget] {
        guard let fd = openFolder(project) else { return [] }
        defer { close(fd) }
        guard let names = BuildTreeInspector.names(fd) else { return [] }
        let set = Set(names)
        var out: [ArtifactTarget] = []
        if set.contains("Package.swift"), set.contains(".build") {
            let build = project + "/.build"
            for name in swiftOutputs(build) {
                // A release build left symbols that may belong to a version somebody uses. They keep `out` as a whole; what holds
                // none of them is offered by itself (D-447).
                if name == "out", hasReleaseSymbols(build + "/out") {
                    out += parts(of: project)
                } else {
                    out.append(ArtifactTarget(provider: .swiftPM, project: project, container: build, name: name))
                }
            }
        }
        if set.contains(".next"), set.contains("package.json"), dependsOnNext(project + "/package.json"), isNextOutput(project + "/.next") {
            out.append(ArtifactTarget(provider: .nextJS, project: project, container: project, name: ".next"))
        }
        if set.contains(NodeModules.folder), NodeModules.isInstalled(project) {
            out.append(ArtifactTarget(provider: .nodeModules, project: project, container: project, name: NodeModules.folder))
        }
        let isXcode = names.contains { $0.hasSuffix(".xcodeproj") || $0.hasSuffix(".xcworkspace") } || set.contains("Package.swift")
        if isXcode {
            for n in names where !n.hasPrefix(".git") && n != ".build" && isLocalDerivedData(project + "/" + n, project: project) {
                out.append(ArtifactTarget(provider: .xcodeBuild, project: project, container: project + "/" + n, name: BuildProductsLayout.directoryName))
            }
        }
        return out
    }

    /// The recognized folder with exactly this path.
    /// The parts of `.build/out` that never hold a product.
    static func parts(of project: String) -> [ArtifactTarget] {
        let build = project + "/.build"
        guard swiftOutputs(build).contains("out") else { return [] }
        return swiftParts.filter { names(build + "/out/" + $0) != nil }.map {
            let p = (build + "/out/" + $0) as NSString
            return ArtifactTarget(provider: .swiftPM, project: project, container: p.deletingLastPathComponent, name: p.lastPathComponent)
        }
    }

    /// Whether the target is one of this project, also as a part of an `out` that is offered as a whole.
    static func knows(_ t: ArtifactTarget) -> Bool {
        targets(in: t.project).contains(t) || t.provider == .swiftPM && names(t.project)?.contains("Package.swift") == true && parts(of: t.project).contains(t)
    }

    public static func target(at path: String) -> ArtifactTarget? {
        let one = (path as NSString).deletingLastPathComponent
        // The deepest one is `.build/out/Products/Debug`.
        return sequence(first: one) { $0.count > 1 ? ($0 as NSString).deletingLastPathComponent : nil }.prefix(4).lazy
            .flatMap { p in targets(in: p) + (names(p)?.contains("Package.swift") == true ? parts(of: p) : []) }.first { $0.path == path }
    }

    static func openFolder(_ path: String) -> Int32? {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        return fd >= 0 ? fd : nil
    }

    static func names(_ path: String) -> [String]? {
        guard let fd = openFolder(path) else { return nil }
        defer { close(fd) }
        return BuildTreeInspector.names(fd)
    }

    static func json(_ path: String) -> [String: Any]? {
        PrivateFile.read(URL(fileURLWithPath: path), maxBytes: maxManifestBytes).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    /// SwiftPM's own state file is there, and the folder has the shape of one of its two build systems.
    static func swiftOutputs(_ build: String) -> [String] {
        guard let state = json(build + "/workspace-state.json"), state["version"] is Int, state["object"] is [String: Any],
              let names = names(build) else { return [] }
        return names.filter { n in
            guard let inner = self.names(build + "/" + n).map(Set.init) else { return false }
            if n == "out" { return inner.contains("Products") && !inner.isDisjoint(with: ["Intermediates.noindex", "ModuleCache.noindex", "SDKStatCaches.noindex", "PIF.cache"]) }
            return n.wholeMatch(of: /(arm64|arm64e|x86_64)-(apple|unknown)-[a-z0-9.]+/) != nil && !inner.isDisjoint(with: ["debug", "release"])
        }
    }

    /// The parts of `.build/out` that a build makes again and that hold no symbols of a release build.
    static let swiftParts = ["Intermediates.noindex", "ModuleCache.noindex", "Products/Debug"]

    static func hasReleaseSymbols(_ out: String) -> Bool {
        (names(out + "/Products") ?? []).filter { $0 != "Debug" }.contains { c in names("\(out)/Products/\(c)")?.contains { $0.lowercased().hasSuffix(".dsym") } == true }
    }

    static func dependsOnNext(_ path: String) -> Bool {
        guard let p = json(path) else { return false }
        return ["dependencies", "devDependencies"].contains { (p[$0] as? [String: Any])?["next"] != nil }
    }

    /// Written by `next build` or `next dev`; the first level of both is known.
    static let nextNames: Set<String> = [
        "BUILD_ID", "app-build-manifest.json", "app-path-routes-manifest.json", "build", "build-manifest.json", "cache", "dev", "diagnostics", "export-detail.json", "export-marker.json",
        "fallback-build-manifest.json", "images-manifest.json", "lock", "next-minimal-server.js.nft.json", "next-server.js.nft.json", "node_modules", "package.json", "prerender-manifest.js",
        "prerender-manifest.json", "react-loadable-manifest.json", "required-server-files.js", "required-server-files.json", "routes-manifest.json", "server", "standalone", "static", "trace",
        "trace-build", "turbopack", "types",
    ]

    static func isNextOutput(_ path: String) -> Bool {
        guard let names = names(path).map(Set.init), names.contains("server"), names.contains("static") else { return false }
        return json(path + "/build-manifest.json")?["pages"] is [String: Any]
    }

    /// `info.plist` as Xcode writes it, naming a project inside this folder, and the database of the build system.
    static func isLocalDerivedData(_ path: String, project: String) -> Bool {
        guard names(path)?.contains(BuildProductsLayout.directoryName) == true,
              let data = PrivateFile.read(URL(fileURLWithPath: path + "/info.plist"), maxBytes: maxManifestBytes),
              let p = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let workspace = p["WorkspacePath"] as? String, workspace == project || workspace.hasPrefix(project + "/") else { return false }
        var st = stat()
        return lstat(path + "/Build/" + BuildProductsLayout.databasePath, &st) == 0 && st.st_mode & S_IFMT == S_IFREG
    }
}

/// Checks one recognized folder completely. The same function runs for the review and right before the removal.
public struct ArtifactGuard: Sendable {
    public static let recentSeconds: Double = 3_600

    let openUse: @Sendable (String) -> OpenUse
    /// A stable code when the build tool of a kind runs or that is not known; nil when it is quiet.
    let busy: @Sendable (ArtifactProvider) -> String?
    let now: @Sendable () -> Date
    /// Where SwiftPM keeps its lock files: the user's temporary folder.
    let lockFolder: String?
    let next: NextProject
    var projectUse: @Sendable (String, Date) -> ProjectUseState = { NodeModules.use($0, now: $1) }
    /// Deep Developer Cleanup (D-454): that a project was worked on in the last 30 days does not keep `node_modules`. Use at this
    /// moment still does: a file of the project changed within the hour, a program of it, an open file. Asked for by the user each
    /// time, never the default, and no replacement for any other check.
    public var deep = false
    var projectChanged: @Sendable (String) -> Date? = { ProjectTouch.lastChange($0) }
    /// SwiftPM's lock file lies in the temporary folder and macOS takes it away, so that old output could never be removed (TD-4038).
    /// Only with a verified toolchain, which is known to lock this way, Loadvian makes the file SwiftPM would make.
    public var makesSwiftLock = false
    var swiftRunning: @Sendable () -> Bool? = { SwiftBuildLock.toolRuns() }

    public init(openUse: @escaping @Sendable (String) -> OpenUse = OpenHandleScanner.scan, busy: @escaping @Sendable (ArtifactProvider) -> String?, now: @escaping @Sendable () -> Date = { Date() }) {
        self.init(openUse: openUse, busy: busy, now: now, lockFolder: SwiftBuildLock.folder(), next: .live)
    }

    init(openUse: @escaping @Sendable (String) -> OpenUse, busy: @escaping @Sendable (ArtifactProvider) -> String?, now: @escaping @Sendable () -> Date, lockFolder: String?, next: NextProject) {
        (self.openUse, self.busy, self.now, self.lockFolder, self.next) = (openUse, busy, now, lockFolder, next)
    }

    /// Everything of one project. Files that may be somebody's own (a database a test copies, for example) keep `.build/out` as a
    /// whole; its parts that hold none are offered by themselves (D-458).
    public func reviews(_ project: String, isCancelled: () -> Bool = { false }) -> [ArtifactReview] {
        ArtifactRecognizer.targets(in: project).flatMap { t -> [ArtifactReview] in
            let r = review(t, isCancelled: isCancelled)
            guard t.provider == .swiftPM, t.name == "out", !Self.isSwiftPart(t), r.blockers.contains(.protectedContent) else { return [r] }
            return [r] + ArtifactRecognizer.parts(of: project).map { review($0, isCancelled: isCancelled) }.filter(\.isEligible)
        }
    }

    public func review(_ t: ArtifactTarget, isCancelled: () -> Bool = { false }) -> ArtifactReview {
        var r = ArtifactReview(target: t, blockers: [])
        guard t.provider.hasEngine else {
            r.blockers = [.displayOnly]
            return r
        }
        // Recognition is repeated: the target may come from an older list.
        guard ArtifactRecognizer.knows(t) else {
            r.blockers = [.unexpectedContent]
            return r
        }
        guard let containerFD = ArtifactRecognizer.openFolder(t.container) else {
            r.blockers = [errno == ELOOP ? .symbolicLink : .unreadable]
            return r
        }
        defer { close(containerFD) }
        let fd = openat(containerFD, t.name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else {
            r.blockers = [errno == ELOOP || errno == ENOTDIR ? .symbolicLink : .unreadable]
            return r
        }
        defer { close(fd) }
        var c = stat()
        var f = stat()
        guard fstat(containerFD, &c) == 0, fstat(fd, &f) == 0, let manifest = Self.manifest(t) else {
            r.blockers = [.unreadable]
            return r
        }
        var blockers = Set<ArtifactBlocker>()
        if c.st_dev != f.st_dev { blockers.insert(.otherVolume) }
        if c.st_uid != getuid() || f.st_uid != getuid() { blockers.insert(.notOwned) }
        let git = Self.git(t)
        switch git {
        case .tracked: blockers.insert(.trackedByGit)
        case .unknown: blockers.insert(.gitUnknown)
        case .untracked: break
        }
        if t.provider == .nextJS, let names = BuildTreeInspector.names(fd) {
            if !ArtifactRecognizer.nextNames.union([".DS_Store"]).isSuperset(of: names) { blockers.insert(.unexpectedContent) }
            if names.contains("standalone") { blockers.insert(.distribution) }
        }
        if t.provider == .swiftPM, !Self.isSwiftPart(t), let names = BuildTreeInspector.names(fd), !Self.swiftNames(t.name).isSuperset(of: names) { blockers.insert(.unexpectedContent) }
        switch BuildTreeInspector.entries(fd, checkLayout: t.provider == .xcodeBuild, isDistribution: Self.isDistribution(t), isCancelled: isCancelled) {
        case .success(let l):
            r.identity = ArtifactIdentity(target: t, container: StagingArea.identity(c), folder: StagingArea.identity(f), manifest: manifest.digest, gitIndex: git.index, content: l.summary)
            (r.allocatedBytes, r.logicalBytes) = (l.summary.allocatedBytes, l.summary.logicalBytes)
            if t.provider == .nodeModules {
                blockers.formUnion(NodeModules.problems(t.project, l.entries))
            } else if let b = Self.userContent(l.entries) {
                blockers.insert(b)
            }
            let newest = max(Self.newest(l.entries), Discovery.date(f.st_mtimespec), manifest.modified)
            if now().timeIntervalSince(newest) < Self.recentSeconds { blockers.insert(.recentActivity) }
        case .failure(let p): blockers.insert(Self.blocker(p))
        }
        if let code = busy(t.provider) { blockers.insert(code == ArtifactBlocker.toolchainUnverified.rawValue ? .toolchainUnverified : .toolRunning) }
        switch interlock(t, containerFD, fd) {
        case .success: break
        case .failure(let e): blockers.insert(e.code == "interlock_unavailable" ? .interlockUnavailable : .toolRunning)
        }
        if t.provider == .nodeModules, blockers.isEmpty { blockers.formUnion(useProblems(t.project)) }
        // Looking at every program takes a moment: for `node_modules` only when nothing else speaks against it.
        if t.provider == .nextJS || t.provider == .nodeModules && blockers.isEmpty, let code = next.running(t.project) { blockers.insert(code == NextProcesses.running ? .toolRunning : .useUnknown) }
        // The project as a whole: a server that runs from it reads the build now and then, without a file open all the time.
        if blockers.isEmpty {
            switch openUse(t.project) {
            case .none: break
            case .inUse: blockers.insert(.inUse)
            case .unknown: blockers.insert(.useUnknown)
            }
        }
        r.blockers = blockers.sorted { $0.rawValue < $1.rawValue }
        return r
    }

    private func useProblems(_ project: String) -> Set<ArtifactBlocker> {
        guard deep else { return projectUse(project, now()) == .inactive ? [] : [.projectActive] }
        guard let changed = projectChanged(project) else { return [.useUnknown] }
        return now().timeIntervalSince(changed) < Self.recentSeconds ? [.recentActivity] : []
    }

    static func usesNode(_ p: ArtifactProvider) -> Bool { p == .nextJS || p == .nodeModules }

    static func blocker(_ p: CleanupPathProblem) -> ArtifactBlocker {
        switch p {
        case .protectedContent: .protectedContent
        case .distributionSymbols: .distribution
        case .differentVolume: .otherVolume
        case .symbolicLink, .notDirectory: .symbolicLink
        case .tooLarge: .tooLarge
        case .unexpectedContent: .unexpectedContent
        default: .unreadable
        }
    }

    static func swiftNames(_ output: String) -> Set<String> {
        output == "out" ? ["Products", "Intermediates.noindex", "ModuleCache.noindex", "SDKStatCaches.noindex", "CompilationCache.noindex", "PIF.cache", "XCFrameworkIntermediates", "ExplicitPrecompiledModules", "SDKExplicitPrecompiledModules", "PCH", "v5", ".DS_Store"]
            : ["debug", "release", ".DS_Store"]
    }

    static func isSwiftPart(_ t: ArtifactTarget) -> Bool { t.provider == .swiftPM && t.container != t.project + "/.build" }

    static func isDistribution(_ t: ArtifactTarget) -> @Sendable (String) -> Bool {
        let p = t.provider
        // Paths are relative to the folder; the rule for symbols needs the way from `out`.
        if isSwiftPart(t) {
            let way = String(t.path.dropFirst(t.project.count + "/.build/out/".count)) + "/"
            return { BuildProductsLayout.isSwiftPackageDistributionSymbols(way + $0) }
        }
        // What npm unpacked unchanged can be fetched again, also symbols in it.
        if p == .nodeModules { return { _ in false } }
        return { path in p == .swiftPM ? BuildProductsLayout.isSwiftPackageDistributionSymbols(path) : BuildProductsLayout.isDistributionSymbols(path) }
    }

    /// Files that no compiler or bundler makes: installers, databases of an app, keys, documents of the user. The documents name
    /// exactly this list (`docs/storage-cleanup.md` §11). Plain text is not in it: build tools write a lot of it.
    static func userContent(_ entries: [BuildTreeEntry]) -> ArtifactBlocker? {
        for e in entries {
            let ext = (e.name as NSString).pathExtension.lowercased()
            if ["ipa", "dmg", "pkg", "xip", "aab", "apk"].contains(ext) { return .distribution }
            if ["sqlite", "sqlite3", "patch", "diff", "sql", "dump", "bak", "backup", "pages", "numbers", "key", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "rtf", "rtfd", "odt", "ods", "psd", "sketch", "fig",
                "pem", "pfx", "p7b", "mobileprovision", "provisionprofile", "ppk", "gpg", "asc", "kdbx"].contains(ext) { return .protectedContent }
            if let b = userContent(e.children) { return b }
        }
        return nil
    }

    static func newest(_ entries: [BuildTreeEntry]) -> Date {
        entries.reduce(.distantPast) { max($0, Discovery.date($1.modified), newest($1.children)) }
    }

    enum Git: Equatable {
        /// Nil: no repository around it.
        case untracked(index: String?)
        case tracked
        /// No index, a damaged one, one without a checksum or one that is not understood.
        case unknown

        var index: String? { if case .untracked(let i) = self { i } else { nil } }
    }

    static func git(_ t: ArtifactTarget) -> Git {
        var p = t.container
        while p.count > 1 {
            var st = stat()
            if lstat(p + "/.git", &st) == 0 {
                // The folder of the tool is a repository of its own: that is no build output.
                guard p != t.container || t.container == t.project, let r = Discovery.tracking(t.path, in: p) else { return .unknown }
                return r.tracked ? .tracked : .untracked(index: p + ":" + r.checksum)
            }
            guard errno == ENOENT else { return .unknown }
            p = (p as NSString).deletingLastPathComponent
        }
        return .untracked(index: nil)
    }

    /// Looks once more at what may have changed since the review: directly before the folder is moved, so that a build that runs is
    /// not disturbed at all, and again when it is sealed in staging, directly before the deletion is recorded. Only the second one
    /// decides (`NextProject`); what it returns is held until the end.
    func recheck(_ approved: ArtifactIdentity, _ folder: Int32, sealed: Bool) -> Result<AnyObject?, BuildProductsRemover.Refusal> {
        let t = approved.target
        let git = Self.git(t)
        guard case .untracked = git, git.index == approved.gitIndex else { return .failure(.init(code: "git_index_changed")) }
        guard Self.usesNode(t.provider) else { return .success(nil) }
        // npm has no lock. An installation that began before the move is a running program of the project; one that begins later
        // makes a new folder.
        let locks = t.provider == .nextJS ? NextProject.take(folder) : .success(nil)
        guard case .success = locks else { return locks }
        if let code = next.running(t.project) { return .failure(.init(code: code)) }
        guard sealed else { return .success(nil) }
        switch openUse(t.project) {
        case .none: return locks
        case .inUse: return .failure(.init(code: "in_use"))
        case .unknown: return .failure(.init(code: "use_unknown"))
        }
    }

    /// The file that makes the project, with everything that would show a change of it.
    static func manifest(_ t: ArtifactTarget) -> (digest: String, modified: Date)? {
        let name: String? = switch t.provider {
        case .swiftPM: "Package.swift"
        case .nextJS, .nodeModules: "package.json"
        case .xcodeBuild: ArtifactRecognizer.names(t.project)?.first { $0.hasSuffix(".xcworkspace") || $0.hasSuffix(".xcodeproj") } ?? "Package.swift"
        case .buildCopy: nil
        }
        var st = stat()
        guard let name, lstat(t.project + "/" + name, &st) == 0, st.st_mode & S_IFMT != S_IFLNK else { return nil }
        func line(_ n: String) -> String { "\(n):\(st.st_dev):\(st.st_ino):\(st.st_size):\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)" }
        let (first, modified) = (line(name), Discovery.date(st.st_mtimespec))
        guard t.provider == .nodeModules else { return (first, modified) }
        guard lstat(t.project + "/package-lock.json", &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return (first + ";-", modified) }
        return (first + ";" + line("package-lock.json"), max(modified, Discovery.date(st.st_mtimespec)))
    }

    /// Takes what the build tool itself takes before it writes. For Next.js the deciding look is `recheck`, after the move.
    /// - Parameter removing: false for a review, which writes nothing.
    func interlock(_ t: ArtifactTarget, _ container: Int32, _ folder: Int32, removing: Bool = false) -> Result<AnyObject?, BuildProductsRemover.Refusal> {
        switch t.provider {
        // Looked at and given back at once: before the move a lock of ours would only stop the user's own build.
        case .nextJS: return NextProject.takesLocks(t.project) ? NextProject.take(folder).map { _ in nil } : .failure(.init(code: "interlock_unavailable"))
        case .xcodeBuild:
            return switch BuildDatabaseLock.acquire(folder) {
            case .held(let l): .success(l)
            case .busy: .failure(.init(code: "build_database_busy"))
            case .unavailable: .failure(.init(code: "interlock_unavailable"))
            }
        case .swiftPM:
            let build = t.project + "/.build"
            let missing: SwiftBuildLock.Missing = !makesSwiftLock || swiftRunning() != false ? .refuse : removing ? .make : .accept
            guard Self.isSwiftPart(t) else { return SwiftBuildLock.take(build: build, container, folder: lockFolder, missing: missing) }
            guard let b = ArtifactRecognizer.openFolder(build) else { return .failure(.init(code: "interlock_unavailable")) }
            defer { close(b) }
            return SwiftBuildLock.take(build: build, b, folder: lockFolder, missing: missing)
        case .nodeModules: return .success(nil)
        case .buildCopy: return .failure(.init(code: "display_only"))
        }
    }
}

/// What keeps two SwiftPM commands out of the same `.build`: `flock` on a file in the user's temporary folder whose name is the
/// path of `.build` (seen with Swift 6.4, M21). `.build/.lock` is no lock: it holds the number of the process that has it, and is
/// often gone afterwards. Proved with a real `swift build` that waited.
/// Released with the object.
final class SwiftBuildLock {
    private let fd: Int32
    private init(fd: Int32) { self.fd = fd }
    deinit { close(fd) }

    static func folder() -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count) > 0, let r = realpath(buffer, nil) else { return nil }
        defer { free(r) }
        return String(cString: r)
    }

    static func name(build: String) -> String { build.replacingOccurrences(of: ":", with: "_").replacingOccurrences(of: "/", with: "_") + ".lock" }

    /// What to do when SwiftPM's file for this folder is not there. Without it nothing in the folder shows that the SwiftPM that is
    /// used here still locks this way, so the caller has to know that: `ArtifactGuard.makesSwiftLock`.
    enum Missing { case refuse, accept, make }

    /// Whether a command of SwiftPM runs, of any version and for any folder. Nil: not known.
    static func toolRuns(_ calls: ProcessCalls = .live) -> Bool? {
        var pids = [pid_t](repeating: 0, count: 16_384)
        let size = pids.count * MemoryLayout<pid_t>.stride
        let bytes = Int(pids.withUnsafeMutableBytes { calls.pids($0.baseAddress!, Int32(size)) })
        guard bytes > 0, bytes < size else { return nil }
        var known = true
        for pid in pids.prefix(bytes / MemoryLayout<pid_t>.stride) where pid > 0 && pid != getpid() {
            guard let program = calls.program(pid) ?? NextProcesses.started(pid) else {
                // Ended since the listing, or it cannot be told what it is.
                var b = proc_bsdinfo()
                errno = 0
                let n = withUnsafeMutableBytes(of: &b) { calls.info(pid, PROC_PIDTBSDINFO, 1, $0.baseAddress!, Int32($0.count)) }
                if n == MemoryLayout<proc_bsdinfo>.size ? b.pbi_status != UInt32(SZOMB) : errno != ESRCH { known = false }
                continue
            }
            if ["swift-build", "swift-test", "swift-run", "swift-package", "swift-sdk", "swiftpm"].contains(where: (program as NSString).lastPathComponent.hasPrefix) { return true }
        }
        return known ? false : nil
    }

    static func take(build: String, _ container: Int32, folder: String?, missing: Missing = .refuse) -> Result<AnyObject?, BuildProductsRemover.Refusal> {
        let unavailable = Result<AnyObject?, BuildProductsRemover.Refusal>.failure(.init(code: "interlock_unavailable"))
        // A command with another temporary folder has another lock, but writes its number here all the same.
        let note = openat(container, ".lock", O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard note >= 0 || errno == ENOENT else { return unavailable }
        if note >= 0 {
            defer { close(note) }
            var text = [UInt8](repeating: 0, count: 32)
            let n = read(note, &text, text.count)
            guard n > 0, let pid = Int32(String(decoding: text[..<n], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0 else { return unavailable }
            if kill(pid, 0) == 0 || errno != ESRCH { return .failure(.init(code: "build_lock_busy")) }
        }
        guard let folder, let dir = ArtifactRecognizer.openFolder(folder) else { return unavailable }
        defer { close(dir) }
        let name = name(build: build)
        var fd = openat(dir, name, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC)
        if fd < 0, errno == ENOENT {
            switch missing {
            case .refuse: return unavailable
            case .accept: return .success(nil)
            // The file SwiftPM opens or makes itself. It stays, as SwiftPM's own does: taking it away would give two commands two locks.
            case .make: fd = openat(dir, name, O_RDWR | O_CREAT | O_NOFOLLOW_ANY | O_CLOEXEC, 0o644)
            }
        }
        guard fd >= 0 else { return unavailable }
        var held = stat()
        guard fstat(fd, &held) == 0, held.st_mode & S_IFMT == S_IFREG, held.st_uid == getuid() else {
            close(fd)
            return unavailable
        }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let busy = errno == EWOULDBLOCK
            close(fd)
            return busy ? .failure(.init(code: "build_lock_busy")) : unavailable
        }
        // The locked file must still be the one SwiftPM would open.
        guard let named = StagingArea.lookup(dir, name).st, StagingArea.identity(named) == StagingArea.identity(held) else {
            close(fd)
            return .failure(.init(code: "build_lock_busy"))
        }
        return .success(SwiftBuildLock(fd: fd))
    }
}

/// When somebody last worked on a project: the newest file that is not made by a tool.
enum ProjectTouch {
    static let limit = 50_000
    static let made: Set<String> = ["node_modules", ".git", ".next", ".build", "DerivedData", "vendor", ".venv"]

    /// Nil when it was not read completely.
    static func lastChange(_ project: String) -> Date? {
        var complete = true
        var newest = Date.distantPast
        var count = 0
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isDirectoryKey]
        guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: project, isDirectory: true), includingPropertiesForKeys: keys, errorHandler: { _, _ in complete = false; return false }) else { return nil }
        for case let u as URL in e {
            count += 1
            guard count <= limit, let v = try? u.resourceValues(forKeys: Set(keys)), let m = v.contentModificationDate else { return nil }
            if v.isDirectory == true {
                // The date of a folder changes with every tool that writes beside the sources.
                if made.contains(u.lastPathComponent) { e.skipDescendants() }
            } else if u.lastPathComponent != ".DS_Store" { newest = max(newest, m) }
        }
        return complete && newest > .distantPast ? newest : nil
    }
}

/// Removes one approved folder with the steps of `BuildProductsRemover`: sealed staging inside the container, a second complete
/// check, and deletion from the approved list only.
public struct ArtifactRemover: Sendable {
    let guardian: ArtifactGuard

    public init(_ g: ArtifactGuard) { guardian = g }

    /// Loadvian's own folder beside the removed one; it exists only while something is in it.
    public static func staging(of t: ArtifactTarget) -> String { t.container + "/" + StagingArea.name }

    private func remover(_ t: ArtifactTarget) -> BuildProductsRemover {
        let g = guardian
        var r = BuildProductsRemover(rootPath: t.container, busy: { g.busy(t.provider) }, openUse: guardian.openUse)
        r.name = t.name
        r.checkLayout = t.provider == .xcodeBuild
        r.isDistribution = ArtifactGuard.isDistribution(t)
        r.acceptsWhole = true
        return r
    }

    public func remove(_ approved: ArtifactIdentity, token: String, saveManifest: (Data) -> Bool, commit: () -> Bool, isCancelled: () -> Bool = { false }) -> BuildRemovalResult {
        let t = approved.target
        guard t.provider.hasEngine else { return .refused("display_only") }
        // Everything the review said must be true again, with the same contents.
        let now = guardian.review(t, isCancelled: isCancelled)
        guard now.isEligible else { return .refused(now.blockers.first?.rawValue ?? "unreadable") }
        guard now.identity == approved else { return .refused("content_changed") }
        let r = remover(t).remove(directory: "", project: approved.container, build: approved.folder, root: approved.container, content: approved.content, token: token,
                                  interlock: { guardian.interlock(t, $0, $1, removing: true) }, recheck: { guardian.recheck(approved, $0, sealed: $1) }, saveManifest: saveManifest, commit: commit, isCancelled: isCancelled)
        removeEmptyStaging(t)
        return r
    }

    /// Settles an interrupted removal: a complete folder goes back, a started deletion is reported. Deletes nothing itself.
    public func reconcile(_ approved: ArtifactIdentity, token: String, committed: Bool) -> BuildReconcileResult {
        let r = remover(approved.target).reconcile(directory: "", approved: approved.folder, project: approved.container, root: approved.container, token: token, committed: committed)
        removeEmptyStaging(approved.target)
        return r
    }

    /// What an interrupted removal left beside the project's own files, for a new approval: only entries of the first approval.
    public func leftover(_ approved: ArtifactIdentity, token: String, manifest: BuildManifest) -> Result<CleanupIdentity, CleanupPathProblem> {
        remover(approved.target).observeLeftover(token: token, original: OriginalBuild(build: approved.folder, root: approved.container, manifest: manifest))
    }

    /// Deletes that rest after its own approval.
    public func finish(_ approved: ArtifactIdentity, token: String, manifest: BuildManifest, reviewed: CleanupIdentity, commit: () -> Bool, isCancelled: () -> Bool = { false }) -> BuildRemovalResult {
        let r = remover(approved.target).finishRemoving(token: token, approved: reviewed, original: OriginalBuild(build: approved.folder, root: approved.container, manifest: manifest), commit: commit, isCancelled: isCancelled)
        removeEmptyStaging(approved.target)
        return r
    }

    /// Loadvian's own folder does not stay in a project. `rmdir` leaves one that holds anything.
    private func removeEmptyStaging(_ t: ArtifactTarget) {
        guard let fd = ArtifactRecognizer.openFolder(t.container) else { return }
        defer { close(fd) }
        _ = unlinkat(fd, StagingArea.name, AT_REMOVEDIR)
    }
}
