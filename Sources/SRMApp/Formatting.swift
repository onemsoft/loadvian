import Foundation
import SRMCore

/// Locale-aware formatting for the selected app language (decimal separators, units, dates).
@MainActor
enum Fmt {
    static let dash = "—"

    static func bytes(_ v: UInt64?) -> String {
        guard let v else { return dash }
        return Int64(clamping: v).formatted(.byteCount(style: .memory, spellsOutZero: false).locale(Loc.locale))
    }

    static func bytes(_ v: Int64?) -> String {
        guard let v else { return dash }
        return v.formatted(.byteCount(style: .file, spellsOutZero: false).locale(Loc.locale))
    }

    static func diskBytes(_ v: UInt64?) -> String {
        guard let v else { return dash }
        return Int64(clamping: v).formatted(.byteCount(style: .file, spellsOutZero: false).locale(Loc.locale))
    }

    static func rate(_ bytesPerSecond: Double?) -> String {
        guard let b = bytesPerSecond, b.isFinite else { return dash }
        return L("unit.perSecond", Int64(b.rounded()).formatted(.byteCount(style: .memory, spellsOutZero: false).locale(Loc.locale)))
    }

    static func percent(_ v: Double?, digits: Int = 0) -> String {
        guard let v, v.isFinite else { return dash }
        return (v / 100).formatted(.percent.precision(.fractionLength(digits)).locale(Loc.locale))
    }

    static func number(_ v: Double?, digits: Int = 2) -> String {
        guard let v, v.isFinite else { return dash }
        return v.formatted(.number.precision(.fractionLength(digits)).locale(Loc.locale))
    }

    static func count(_ v: Int?) -> String {
        guard let v else { return dash }
        return v.formatted(.number.locale(Loc.locale))
    }

    static func duration(seconds: Double?) -> String {
        guard let s = seconds, s.isFinite, s >= 0 else { return dash }
        let d = Duration.seconds(Int64(s.rounded()))
        return d.formatted(.units(allowed: [.days, .hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2)
            .locale(Loc.locale))
    }

    static func milliseconds(_ ms: Int64?) -> String {
        guard let ms else { return dash }
        return duration(seconds: Double(ms) / 1000)
    }

    static func time(_ d: Date?) -> String {
        guard let d else { return dash }
        return d.formatted(Date.FormatStyle(date: .omitted, time: .standard).locale(Loc.locale))
    }

    static func dateTime(_ d: Date?) -> String {
        guard let d else { return dash }
        return d.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(Loc.locale))
    }

    static func relative(_ d: Date?, now: Date = Date()) -> String {
        guard let d else { return dash }
        return d.formatted(Date.RelativeFormatStyle(presentation: .named, unitsStyle: .abbreviated).locale(Loc.locale))
    }

    static func measured<T>(_ m: Measured<T>?, _ render: (T) -> String) -> String {
        guard let m, m.isValid, let v = m.value else { return dash }
        return render(v)
    }
}
