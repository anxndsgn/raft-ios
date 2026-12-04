import Foundation

/// UI strings. Keys are the old app's (`compose/shared/.../values/strings.xml`), so its zh-Hans
/// translations carry over; strings the old app did not have use `ios_` keys and pass their English
/// as `fallback` until translations land. `Localizable.xcstrings` is generated from these calls by
/// `scripts/gen-strings.py`.
enum L10n {
    #if DEBUG
    static let previewLocaleIdentifier: String? = {
        guard let lang = ProcessInfo.processInfo.environment["RAFT_PREVIEW_LANG"],
              !lang.isEmpty else { return nil }
        return lang
    }()

    private static let previewBundle: Bundle? = {
        guard let lang = previewLocaleIdentifier,
              let path = Bundle.main.path(forResource: lang, ofType: "lproj") else {
            return nil
        }
        return Bundle(path: path)
    }()

    private static var activeBundle: Bundle { previewBundle ?? .main }
    private static var activeLocale: Locale {
        if let lang = previewLocaleIdentifier { return Locale(identifier: lang) }
        return .current
    }
    #else
    private static var activeBundle: Bundle { .main }
    private static var activeLocale: Locale { .current }
    #endif

    /// The language UI strings are shown in (formatters that spell out values follow it).
    static var locale: Locale { activeLocale }

    /// The localization strings resolve from ("en", "zh-Hans"), for copy whose arguments differ
    /// by language.
    static var languageCode: String {
        #if DEBUG
        if let lang = previewLocaleIdentifier { return lang }
        #endif
        return Bundle.main.preferredLocalizations.first ?? "en"
    }

    static func t(_ key: String, _ fallback: String? = nil) -> String {
        NSLocalizedString(key, tableName: nil, bundle: activeBundle, value: fallback ?? key, comment: "")
    }

    /// "XIN (you)"; the zh-Hans suffix ("（你）") brings its own full-width spacing.
    static func withYouSuffix(_ name: String) -> String {
        let suffix = L10n.t("member_label_you_suffix", "(you)")
        let ascii = suffix.unicodeScalars.first?.isASCII ?? true
        return name + (ascii ? " " : "") + suffix
    }

    /// A format string (`%1$@`, `%1$d`) filled with `args`.
    /// "You: " / "XIN: " before a preview; zh-Hans uses a full-width colon ("你：").
    static func senderPrefix(_ name: String) -> String {
        L10n.f("ios_preview_sender_prefix", "%1$@: ", name)
    }

    static func f(_ key: String, _ fallback: String? = nil, _ args: CVarArg...) -> String {
        String(format: t(key, fallback), locale: activeLocale, arguments: args)
    }
}
