import Foundation
import SRMAppCore

/// Runtime localization (D-045). The String Catalog (`Resources/Localizable.xcstrings`) is compiled
/// into `en.lproj` / `tr.lproj`; the selected language's table is looked up explicitly so the user can
/// override the system language without restarting. Missing keys fall back to English, then to the key.
@MainActor
enum Loc {
    private(set) static var code = "en"
    private(set) static var locale = Locale(identifier: "en")
    private static var bundle: Bundle?
    private static var fallback: Bundle?

    static func apply(_ language: AppLanguage) {
        code = language.resolved()
        locale = Locale(identifier: code == "tr" ? "tr_TR" : "en_US")
        bundle = lproj(code)
        fallback = lproj("en")
        found = [:]
    }

    private static func lproj(_ code: String) -> Bundle? {
        Bundle.module.path(forResource: code, ofType: "lproj").flatMap(Bundle.init(path:))
    }

    static func has(_ key: String) -> Bool { string(key) != key }

    /// Texts already looked up in this language: the overview asks for about a hundred at every refresh.
    private static var found: [String: String] = [:]

    static func string(_ key: String) -> String {
        if let v = found[key] { return v }
        let v = lookUp(key)
        found[key] = v
        return v
    }

    private static func lookUp(_ key: String) -> String {
        let missing = "\u{1}"
        if let v = bundle?.localizedString(forKey: key, value: missing, table: nil), v != missing { return v }
        if let v = fallback?.localizedString(forKey: key, value: missing, table: nil), v != missing { return v }
        return key
    }
}

/// Localized string for `key`. Format arguments use `%@` placeholders in the catalog.
@MainActor
func L(_ key: String) -> String { Loc.string(key) }

@MainActor
func L(_ key: String, _ args: String...) -> String {
    String(format: Loc.string(key), locale: Loc.locale, arguments: args.map { $0 as CVarArg })
}
