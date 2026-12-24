import SwiftUI

struct LibraryTextSearchView: View {
    let books: [LibraryTextSearchBook]
    let onClose: () -> Void
    let open: (LibraryTextSearchHit) -> Void
    @StateObject private var model: LibraryTextSearchModel
    @State private var query: String
    @State private var omissionsVisible = false
    @State private var staleResult = false
    @State private var confirmClear = false
    @FocusState private var searchFocused: Bool

    @MainActor
    init(books: [LibraryTextSearchBook], onClose: @escaping () -> Void,
         open: @escaping (LibraryTextSearchHit) -> Void,
         model: LibraryTextSearchModel? = nil, initialQuery: String = "") {
        self.books = books
        self.onClose = onClose
        self.open = open
        _model = StateObject(wrappedValue: model ?? LibraryTextSearchModel())
        _query = State(initialValue: initialQuery)
    }

    private var canStart: Bool {
        !model.isSearching && !model.isClearing && !books.isEmpty &&
        LibraryTextSearchEngine.canSearch(query)
    }

    private func start() {
        staleResult = false
        omissionsVisible = false
        model.start(books: books, query: query)
    }

    private func openHit(_ hit: LibraryTextSearchHit) {
        guard LibraryValidationStamp.read(hit.book.url) == hit.stamp else { staleResult = true; return }
        open(hit)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Поиск по тексту книг")).font(.title2.weight(.semibold))
            Text(L("Поиск по сохранённым главам всех книг библиотеки, без обращения к сети."))
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                TextField(L("Слово или фраза"), text: $query)
                    .focused($searchFocused)
                    .disabled(model.isSearching || model.isClearing)
                    .onSubmit { if canStart { start() } }
                    .accessibilityIdentifier("library-text-query")
                if model.isSearching {
                    Button(L("Отменить")) { model.cancel() }
                } else {
                    Button(L("Найти")) { start() }.disabled(!canStart).buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("library-text-start")
                }
            }
            if LibraryTextSearchEngine.isQueryTooLong(query) {
                Text(L("Запрос слишком длинный.")).font(.caption).foregroundStyle(.orange)
            }
            if model.isSearching {
                ProgressView(value: Double(model.progress), total: Double(max(1, books.count))) {
                    Text(LFormat("Проверено %d из %d", model.progress, books.count))
                }
            }
            if staleResult { Label(L("Файл изменён. Повторите поиск."), systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            if let report = model.report {
                Text(LFormat("Совпадений в главах: %d · Книг проверено: %d", report.matchCount, report.searched))
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("library-text-summary")
                if report.matchCount > report.hits.count {
                    Text(LFormat("Показано первых %d совпадений; уточните запрос.", report.hits.count))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if report.omissionCount > 0 {
                    DisclosureGroup(isExpanded: $omissionsVisible) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(report.omissions) { item in
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.book.title).font(.caption.weight(.medium))
                                        Text(omissionMessage(item.reason)).font(.caption).foregroundStyle(.secondary)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                }
                                if report.omissionCount > report.omissions.count {
                                    Text(LFormat("Показано первых %d сообщений.", report.omissions.count)).font(.caption)
                                }
                            }.padding(.vertical, 4)
                        }.frame(maxHeight: 140)
                    } label: {
                        Label(LFormat("Книг с неполным поиском или ошибками: %d", report.omissionCount),
                              systemImage: "exclamationmark.triangle")
                    }
                    .tint(.orange)
                }
                if report.hits.isEmpty {
                    ContentUnavailableView(L("Совпадений нет"), systemImage: "magnifyingglass", description: Text(L("Измените запрос или проверьте сообщения о неполном поиске.")))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(report.hits) { hit in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(hit.book.title).font(.headline).lineLimit(1)
                                Spacer()
                                Button(L("Открыть главу")) { openHit(hit) }
                                    .accessibilityIdentifier("library-text-open-chapter")
                            }
                            if !hit.book.author.isEmpty { Text(hit.book.author).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                            Text(hit.chapter).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Text(hit.snippet).lineLimit(4).textSelection(.enabled)
                        }.padding(.vertical, 5)
                    }.listStyle(.inset)
                }
            } else {
                ContentUnavailableView(L("Поиск по содержимому"), systemImage: "books.vertical",
                    description: Text(L("Введите слово или фразу. Повторный поиск использует локальный кэш неизменённых книг.")))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            Text(L("Снимки текста хранятся только в локальном кэше. Показаны главы, а не точные позиции на странице."))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(L("Очистить кэш поиска…")) { confirmClear = true }
                    .disabled(model.isSearching || model.isClearing)
                if model.isClearing { ProgressView().controlSize(.small) }
                if model.cacheClearFailed { Text(L("Не удалось очистить кэш.")).font(.caption).foregroundStyle(.red) }
                Spacer()
                Button(L("Закрыть")) { model.cancel(); onClose() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 720, height: 600)
        .onAppear { searchFocused = true }
        .onChange(of: query) { _, _ in staleResult = false; model.resetResults() }
        .onDisappear { model.cancel() }
        .confirmationDialog(L("Очистить кэш поиска?"), isPresented: $confirmClear) {
            Button(L("Очистить"), role: .destructive) { model.clearCache() }
            Button(L("Отмена"), role: .cancel) {}
        } message: { Text(L("Книги и пометки останутся без изменений.")) }
    }

    private func omissionMessage(_ reason: LibraryTextSearchOmission.Reason) -> String {
        switch reason {
        case .missing: return L("Файл книги недоступен.")
        case .changed: return L("Файл изменён. Повторите поиск.")
        case .unreadable: return L("Книгу не удалось прочитать или она превышает предел поиска.")
        case .incomplete(let count): return LFormat("Главы не включены в поиск: %d (формат, размер или ошибка XML).", count)
        }
    }
}
