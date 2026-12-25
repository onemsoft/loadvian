import SRMCore

/// The complete set of external commands the harness is allowed to run (Phase 01 + Phase 03). All are read-only.
///
/// Note: `simctl list` talks to CoreSimulatorService and may cause launchd to start that
/// service on demand if it is not running. It does not boot any simulator device.
/// `simctl bootstatus` is deliberately absent: it can boot a shutdown device.
public enum KnownCommand: Sendable, CaseIterable {
    case simctlListAll
    case xcodeSelectPrintPath
    case xcodebuildVersion
    /// Phase 03: runtime disk images (size, state, mount) for storage reporting. Read-only listing;
    /// no other `simctl runtime` verb is ever issued.
    case simctlRuntimeListJSON
    /// M21: the APFS containers with the use of each volume. Read-only and without root.
    case diskutilAPFSList

    public var spec: CommandSpec {
        switch self {
        case .simctlListAll:
            CommandSpec(executablePath: "/usr/bin/xcrun", arguments: ["simctl", "list", "-j"],
                        label: "simctl list", timeout: .seconds(30), maxStdoutBytes: 16 * 1024 * 1024)
        case .xcodeSelectPrintPath:
            CommandSpec(executablePath: "/usr/bin/xcode-select", arguments: ["-p"],
                        label: "xcode-select -p", timeout: .seconds(10), maxStdoutBytes: 4 * 1024)
        case .xcodebuildVersion:
            CommandSpec(executablePath: "/usr/bin/xcodebuild", arguments: ["-version"],
                        label: "xcodebuild -version", timeout: .seconds(20), maxStdoutBytes: 4 * 1024)
        case .simctlRuntimeListJSON:
            CommandSpec(executablePath: "/usr/bin/xcrun", arguments: ["simctl", "runtime", "list", "-j"],
                        label: "simctl runtime list", timeout: .seconds(30), maxStdoutBytes: 4 * 1024 * 1024)
        case .diskutilAPFSList:
            CommandSpec(executablePath: "/usr/sbin/diskutil", arguments: ["apfs", "list", "-plist"],
                        label: "diskutil apfs list", timeout: .seconds(20), maxStdoutBytes: 4 * 1024 * 1024)
        }
    }
}
