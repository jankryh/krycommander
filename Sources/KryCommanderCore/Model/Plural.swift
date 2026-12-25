import Foundation

/// Count word form: English one/other, Czech 1 / 2-4 / 5+ (`many` = other).
public enum PluralForm: Sendable {
    case one, few, many
    public static func of(_ n: Int, czech: Bool) -> PluralForm {
        if n == 1 { return .one }
        return czech && n >= 2 && n <= 4 ? .few : .many
    }
}

/// Localization key for a counted noun: `Plural.key("sync.files", 3, locale: cs)` is `sync.files.few`.
public enum Plural {
    public static func key(_ base: String, _ n: Int, locale: Locale) -> String {
        let czech = locale.language.languageCode?.identifier == "cs"
        switch PluralForm.of(n, czech: czech) {
        case .one: return base + ".one"
        case .few: return base + ".few"
        case .many: return base + ".many"
        }
    }
}
