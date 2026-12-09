import Foundation
import SRMCore

/// The JSON document printed on stdout for every `--json` invocation.
struct Envelope<Payload: Encodable>: Encodable {
    let schemaVersion = SRMIdentity.jsonSchemaVersion
    let tool = SRMIdentity.cliName
    let toolVersion = SRMIdentity.version
    let command: String
    let generatedAt: Date
    let ok: Bool
    let data: Payload?
    let errors: [DiagnosticError]
}

public struct CLIOutput: Sendable, Equatable {
    public var exitCode: ExitCode
    public var stdout: String
    public var stderr: String

    public init(exitCode: ExitCode, stdout: String = "", stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

enum Render {
    static func json<P: Encodable>(_ envelope: Envelope<P>) -> String {
        do {
            let data = try SRMJSON.encoder(pretty: true).encode(envelope)
            return String(decoding: data, as: UTF8.self) + "\n"
        } catch {
            // Encoding our own value types should never fail; emit a minimal valid document.
            return "{\"ok\":false,\"errors\":[{\"code\":\"internal_error\",\"message\":\"encoding failed\",\"context\":{}}]}\n"
        }
    }

    static func errorLine(_ e: DiagnosticError) -> String {
        "\(SRMIdentity.cliName): error: \(e.code.rawValue): \(e.message)\n"
    }

    static func bytes(_ value: UInt64?) -> String {
        guard let value else { return "unknown" }
        return formatted(Int64(clamping: value), .memory)
    }

    /// Never prints "Zero KB": a real zero must read as a number.
    static func formatted(_ value: Int64, _ style: ByteCountFormatter.CountStyle) -> String {
        let f = ByteCountFormatter()
        f.countStyle = style
        f.allowsNonnumericFormatting = false
        return f.string(fromByteCount: value)
    }

    static func bytes(_ value: Int64?) -> String {
        guard let value else { return "unknown" }
        return formatted(value, .file)
    }

    static func table(_ header: [String], _ rows: [[String]]) -> String {
        let all = [header] + rows
        var widths = Array(repeating: 0, count: header.count)
        for row in all { for (i, cell) in row.enumerated() where i < widths.count { widths[i] = max(widths[i], cell.count) } }
        var out = ""
        for row in all {
            let cells = row.enumerated().map { i, c in
                i == row.count - 1 ? c : c.padding(toLength: widths[i], withPad: " ", startingAt: 0)
            }
            out += cells.joined(separator: "  ") + "\n"
        }
        return out
    }
}
