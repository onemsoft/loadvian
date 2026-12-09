import Foundation
import SRMCore
@testable import SimulatorKit
import XCTest

final class XcodeLocatorTests: XCTestCase {
    private let selectLabel = KnownCommand.xcodeSelectPrintPath.spec.label
    private let buildLabel = KnownCommand.xcodebuildVersion.spec.label

    private func locate(_ replies: [String: FakeRunner.Reply], exists: Bool = true) async -> XcodeEnvironment {
        let locator = XcodeLocator(runner: FakeRunner(replies), clock: FixedClock(),
                                   sanitizer: DiagnosticSanitizer(homeDirectory: "/Users/tester"),
                                   directoryExists: { _ in exists })
        return await locator.environment()
    }

    func testParsesXcodebuildVersion() {
        let (v, b) = XcodeLocator.parseXcodebuildVersion("Xcode 27.2\nBuild version 27B52\n")
        XCTAssertEqual(v, "27.2")
        XCTAssertEqual(b, "27B52")
        let (v2, b2) = XcodeLocator.parseXcodebuildVersion("garbage")
        XCTAssertNil(v2)
        XCTAssertNil(b2)
    }

    func testAvailable() async {
        let env = await locate([
            selectLabel: ok(selectLabel, Data("/Applications/Xcode.app/Contents/Developer\n".utf8)),
            buildLabel: ok(buildLabel, Data("Xcode 27.2\nBuild version 27B52\n".utf8)),
        ])
        XCTAssertEqual(env.status, .available)
        XCTAssertEqual(env.xcodeVersion, "27.2")
        XCTAssertEqual(env.buildVersion, "27B52")
        XCTAssertEqual(env.developerDirectory, "/Applications/Xcode.app/Contents/Developer")
        XCTAssertEqual(env.issues, [])
    }

    func testCommandLineToolsOnly() async {
        let env = await locate([selectLabel: ok(selectLabel, Data("/Library/Developer/CommandLineTools\n".utf8))])
        XCTAssertEqual(env.status, .commandLineToolsOnly)
        XCTAssertNil(env.xcodeVersion)
    }

    func testMissingDeveloperDirectory() async {
        let env = await locate([selectLabel: ok(selectLabel, Data("/Users/tester/Old/Xcode.app/Contents/Developer\n".utf8))],
                               exists: false)
        XCTAssertEqual(env.status, .developerDirectoryInvalid)
        XCTAssertEqual(env.developerDirectory, "~/Old/Xcode.app/Contents/Developer", "home is sanitized")
    }

    func testXcodeSelectMissing() async {
        let env = await locate([selectLabel: .error(CommandError.spawnFailed(label: selectLabel, detail: "x"))])
        XCTAssertEqual(env.status, .developerDirectoryInvalid)
        XCTAssertEqual(env.issues.first?.code, .commandSpawnFailed)
    }

    func testXcodeSelectFailure() async {
        let env = await locate([selectLabel: fail(selectLabel, status: 2, stderr: "xcode-select: error: unable to get active developer directory")])
        XCTAssertEqual(env.status, .developerDirectoryInvalid)
    }

    func testXcodebuildFailureKeepsDirectory() async {
        let env = await locate([
            selectLabel: ok(selectLabel, Data("/Applications/Xcode.app/Contents/Developer\n".utf8)),
            buildLabel: fail(buildLabel, status: 69, stderr: "You have not agreed to the Xcode license agreements."),
        ])
        XCTAssertEqual(env.status, .unrecognized("version_unknown"))
        XCTAssertEqual(env.issues.first?.code, .commandFailed)
        XCTAssertNotNil(env.developerDirectory)
    }
}
