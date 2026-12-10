import Darwin
import Foundation
import SRMCLI
import SRMCore

/// `loadvian mcp`: local MCP server on stdio. stdout carries only MCP messages; diagnostics go to stderr.
/// No network listener, no telemetry, no privileges; exits when stdin closes.
public enum MCPCommand {
    static let usage = """
    USAGE:
      loadvian mcp [--socket <path>] [--enable-coordination]
      loadvian mcp --print-config claude-code|codex|cursor
      loadvian mcp --list-tools [--enable-coordination]

    Runs a Model Context Protocol server on stdin/stdout for AI coding agents (MCP 2026-07-28, with
    the 2025-11-25 / 2025-06-18 / 2025-03-26 initialize handshake for older clients).

      --socket <path>          Daemon socket (default: per-user temporary directory)
      --enable-coordination    Also expose session, admission, lease, approval-request, device and build
                               tools. They work against a test-namespace daemon, or a production daemon
                               only after the user activated it (M4-B). No tool can approve anything.
      --print-config <client>  Print an example client configuration; never edits client files
      --list-tools             Print the tool names this server would expose, then exit

    """

    public static func run(_ arguments: [String], dependencies: CLIDependencies) async -> Int32 {
        var socket: String?
        var coordination = false
        var printConfig: String?
        var listTools = false
        var i = 0
        func fail(_ m: String) -> Int32 {
            FileHandle.standardError.write(Data("loadvian: error: usage: \(m)\n\(usage)".utf8))
            return ExitCode.usage.rawValue
        }
        while i < arguments.count {
            switch arguments[i] {
            case "-h", "--help":
                FileHandle.standardOutput.write(Data(usage.utf8))
                return 0
            case "--enable-coordination": coordination = true
            case "--list-tools": listTools = true
            case "--socket", "--print-config":
                guard i + 1 < arguments.count else { return fail("\(arguments[i]) needs a value") }
                if arguments[i] == "--socket" { socket = arguments[i + 1] } else { printConfig = arguments[i + 1] }
                i += 1
            default:
                return fail("unknown option '\(DiagnosticSanitizer(maxCharacters: 40).sanitize(arguments[i]))'")
            }
            i += 1
        }
        if let client = printConfig {
            guard let text = AgentConfig.example(client: client, executable: executablePath(), coordination: coordination)
            else { return fail("unknown client '\(DiagnosticSanitizer(maxCharacters: 40).sanitize(client))'") }
            FileHandle.standardOutput.write(Data(text.utf8))
            return 0
        }
        let server = MCPServer(socketPath: socket ?? dependencies.socketPath(), coordinationEnabled: coordination,
                               dependencies: dependencies)
        if listTools {
            FileHandle.standardOutput.write(Data((server.toolbox.specs.map(\.name).joined(separator: "\n") + "\n").utf8))
            return 0
        }
        signal(SIGPIPE, SIG_IGN)
        let reader = LineReader(fd: STDIN_FILENO, limit: MCPProtocol.maxLineBytes)
        while let line = reader.next() {
            let response: Data?
            switch line {
            case .line(let data):
                if data.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }) { continue }
                response = await server.handle(data)
            case .tooLong:
                response = await server.handle(Data(count: MCPProtocol.maxLineBytes + 1))
            }
            if let response {
                var out = response
                out.append(0x0A)
                guard write(out) else { break } // client went away
            }
        }
        await server.shutdown()
        return 0
    }

    static func write(_ data: Data) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(STDOUT_FILENO, raw.baseAddress! + offset, raw.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += n
            }
            return true
        }
    }

    static func executablePath() -> String {
        let arg0 = CommandLine.arguments.first ?? "loadvian"
        let url = arg0.hasPrefix("/") ? URL(fileURLWithPath: arg0)
            : URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(arg0)
        return url.standardizedFileURL.resolvingSymlinksInPath().path
    }
}

/// Bounded newline reader over a file descriptor (blocking). Lines longer than `limit` are skipped
/// up to the next newline and reported once as `.tooLong`.
final class LineReader {
    enum Item { case line(Data), tooLong }
    private let fd: Int32
    private let limit: Int
    private var buffer = Data()
    private var discarding = false
    private var eof = false

    init(fd: Int32, limit: Int) {
        self.fd = fd
        self.limit = limit
    }

    func next() -> Item? {
        while true {
            if let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<nl]
                buffer.removeSubrange(buffer.startIndex...nl)
                if discarding { discarding = false; return .tooLong }
                return .line(Data(line))
            }
            if buffer.count > limit {
                buffer.removeAll(keepingCapacity: true)
                discarding = true
            }
            if eof {
                defer { buffer.removeAll() }
                if discarding { discarding = false; return .tooLong }
                return buffer.isEmpty ? nil : .line(buffer)
            }
            var chunk = [UInt8](repeating: 0, count: 64 * 1024)
            let n = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress!, $0.count) }
            if n > 0 {
                buffer.append(contentsOf: chunk[0..<n])
            } else if n == 0 || errno != EINTR {
                eof = true
            }
        }
    }
}
