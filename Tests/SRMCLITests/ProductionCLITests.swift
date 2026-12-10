import Foundation
import IPCKit
import PolicyKit
import SRMCore
@testable import SRMCLI
import XCTest

/// M4-B: the real build adapter builds a fixed argv (no shell, no free-form arguments) and power
/// commands accept only a canonical UDID. Nothing is executed here.
final class ProductionCLITests: XCTestCase {
    let udid = "0F4E2A1C-1111-4222-8333-944455556666"

    func info(scheme: String = "App", action: BuildAction = .build, destination: BuildDestination = .genericSimulator,
              device: String? = nil, derived: String = "/s/derived-data/bid-1") -> ExecutionInfo {
        ExecutionInfo(request: ExecutionRequest(containerPath: "/p/App.xcodeproj", containerKind: .project, scheme: scheme,
                                                configuration: "Debug", action: action, destination: destination),
                      derivedDataPath: derived, destinationDeviceId: device, phase: .launching)
    }

    func testBuildArgumentsAreFixedAndBounded() {
        XCTAssertEqual(XcodeBuildPlan.arguments(info()), [
            "xcodebuild", "-project", "/p/App.xcodeproj", "-scheme", "App", "-configuration", "Debug",
            "-destination", "generic/platform=iOS Simulator", "-derivedDataPath", "/s/derived-data/bid-1", "-jobs", "2",
            "-onlyUsePackageVersionsFromResolvedFile", "-hideShellScriptEnvironment", "build"])
        let test = XcodeBuildPlan.arguments(info(action: .test, destination: .leasedDevice, device: udid))
        XCTAssertEqual(test.map { Array($0.suffix(3)) }, ["-parallel-testing-enabled", "NO", "test"])
        XCTAssertTrue(test?.contains("id=\(udid)") ?? false)
        XCTAssertNil(XcodeBuildPlan.arguments(info(scheme: "-showBuildSettings")))
        XCTAssertNil(XcodeBuildPlan.arguments(info(destination: .leasedDevice, device: nil)))
        XCTAssertNil(XcodeBuildPlan.arguments(info(destination: .leasedDevice, device: udid.lowercased())))
        XCTAssertNil(XcodeBuildPlan.arguments(info(derived: "/s/../etc")))
        XCTAssertEqual(XcodeBuildPlan.executable, "/usr/bin/xcrun")
    }

    func testPowerCommandNeedsCanonicalUDID() {
        XCTAssertEqual(SimctlPowerCommand.spec(udid: udid, action: .shutdown)?.arguments, ["simctl", "shutdown", udid])
        XCTAssertNil(SimctlPowerCommand.spec(udid: udid.lowercased(), action: .boot))
        XCTAssertNil(SimctlPowerCommand.spec(udid: "booted", action: .shutdown), "never the 'booted'/'all' aliases")
        XCTAssertNil(SimctlPowerCommand.spec(udid: "all", action: .shutdown))
    }

    /// Pilot finding 3: success only when the build succeeded and SRM acknowledged the completion.
    func testBuildRunExitSemantics() {
        func o(_ state: String, _ exit: Int32?) -> XcodeBuildRunner.Outcome {
            XcodeBuildRunner.Outcome(state: state, exitStatus: exit, durationMilliseconds: 1, logPath: "/l", pid: 1, timedOut: false)
        }
        XCTAssertEqual(BuildRunStatus.exitCode(outcome: o("exited", 0), completion: .acknowledged), .success)
        XCTAssertEqual(BuildRunStatus.exitCode(outcome: o("exited", 65), completion: .acknowledged), .buildFailed)
        XCTAssertEqual(BuildRunStatus.exitCode(outcome: o("signaled", nil), completion: .acknowledged), .buildFailed)
        XCTAssertEqual(BuildRunStatus.exitCode(outcome: o("exited", 0), completion: .pending), .tempFailure,
                       "the pilot case: build succeeded, SRM not yet acknowledged")
        XCTAssertEqual(BuildRunStatus.exitCode(outcome: o("exited", 0), completion: .failed), .coordinationFailed)
        XCTAssertEqual(BuildRunStatus.exitCode(outcome: o("still_running", nil), completion: .pending), .tempFailure)
        XCTAssertTrue(BuildRunStatus.isPending(.executionStillRunning))
        XCTAssertFalse(BuildRunStatus.isPending(.sessionNotFound))
        // Simulator pilot: the daemon ended the workload at the end of the descendant grace before the
        // client's completion retry arrived; that is an acknowledgement, other end states are not.
        func w(_ state: WorkloadState, _ reason: PolicyReasonCode?) -> WorkloadRecord {
            WorkloadRecord(id: "wkl_1", sessionId: "ses_1", requestId: "r", category: .build, projectId: "p",
                           buildIdentity: nil, leaseId: nil, deviceId: nil, label: nil, state: state, endReason: reason,
                           lastEvaluation: PolicyEvaluation(decision: .allow, reasons: []), createdAt: Date())
        }
        XCTAssertTrue(BuildRunStatus.endedByObservation(w(.ended, .processExited)))
        XCTAssertFalse(BuildRunStatus.endedByObservation(w(.ended, .sessionEnded)))
        XCTAssertFalse(BuildRunStatus.endedByObservation(w(.running, nil)))
    }
}
