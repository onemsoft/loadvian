import Darwin
import Foundation

/// Whether `npm ci` would make this `node_modules` again exactly (D-446). A lock file next to it proves nothing by itself: the
/// folder must hold what the lock file says, from the public registry and with checksums, and nothing that was changed or added.
enum NodeModules {
    static let folder = "node_modules"
    /// npm's own list of what it installed, written into the folder.
    static let installed = ".package-lock.json"
    static let otherLocks = ["yarn.lock", "pnpm-lock.yaml", "bun.lock", "bun.lockb"]
    static let registry = "https://registry.npmjs.org/"
    /// Folders on the first level that npm or a tool fills by itself and makes again.
    static let toolFolders: Set<String> = [".bin", ".cache", ".vite", ".vite-temp", ".vitest", ".vitest-cache", ".prisma", ".astro", ".tmp"]
    /// npm writes a package and then runs its install script. Whatever is newer was written by somebody else.
    static let installSeconds: Double = 600

    static func isInstalled(_ project: String) -> Bool {
        access("\(project)/\(folder)/\(installed)", R_OK) == 0 && access(project + "/package.json", R_OK) == 0
    }

    static func problems(_ project: String, _ entries: [BuildTreeEntry]) -> Set<ArtifactBlocker> {
        guard !otherLocks.contains(where: { access(project + "/" + $0, F_OK) == 0 }), let manifest = json(project + "/package.json"),
              let lock = packages(project + "/package-lock.json"), let have = packages("\(project)/\(folder)/\(installed)"), !have.isEmpty,
              agrees(manifest, lock[""]), matches(have, lock) else { return [.notReproducible] }
        var out = Set<ArtifactBlocker>()
        for e in entries where e.name != installed && e.name != ".DS_Store" {
            if toolFolders.contains(e.name) {
                // Only what a tool can make again: a database or a key is not.
                if let b = ArtifactGuard.userContent([e]) { out.insert(b) }
            } else {
                out.formUnion(check(e, folder + "/" + e.name, have, installedAt: nil))
            }
        }
        // A folder that somebody emptied in part is not what npm made.
        if out.isEmpty, !have.keys.allSatisfy({ access(project + "/" + $0, F_OK) == 0 }) { return [.modifiedFiles] }
        return out
    }

    private static func check(_ e: BuildTreeEntry, _ path: String, _ have: [String: [String: Any]], installedAt: Date?) -> Set<ArtifactBlocker> {
        var at = installedAt
        if have[path] != nil {
            let files = e.children.filter { $0.type == S_IFREG }
            guard files.contains(where: { $0.name == "package.json" }) else { return [.modifiedFiles] }
            // The oldest file on the first level: a later change of one of them does not move it.
            at = files.map { Discovery.date($0.modified) }.min()
        }
        if e.type != S_IFDIR {
            guard let at else { return [.unexpectedContent] }
            return e.name != ".DS_Store" && Discovery.date(e.modified) > at.addingTimeInterval(installSeconds) ? [.modifiedFiles] : []
        }
        // Folders between packages: a scope such as `@types`, or the inner `node_modules` of a package.
        // The inner folder of a package; test data of a package can have one deeper inside.
        let isModules = e.name == folder && have[(path as NSString).deletingLastPathComponent] != nil
        if at == nil, !e.name.hasPrefix("@") { return [.unexpectedContent] }
        var out = Set<ArtifactBlocker>()
        for c in e.children {
            if isModules, c.name == ".bin" || c.name == ".DS_Store" { continue }
            let below = path + "/" + c.name
            // A package that npm does not list, inside a folder that only npm fills.
            if isModules, have[below] == nil, !c.name.hasPrefix("@"), !have.keys.contains(where: { path.hasPrefix($0 + "/") && bundled(have[$0]) }) { return [.unexpectedContent] }
            out.formUnion(check(c, below, have, installedAt: at))
            if !out.isEmpty { return out }
        }
        return out
    }

    private static func bundled(_ p: [String: Any]?) -> Bool { p?["bundleDependencies"] != nil }

    /// `npm ci` refuses when `package.json` asks for something else than the lock file was made for.
    static func agrees(_ manifest: [String: Any], _ root: [String: Any]?) -> Bool {
        guard let root else { return false }
        return ["dependencies", "devDependencies", "optionalDependencies", "peerDependencies"].allSatisfy {
            manifest[$0] as? [String: String] ?? [:] == root[$0] as? [String: String] ?? [:]
        } && manifest["workspaces"] == nil
    }

    static func matches(_ have: [String: [String: Any]], _ lock: [String: [String: Any]]) -> Bool {
        for (path, p) in have {
            guard path.hasPrefix(folder + "/"), let l = lock[path], p["link"] == nil, let v = p["version"] as? String, v == l["version"] as? String,
                  p["integrity"] as? String == l["integrity"] as? String else { return false }
            if p["inBundle"] as? Bool == true { continue }
            guard (p["resolved"] as? String)?.hasPrefix(registry) == true, (p["resolved"] as? String) == l["resolved"] as? String, p["integrity"] is String else { return false }
        }
        // Left out by npm on purpose: packages for other systems, and optional or peer ones.
        return lock.allSatisfy { path, l in path.isEmpty || have[path] != nil || ["optional", "devOptional", "peer"].contains { l[$0] as? Bool == true } }
    }

    static func packages(_ path: String) -> [String: [String: Any]]? {
        guard let j = json(path), let v = j["lockfileVersion"] as? Int, [2, 3].contains(v) else { return nil }
        return j["packages"] as? [String: [String: Any]]
    }

    private static func json(_ path: String) -> [String: Any]? {
        PrivateFile.read(URL(fileURLWithPath: path), maxBytes: 64 * 1_048_576).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    /// The same answer as under "Folders and projects": two signs that nobody worked on it for 30 days, and no recent read.
    static func use(_ project: String, now: Date) -> ProjectUseState {
        let r = Discovery(now: now, lastOpened: { _ in nil }, openUse: { _ in [] }).run([project], home: "/var/empty")
        return r.projects.first { $0.path == project }?.use ?? .unknown
    }
}
