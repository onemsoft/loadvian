import Foundation
import SRMCore

/// Determines the active developer directory and Xcode version (read-only).
public struct XcodeLocator: Sendable {
    private let runner: any CommandRunner
    private let clock: any SRMClock
    private let sanitizer: DiagnosticSanitizer
    private let directoryExists: @Sendable (String) -> Bool

    public init(runner: any CommandRunner = ProcessCommandRunner(), clock: any SRMClock = SystemClock(),
                sanitizer: DiagnosticSanitizer = DiagnosticSanitizer(),
                directoryExists: @escaping @Sendable (String) -> Bool = { path in
                    var isDir: ObjCBool = false
                    return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
                }) {
        self.runner = runner
        self.clock = clock
        self.sanitizer = sanitizer
        self.directoryExists = directoryExists
    }

    public func environment() async -> XcodeEnvironment {
        var issues: [DiagnosticError] = []
        let devDir: String?
        switch await run(.xcodeSelectPrintPath) {
        case .success(let r) where r.succeeded:
            let path = String(decoding: r.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            devDir = path.isEmpty ? nil : path
        case .success(let r):
            issues.append(DiagnosticError(code: .developerDirectoryInvalid, message: "xcode-select -p failed",
                                          context: ["stderr": sanitizer.sanitize(r.stderr)]))
            devDir = nil
        case .failure(let e):
            issues.append(e)
            devDir = nil
        }

        guard let devDir else {
            return XcodeEnvironment(status: issues.isEmpty ? .notFound : .developerDirectoryInvalid,
                                    developerDirectory: nil, xcodeVersion: nil, buildVersion: nil,
                                    issues: issues, collectedAt: clock.now())
        }
        let shown = sanitizer.sanitize(devDir)
        guard directoryExists(devDir) else {
            issues.append(DiagnosticError(code: .developerDirectoryInvalid, message: "developer directory does not exist",
                                          context: ["path": shown]))
            return XcodeEnvironment(status: .developerDirectoryInvalid, developerDirectory: shown,
                                    xcodeVersion: nil, buildVersion: nil, issues: issues, collectedAt: clock.now())
        }
        if devDir.hasPrefix("/Library/Developer/CommandLineTools") {
            issues.append(DiagnosticError(code: .commandLineToolsOnly,
                                          message: "only Command Line Tools are selected; simctl requires Xcode"))
            return XcodeEnvironment(status: .commandLineToolsOnly, developerDirectory: shown,
                                    xcodeVersion: nil, buildVersion: nil, issues: issues, collectedAt: clock.now())
        }

        var version: String?
        var build: String?
        switch await run(.xcodebuildVersion) {
        case .success(let r) where r.succeeded:
            (version, build) = Self.parseXcodebuildVersion(String(decoding: r.stdout, as: UTF8.self))
            if version == nil {
                issues.append(DiagnosticError(code: .invalidOutput, message: "could not parse xcodebuild -version"))
            }
        case .success(let r):
            issues.append(DiagnosticError(code: .commandFailed, message: "xcodebuild -version failed",
                                          context: ["stderr": sanitizer.sanitize(r.stderr)]))
        case .failure(let e):
            issues.append(e)
        }
        return XcodeEnvironment(status: version == nil ? .unrecognized("version_unknown") : .available,
                                developerDirectory: shown, xcodeVersion: version, buildVersion: build,
                                issues: issues, collectedAt: clock.now())
    }

    /// Parses "Xcode 27.2\nBuild version 27B52".
    public static func parseXcodebuildVersion(_ text: String) -> (version: String?, build: String?) {
        var version: String?
        var build: String?
        for line in text.split(whereSeparator: \.isNewline) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("Xcode ") { version = String(t.dropFirst("Xcode ".count)).trimmingCharacters(in: .whitespaces) }
            if t.hasPrefix("Build version ") { build = String(t.dropFirst("Build version ".count)).trimmingCharacters(in: .whitespaces) }
        }
        if version?.isEmpty == true { version = nil }
        if build?.isEmpty == true { build = nil }
        return (version, build)
    }

    private func run(_ command: KnownCommand) async -> Result<CommandResult, DiagnosticError> {
        do {
            return .success(try await runner.run(command.spec))
        } catch let e as CommandError {
            return .failure(e.diagnostic())
        } catch {
            return .failure(DiagnosticError(code: .internalError, message: sanitizer.sanitize(String(describing: error))))
        }
    }
}
