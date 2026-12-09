/// Simulator UDID validation (8-4-4-4-12 hexadecimal). Canonical form is upper case.
public enum SimulatorUDID {
    public static func canonical(_ raw: String) -> String? {
        let upper = raw.uppercased()
        let groups = upper.split(separator: "-", omittingEmptySubsequences: false)
        guard groups.map(\.count) == [8, 4, 4, 4, 12] else { return nil }
        for g in groups where !g.allSatisfy({ $0.isHexDigit && $0.isASCII }) { return nil }
        return upper
    }

    public static func isValid(_ raw: String) -> Bool { canonical(raw) != nil }
}
