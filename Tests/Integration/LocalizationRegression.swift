import Foundation

@main struct FolioLocalizationSmoke {
    @MainActor static func main() throws {
        precondition(FolioLocalization.resolvedLanguage(selection: "auto", preferred: ["ru-FI", "en"]) == "ru")
        precondition(FolioLocalization.resolvedLanguage(selection: "auto", preferred: ["fi-FI", "de-DE"]) == "de")
        precondition(FolioLocalization.resolvedLanguage(selection: "auto", preferred: ["fi-FI"]) == "en")
        precondition(FolioLocalization.resolvedLanguage(selection: "fr", preferred: ["ru-RU"]) == "fr")
        precondition(FolioLocalization.resolvedLanguage(selection: "broken", preferred: ["ru-RU"]) == "en")
        for language in ["en", "de", "fr", "es"] {
            precondition(FolioLocalization.string("Библиотека", language: language) != "Библиотека")
            let show = FolioLocalization.string("Показать сведения о книге", language: language)
            let hide = FolioLocalization.string("Скрыть сведения о книге", language: language)
            precondition(show != hide && hide != "Скрыть сведения о книге")
            let styles = ["Обложки", "Дерево книг", "Дерево с обложками"].map { FolioLocalization.string($0, language: language) }
            precondition(Set(styles).count == 3 && !styles.contains("Дерево книг") && !styles.contains("Дерево с обложками"))
            precondition(FolioLocalization.string("My original book title", language: language) == "My original book title")
            let issue = FolioLocalization.string("Отсутствует ресурс: OPS/Текст.xhtml", language: language)
            precondition(issue.contains("OPS/Текст.xhtml") && !issue.contains("Отсутствует"))
            let http = FolioLocalization.string("Сайт вернул ошибку HTTP 403. Попробуйте другой источник или повторите позже.", language: language)
            precondition(http.contains("403") && !http.contains("Сайт"))
        }
        let placeholderPattern = try NSRegularExpression(pattern: "%[@df]")
        func placeholders(_ value: String) -> [String] {
            placeholderPattern.matches(in: value, range: NSRange(value.startIndex..., in: value)).compactMap { Range($0.range, in: value).map { String(value[$0]) } }
        }
        for (key, values) in FolioLocalization.catalog {
            precondition(values.count == 4)
            for value in values { precondition(!value.isEmpty && placeholders(key) == placeholders(value), "Translation format mismatch: \(key)") }
        }
        let suite = "Folio-Localization-Test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = AppPreferences(defaults: defaults)
        precondition(preferences.language == "auto" && preferences.appearance == "auto" && preferences.syntaxTheme == "auto")
        preferences.language = "de"
        preferences.appearance = "dark"
        preferences.syntaxTheme = "solarizedLight"
        precondition(defaults.string(forKey: "folio.language") == "de" && preferences.locale.identifier == "de")
        let restored = AppPreferences(defaults: defaults)
        precondition(restored.language == "de" && restored.appearance == "dark" && restored.syntaxTheme == "solarizedLight")
        print("PASS: auto language resolution, 4 translated languages, \(FolioLocalization.catalog.count) catalog entries, format parity, dynamic errors and persisted appearance/syntax preferences")
    }
}
