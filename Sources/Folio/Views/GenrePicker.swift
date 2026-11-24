import SwiftUI

/// A searchable multi-select menu. Existing EPUB subjects remain available even
/// when they are not part of the suggested list.
struct GenrePicker: View {
    @ObservedObject private var preferences = AppPreferences.shared
    @Binding var selection: [String]
    @FolioState private var isPresented = false
    @FolioState private var query = ""

    private static let suggestions = [
        "Фантастика", "Научная фантастика", "Космическая фантастика", "Киберпанк", "Антиутопия",
        "Постапокалипсис", "Альтернативная история", "Фэнтези", "Эпическое фэнтези", "Городское фэнтези",
        "Мистика", "Ужасы", "Детектив", "Исторический детектив", "Триллер", "Приключения",
        "Историческая проза", "Современная проза", "Классическая литература", "Русская классика",
        "Зарубежная классика", "Роман", "Рассказы", "Поэзия", "Драматургия", "Юмор",
        "Детская литература", "Подростковая литература", "Биографии и мемуары", "Публицистика",
        "История", "Философия", "Психология", "Социология", "Научно-популярная литература",
        "Естественные науки", "Математика", "Физика", "Техника", "Программирование",
        "Искусство", "Музыка", "Религия", "Путешествия", "Бизнес", "Образование"
    ]

    private var choices: [String] {
        // Keep the original stored value as identity, while searching both the
        // original label and its UI translation without case/diacritic sensitivity.
        var unique: [String] = []
        for genre in selection where !unique.contains(genre) { unique.append(genre) }
        for genre in Self.suggestions where !unique.contains(where: { $0.compare(genre, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) {
            unique.append(genre)
        }
        return unique.filter { query.isEmpty || $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil || L($0).range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
            .sorted { L($0).localizedStandardCompare(L($1)) == .orderedAscending }
    }

    private var custom: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canAddCustom: Bool {
        !custom.isEmpty && !(selection + Self.suggestions).contains { $0.compare(custom, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame || L($0).compare(custom, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                query = ""
                isPresented = true
            } label: {
                HStack {
                    Text(selection.isEmpty ? L("Выбрать жанры…") : selection.map { L($0) }.joined(separator: ", "))
                        .lineLimit(3).multilineTextAlignment(.leading)
                    Spacer(minLength: 12)
                    Image(systemName: "chevron.down").font(.caption)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .popover(isPresented: $isPresented, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField(L("Поиск жанра"), text: $query)
                            .textFieldStyle(.plain)
                            .onSubmit { if canAddCustom { addCustom() } }
                    }.padding(12)
                    Divider()
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(choices, id: \.self) { genre in
                                Button { toggle(genre) } label: {
                                    HStack {
                                        Text(L(genre)).foregroundStyle(.primary)
                                        Spacer()
                                        if contains(genre) { Image(systemName: "checkmark").foregroundStyle(.tint) }
                                    }.padding(.horizontal, 10).padding(.vertical, 7).contentShape(.rect)
                                }.buttonStyle(.plain)
                            }
                            if canAddCustom {
                                Button(action: addCustom) {
                                    Label(LFormat("Добавить «%@»", custom), systemImage: "plus")
                                        .padding(.horizontal, 10).padding(.vertical, 8)
                                }.buttonStyle(.plain)
                            }
                            if choices.isEmpty && !canAddCustom {
                                Text(L("Ничего не найдено")).foregroundStyle(.secondary).padding()
                            }
                        }.padding(6)
                    }.frame(maxHeight: 300)
                    Divider()
                    HStack {
                        Text(LFormat("Выбрано: %d", selection.count)).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button(L("Готово")) { isPresented = false }.keyboardShortcut(.defaultAction)
                    }.padding(10)
                }.frame(width: 340)
            }
            if !selection.isEmpty {
                ForEach(Array(Set(selection)).sorted(), id: \.self) { genre in
                    HStack {
                        Text(L(genre)).font(.caption)
                        Button { selection.removeAll { $0 == genre } } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.borderless).foregroundStyle(.secondary)
                            .accessibilityLabel(LFormat("Удалить жанр %@", L(genre)))
                    }
                }
            }
        }
    }

    private func contains(_ genre: String) -> Bool { selection.contains { $0.compare(genre, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame } }
    private func toggle(_ genre: String) {
        if contains(genre) { selection.removeAll { $0.compare(genre, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame } }
        else { selection.append(genre) }
    }
    private func addCustom() {
        guard canAddCustom else { return }
        selection.append(custom)
        query = ""
    }
}
