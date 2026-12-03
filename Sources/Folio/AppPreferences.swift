import SwiftUI
import Combine

@MainActor
final class AppPreferences: ObservableObject {
    static let shared = AppPreferences()
    private let defaults: UserDefaults
    @Published var language: String {
        didSet { defaults.set(language, forKey: "folio.language") }
    }
    @Published var appearance: String {
        didSet { defaults.set(appearance, forKey: "folio.appearance") }
    }
    @Published var syntaxTheme: String {
        didSet { defaults.set(syntaxTheme, forKey: "folio.syntaxTheme") }
    }
    @Published var readerLayout: String {
        didSet { defaults.set(readerLayout, forKey: "folio.readerLayout") }
    }
    @Published var readerPageSpread: Bool {
        didSet { defaults.set(readerPageSpread, forKey: "folio.readerPageSpread") }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let savedLanguage = defaults.string(forKey: "folio.language") ?? "auto"
        language = ["auto", "ru", "en", "de", "fr", "es"].contains(savedLanguage) ? savedLanguage : "auto"
        let savedAppearance = defaults.string(forKey: "folio.appearance") ?? "auto"
        appearance = ["auto", "light", "dark"].contains(savedAppearance) ? savedAppearance : "auto"
        let savedTheme = defaults.string(forKey: "folio.syntaxTheme") ?? "auto"
        syntaxTheme = ["auto", "xcodeLight", "xcodeDark", "solarizedLight", "solarizedDark"].contains(savedTheme) ? savedTheme : "auto"
        let savedReaderLayout = defaults.string(forKey: "folio.readerLayout") ?? "paged"
        readerLayout = ["paged", "chapters", "continuous"].contains(savedReaderLayout) ? savedReaderLayout : "paged"
        readerPageSpread = defaults.bool(forKey: "folio.readerPageSpread")
    }

    var locale: Locale { Locale(identifier: FolioLocalization.resolvedLanguage(selection: language)) }
    var colorScheme: ColorScheme? {
        switch appearance {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }
}
