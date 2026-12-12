import Foundation

// Bundle resolves the user's macOS language order and per-app language setting.
// English is the development language; caller text is only a missing-resource fallback.
func L(_ key: String, _ arguments: CVarArg...) -> String {
    let text = Bundle.main.localizedString(forKey: key, value: key, table: nil)
    return arguments.isEmpty ? text : String(format: text, locale: Locale.current, arguments: arguments)
}

// AppleLanguages is stored only in this application's defaults domain.
// Foundation applies it on the next launch, keeping an active cast uninterrupted.
enum AppLanguage {
    static let identifiers = ["system", "en", "zh-Hans", "zh-Hant", "ja", "de", "ko", "fr", "es", "it", "pt", "ru", "tr", "pl"]
    static var titles: [String] { [L("跟随系统"), "English", "简体中文", "繁體中文", "日本語", "Deutsch", "한국어", "Français", "Español", "Italiano", "Português", "Русский", "Türkçe", "Polski"] }
    static var selection: String {
        guard let id = Bundle.main.bundleIdentifier,
              let languages = UserDefaults.standard.persistentDomain(forName: id)?["AppleLanguages"] as? [String],
              let language = languages.first, identifiers.contains(language) else { return "system" }
        return language
    }
    static func select(_ identifier: String) {
        guard identifiers.contains(identifier) else { return }
        if identifier == "system" { UserDefaults.standard.removeObject(forKey: "AppleLanguages") }
        else { UserDefaults.standard.set([identifier], forKey: "AppleLanguages") }
    }
}
