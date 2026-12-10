import Foundation
import SRMCLI
import SRMMCP

// Thin entry point: all logic lives in SRMCLI so it can be tested without spawning the binary.
// SIGINT cancels the running task; the subprocess runner then terminates only the child
// process it started. A 3 s fallback exits if cleanup does not complete.
signal(SIGINT, SIG_IGN)
let task = Task {
    let arguments = Array(CommandLine.arguments.dropFirst())
    if arguments.first == "mcp" {
        // M4-A: MCP stdio server; stdout carries only protocol messages.
        exit(await MCPCommand.run(Array(arguments.dropFirst()), dependencies: .live()))
    }
    let output = await SRMCommandLine.run(Array(CommandLine.arguments.dropFirst()), dependencies: .live())
    if !output.stdout.isEmpty { FileHandle.standardOutput.write(Data(output.stdout.utf8)) }
    if !output.stderr.isEmpty { FileHandle.standardError.write(Data(output.stderr.utf8)) }
    exit(Task.isCancelled ? ExitCode.cancelled.rawValue : output.exitCode.rawValue)
}
let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
sigint.setEventHandler {
    task.cancel()
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
        FileHandle.standardError.write(Data("loadvian: cancelled\n".utf8))
        exit(ExitCode.cancelled.rawValue)
    }
}
sigint.resume()
dispatchMain()
