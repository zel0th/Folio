import SwiftUI

struct FolioSettings: View {
    @ObservedObject private var preferences = AppPreferences.shared
    @AppStorage("googleBooksAPIKey") private var googleKey = ""

    var body: some View {
        Form {
            Section(L("Интерфейс")) {
                Picker(L("Язык приложения"), selection: $preferences.language) {
                    Text(L("Автоматически")).tag("auto")
                    Text("Русский").tag("ru")
                    Text("English").tag("en")
                    Text("Deutsch").tag("de")
                    Text("Français").tag("fr")
                    Text("Español").tag("es")
                }
                Picker(L("Оформление"), selection: $preferences.appearance) {
                    Text(L("Как в системе")).tag("auto")
                    Text(L("Светлое")).tag("light")
                    Text(L("Тёмное")).tag("dark")
                }
            }
            Section(L("Чтение")) {
                Picker(L("Режим чтения"), selection: $preferences.readerLayout) {
                    Text(L("Страницы")).tag("paged")
                    Text(L("По главам")).tag("chapters")
                    Text(L("Сплошное полотно")).tag("continuous")
                }
                Text(L("Перелистывайте страницы стрелками, клавишей пробела или горизонтальным жестом на трекпаде. Размер страниц подстраивается под окно и шрифт."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(L("Редактор кода")) {
                Picker(L("Тема подсветки"), selection: $preferences.syntaxTheme) {
                    Text(L("Как в приложении")).tag("auto")
                    Text("Xcode · " + L("Светлая")).tag("xcodeLight")
                    Text("Xcode · " + L("Тёмная")).tag("xcodeDark")
                    Text("Solarized · " + L("Светлая")).tag("solarizedLight")
                    Text("Solarized · " + L("Тёмная")).tag("solarizedDark")
                }
            }
            Section(L("Обновления")) {
                Link(L("Открыть выпуски…"), destination: URL(string: "https://github.com/zel0th/Folio/releases")!)
                Text(L("Проверяйте выпуски вручную; Folio не загружает и не устанавливает обновления автоматически."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(L("Источники метаданных")) {
                SecureField(L("Ключ Google Books API"), text: $googleKey)
                Text(L("Для Open Library и открытых страниц ЛитРес ключ не нужен."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding(16)
        .frame(width: 560, height: 560)
        .environment(\.locale, preferences.locale)
        .preferredColorScheme(preferences.colorScheme)
    }
}
