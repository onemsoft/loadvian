import Foundation

/// Sanitizes diagnostic text before it is stored, printed or embedded in errors.
/// - replaces the current home directory with `~`
/// - replaces any other `/Users/<name>` prefix with `/Users/USER`
/// - removes control characters (including ANSI escapes) except newline/tab
/// - bounds the length
public struct DiagnosticSanitizer: Sendable {
    public var homeDirectory: String?
    public var maxCharacters: Int

    public init(homeDirectory: String? = NSHomeDirectory(), maxCharacters: Int = 2_048) {
        self.homeDirectory = homeDirectory
        self.maxCharacters = max(16, maxCharacters)
    }

    public func sanitize(_ text: String) -> String {
        var s = text
        if let home = homeDirectory, home.count > 1 {
            s = s.replacingOccurrences(of: home, with: "~")
        }
        s = Self.redactUserPaths(s)
        s = String(String.UnicodeScalarView(s.unicodeScalars.filter { scalar in
            scalar == "\n" || scalar == "\t" || !(scalar.properties.generalCategory == .control)
        }))
        if s.count > maxCharacters {
            s = String(s.prefix(maxCharacters)) + "…[truncated]"
        }
        return s
    }

    public func sanitize(_ data: Data) -> String {
        sanitize(String(decoding: data.prefix(maxCharacters * 4), as: UTF8.self))
    }

    static func redactUserPaths(_ s: String) -> String {
        guard s.contains("/Users/") else { return s }
        var result = ""
        var rest = Substring(s)
        while let r = rest.range(of: "/Users/") {
            result += rest[..<r.lowerBound]
            result += "/Users/"
            var tail = rest[r.upperBound...]
            if let first = tail.first, first == "U", tail.hasPrefix("USER") {
                // already redacted
            } else if let first = tail.first, first == "S", tail.hasPrefix("Shared") {
                // shared folder is not personal
            } else {
                let end = tail.firstIndex(where: { $0 == "/" || $0 == " " || $0 == "\"" || $0 == "\n" || $0 == "'" }) ?? tail.endIndex
                result += "USER"
                tail = tail[end...]
            }
            rest = tail
        }
        result += rest
        return result
    }
}
