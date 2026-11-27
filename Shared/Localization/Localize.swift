import Foundation

/// A sentence shown to the person, in the app's language. The English text
/// is the key; the translations are in `Localizable.strings` beside this file.
func L(_ value: String.LocalizationValue) -> String {
    String(localized: value)
}

/// The same for text only known while the app runs, such as a saved mode's
/// name or a language name. Text with no translation comes back unchanged.
func LK(_ key: String) -> String {
    String(localized: String.LocalizationValue(key))
}

/// The languages the apps are translated into, and what each calls itself.
enum AppLanguage {
    static let all: [(code: String, name: String)] = [
        ("en", "English"), ("ar", "العربية"), ("fr", "Français"), ("es", "Español"), ("de", "Deutsch"),
    ]

    /// The language the app is showing right now.
    static var current: String {
        Bundle.main.preferredLocalizations.first.map { String($0.prefix(2)) } ?? "en"
    }

    /// The reply language to start with: the app's own, so an Arabic interface answers in Arabic.
    static var defaultReplyLanguage: String {
        ["en": "English", "ar": "Arabic", "fr": "French", "es": "Spanish", "de": "German"][current] ?? "English"
    }
}
