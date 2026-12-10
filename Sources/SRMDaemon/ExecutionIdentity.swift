import Foundation
import IPCKit
import LeaseKit

/// Pure identity rules for Loadvian-managed builds (M4-B pilot findings 1 and 2).
///
/// The primary build process is recognized by *verified* evidence only: its executable
/// (`/usr/bin/xcrun`, which execs `xcodebuild` in place, or an Xcode `usr/bin/xcodebuild`) and the
/// managed `-derivedDataPath` argument, which is unique per build identity and namespace (the
/// coordinator never runs two executions of one identity). Environment markers are not identity:
/// macOS does not expose the environment of `xcrun`/`xcodebuild`, while helpers such as `ibtoold`
/// inherit and expose it and outlive the build.
public enum ExecutionIdentity {
    public enum Role: String, Sendable, Hashable {
        /// The managed `xcrun`/`xcodebuild` process itself.
        case primary
        /// In the primary's process tree, or carrying this execution's inherited marker.
        case descendant
        /// Anything else.
        case unrelated
    }

    /// How long positively identified descendants that outlive the primary keep the reservation
    /// before they are reported as detached helpers (never signalled).
    public static let descendantGraceNanoseconds: UInt64 = 30_000_000_000

    public static func isBuildExecutable(_ path: String?) -> Bool {
        guard let path, path.hasPrefix("/"), !path.contains("/../") else { return false }
        return path == "/usr/bin/xcrun" || path.hasSuffix("/usr/bin/xcodebuild")
    }

    /// The value following `-derivedDataPath` (first occurrence), if any.
    public static func derivedDataArgument(_ arguments: [String]) -> String? {
        guard let i = arguments.firstIndex(of: "-derivedDataPath"), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }

    public static func isPrimary(_ p: ObservedProcess, derivedDataPath: String) -> Bool {
        !derivedDataPath.isEmpty && isBuildExecutable(p.executablePath)
            && derivedDataArgument(p.arguments) == derivedDataPath
    }

    /// Processes below `root` in the parent chain of `list` (bounded depth; cycles ignored).
    public static func descendants(of root: Int32, in list: [ObservedProcess]) -> [ObservedProcess] {
        let parent = Dictionary(list.compactMap { p in p.parentPid.map { (p.pid, $0) } }, uniquingKeysWith: { a, _ in a })
        return list.filter { p in
            var current = p.parentPid
            var depth = 0
            while let c = current, c > 1, depth < 64 {
                if c == root { return true }
                current = parent[c]
                depth += 1
            }
            return false
        }
    }

    public static func classify(_ p: ObservedProcess, primaryPid: Int32?, derivedDataPath: String, workloadId: String,
                                treeMembers: Set<Int32>) -> Role {
        if let primaryPid, p.pid == primaryPid { return isPrimary(p, derivedDataPath: derivedDataPath) ? .primary : .unrelated }
        if primaryPid == nil, isPrimary(p, derivedDataPath: derivedDataPath) { return .primary }
        if treeMembers.contains(p.pid) || p.markers[ExecutionMarker.workloadId] == workloadId { return .descendant }
        return .unrelated
    }

    /// Fields of a surviving build reconstructed from its arguments after a daemon restart.
    public struct Recovered: Sendable, Hashable {
        public var derivedDataPath: String
        public var buildIdentity: String
        public var request: ExecutionRequest
        public var destinationDeviceId: String?
    }

    /// A primary build process of this namespace (`derivedDataRoot/bid-…`), from its arguments only.
    public static func recover(_ p: ObservedProcess, derivedDataRoot: String) -> Recovered? {
        guard isBuildExecutable(p.executablePath), let path = derivedDataArgument(p.arguments),
              (path as NSString).deletingLastPathComponent == derivedDataRoot else { return nil }
        let bid = (path as NSString).lastPathComponent
        guard bid.hasPrefix("bid-"), LeaseIdentifiers.isSafeToken(bid) else { return nil }
        func value(_ flag: String) -> String? {
            guard let i = p.arguments.firstIndex(of: flag), i + 1 < p.arguments.count else { return nil }
            return p.arguments[i + 1]
        }
        let kind: BuildContainerKind = value("-workspace") != nil ? .workspace : .project
        let container = value("-workspace") ?? value("-project") ?? ""
        let action: BuildAction = p.arguments.last == "test" ? .test : .build
        var device: String?
        if let d = value("-destination"), d.hasPrefix("id=") {
            let udid = String(d.dropFirst(3))
            if UUID(uuidString: udid)?.uuidString == udid { device = udid }
        }
        let request = ExecutionRequest(containerPath: container, containerKind: kind, scheme: value("-scheme") ?? "",
                                       configuration: value("-configuration") ?? "", action: action,
                                       destination: device == nil ? .genericSimulator : .leasedDevice)
        return Recovered(derivedDataPath: path, buildIdentity: bid, request: request, destinationDeviceId: device)
    }
}
