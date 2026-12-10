import Foundation

/// Declarative tool contract: produces the MCP `inputSchema` and validates arguments before any
/// handler runs (unknown members are rejected, numbers are bounded, identifiers are constrained).
struct ToolParam {
    enum Kind { case string, integer, boolean }
    let name: String
    let kind: Kind
    let description: String
    var allowed: [String]? = nil
    var range: ClosedRange<Int>? = nil
    /// Daemon identifier grammar `[A-Za-z0-9._:-]{1,64}` (IPC protocol §3).
    var identifier = false
    /// Free text bounded in length (labels, fence tokens).
    var maxLength = 256

    static let identifierPattern = "^[A-Za-z0-9._:-]{1,64}$"

    var schema: [String: Any] {
        var s: [String: Any] = ["description": description]
        switch kind {
        case .string:
            s["type"] = "string"
            if let allowed { s["enum"] = allowed }
            if identifier { s["pattern"] = Self.identifierPattern } else { s["maxLength"] = maxLength }
        case .integer:
            s["type"] = "integer"
            if let range { s["minimum"] = range.lowerBound; s["maximum"] = range.upperBound }
        case .boolean:
            s["type"] = "boolean"
        }
        return s
    }
}

struct ToolSpec {
    let name: String
    let title: String
    let description: String
    var params: [ToolParam] = []
    var required: [String] = []
    var readOnly = true
    var idempotent = true
    /// Coordination (mutating) tools are listed only with `loadvian mcp --enable-coordination`.
    var coordination = false

    var definition: [String: Any] {
        var properties: [String: Any] = [:]
        for p in params { properties[p.name] = p.schema }
        var input: [String: Any] = ["type": "object", "properties": properties, "additionalProperties": false]
        if !required.isEmpty { input["required"] = required }
        return [
            "name": name,
            "title": title,
            "description": description,
            "inputSchema": input,
            "annotations": [
                "title": title,
                "readOnlyHint": readOnly,
                "destructiveHint": false,
                "idempotentHint": idempotent,
                // Local daemon and host only; no external systems.
                "openWorldHint": false,
            ] as [String: Any],
        ]
    }

    /// Returns a message describing the first invalid argument, or nil when the arguments are valid.
    func validate(_ args: [String: Any]) -> String? {
        let known = Dictionary(uniqueKeysWithValues: params.map { ($0.name, $0) })
        for key in args.keys.sorted() where known[key] == nil {
            return "unknown argument '\(String(key.prefix(40)))'"
        }
        for r in required where args[r] == nil || args[r] is NSNull {
            return "missing required argument '\(r)'"
        }
        for p in params {
            guard let v = args[p.name], !(v is NSNull) else { continue }
            switch p.kind {
            case .string:
                guard let s = v as? String else { return "'\(p.name)' must be a string" }
                if let allowed = p.allowed, !allowed.contains(s) {
                    return "'\(p.name)' must be one of: \(allowed.joined(separator: ", "))"
                }
                if p.identifier, s.range(of: ToolParam.identifierPattern, options: .regularExpression) == nil {
                    return "'\(p.name)' must match \(ToolParam.identifierPattern)"
                }
                if s.count > p.maxLength { return "'\(p.name)' is longer than \(p.maxLength) characters" }
            case .integer:
                guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                      n.doubleValue == n.doubleValue.rounded(), let i = Int(exactly: n.doubleValue) else {
                    return "'\(p.name)' must be an integer"
                }
                if let range = p.range, !range.contains(i) {
                    return "'\(p.name)' must be in \(range.lowerBound)...\(range.upperBound)"
                }
            case .boolean:
                guard let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else {
                    return "'\(p.name)' must be a boolean"
                }
            }
        }
        return nil
    }
}

/// Typed access to validated arguments.
struct ToolArgs {
    let raw: [String: Any]
    func string(_ k: String) -> String? { raw[k] as? String }
    func int(_ k: String) -> Int? { (raw[k] as? NSNumber).flatMap { Int(exactly: $0.doubleValue) } }
    func bool(_ k: String, default d: Bool) -> Bool { (raw[k] as? NSNumber)?.boolValue ?? d }
}

/// Makes CLI/daemon documents concise: a measurement `{value, unit, source, validity, derivation, …}`
/// becomes `{value, unit, validity}`; a timestamp triple becomes its wall-clock string. Values are
/// never invented or recomputed, and unknown stays unknown (no `value`).
enum Compact {
    static func apply(_ v: Any) -> Any {
        if let d = v as? [String: Any] {
            if d["validity"] != nil, d["unit"] != nil || d["source"] != nil {
                var m: [String: Any] = ["validity": d["validity"] as Any]
                if let value = d["value"] { m["value"] = apply(value) }
                if let unit = d["unit"] { m["unit"] = unit }
                return m
            }
            if d["wallClock"] != nil, d["monotonicNanoseconds"] != nil { return d["wallClock"] as Any }
            var out: [String: Any] = [:]
            for (k, x) in d { out[k] = apply(x) }
            return out
        }
        if let a = v as? [Any] { return a.map(apply) }
        return v
    }
}
