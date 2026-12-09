import Foundation

/// Canonical JSON coding used for CLI output and fixtures: deterministic key order,
/// ISO-8601 dates, no escaping of forward slashes.
public enum SRMJSON {
    public static func encoder(pretty: Bool = true) -> JSONEncoder {
        let e = JSONEncoder()
        var f: JSONEncoder.OutputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if pretty { f.insert(.prettyPrinted) }
        e.outputFormatting = f
        e.dateEncodingStrategy = .iso8601
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
