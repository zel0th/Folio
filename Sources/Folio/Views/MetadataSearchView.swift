import SwiftUI
import FolioCore
import FolioMetadata

struct MetadataSearchView: View {
    @ObservedObject private var preferences = AppPreferences.shared
    @ObservedObject var editor: BookEditor
    @Environment(\.dismiss) private var dismiss
    @FolioState private var query = ""
    @FolioState private var source = MetadataSource.litres
    @FolioState private var results: [MetadataCandidate] = []
    @FolioState private var selectedID: String?
    @FolioState private var isSearching = false
    @FolioState private var isApplying = false
    @FolioState private var error: String?
    @FolioState private var searched = false
    @FolioState private var includeCover = true
    @FolioState private var searchTask: Task<Void, Never>?

    private var selected: MetadataCandidate? { results.first { $0.id == selectedID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text(L("Найти сведения о книге")).font(.title2.weight(.semibold))
                    Text(L("Проверьте издание и выберите, какие сведения перенести."))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.secondary) }
                    .buttonStyle(.plain).help(L("Закрыть"))
            }
            HStack(spacing: 10) {
                Picker(L("Источник"), selection: $source) {
                    ForEach(MetadataSource.allCases) { item in Text(L(item.title)).tag(item) }
                }.labelsHidden().frame(width: 140)
                TextField(L("Название, автор, ISBN или ссылка на книгу"), text: $query)
                    .textFieldStyle(.roundedBorder).onSubmit(search)
                Button(action: search) {
                    if isSearching { ProgressView().controlSize(.small).frame(minWidth: 60) }
                    else { Text(L("Найти")).frame(minWidth: 60) }
                }.buttonStyle(.borderedProminent).disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSearching)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.red)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            HSplitView {
                Group {
                    if results.isEmpty {
                        ContentUnavailableView(searched ? L("Ничего не найдено") : L("Уточните издание"), systemImage: searched ? "magnifyingglass" : "text.book.closed", description: Text(searched ? L("Попробуйте другого поставщика, ISBN или прямую ссылку на страницу книги.") : L("Поиск отправляет поставщику только введённый запрос.")))
                    } else {
                        List(results, selection: $selectedID) { candidate in
                            HStack(alignment: .top, spacing: 12) {
                                remoteCover(candidate.coverURL).frame(width: 40, height: 58)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(candidate.metadata.title).fontWeight(.medium).lineLimit(3)
                                    Text(candidate.metadata.authors.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                    Text([candidate.metadata.publicationYear, candidate.metadata.publisher].filter { !$0.isEmpty }.joined(separator: " · "))
                                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }.padding(.vertical, 8).tag(candidate.id)
                        }.listStyle(.inset)
                    }
                }.frame(minWidth: 300, idealWidth: 340)
                Group {
                    if let selected {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 14) {
                                remoteCover(selected.coverURL).frame(width: 100, height: 145).frame(maxWidth: .infinity)
                                Text(selected.metadata.title).font(.title3.weight(.semibold))
                                Text(selected.metadata.authors.joined(separator: ", ")).foregroundStyle(.secondary)
                                candidateField(L("Год"), selected.metadata.publicationYear)
                                candidateField(L("Издатель"), selected.metadata.publisher)
                                candidateField(L("Язык"), selected.metadata.language)
                                candidateField("ISBN / ID", selected.metadata.identifier)
                                if !selected.metadata.series.isEmpty { candidateField(L("Цикл"), selected.metadata.series) }
                                if !selected.metadata.description.isEmpty {
                                    Text(selected.metadata.description).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                                if let url = selected.sourceURL { Link(LFormat("Открыть в %@", selected.source), destination: url).font(.caption) }
                            }.padding(18)
                        }
                    } else {
                        ContentUnavailableView(L("Выберите результат"), systemImage: "book", description: Text(L("Перед применением можно проверить сведения и обложку.")))
                    }
                }.frame(minWidth: 300, idealWidth: 340)
            }
            .frame(minHeight: 350)
            Divider()
            HStack {
                Toggle(L("Загрузить обложку"), isOn: $includeCover).disabled(selected?.coverURL == nil)
                Spacer()
                Button(L("Отмена")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isApplying ? L("Загрузка…") : L("Применить сведения")) { applySelected() }
                    .buttonStyle(.borderedProminent)
                    .disabled(selected == nil || isApplying || isSearching)
                    .keyboardShortcut(.defaultAction)
            }
            Text(L("Пустые поля источника не заменяют ваши данные. Проверьте цикл: он должен объединять произведения, а не издания."))
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(24).frame(minWidth: 760, idealWidth: 820, minHeight: 600, idealHeight: 690)
        .environment(\.locale, preferences.locale)
        .onAppear {
            query = [editor.metadata.authors.first ?? "", editor.metadata.title].filter { !$0.isEmpty }.joined(separator: " ")
        }
        .onDisappear { searchTask?.cancel() }
    }

    @ViewBuilder private func candidateField(_ name: String, _ value: String) -> some View {
        if !value.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(L(name)).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.callout).textSelection(.enabled)
            }
        }
    }

    private func remoteCover(_ url: URL?) -> some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image.resizable().scaledToFit()
            } else {
                RoundedRectangle(cornerRadius: 4).fill(.quaternary)
                    .overlay { Image(systemName: "book.closed").foregroundStyle(.secondary) }
            }
        }
    }

    private func search() {
        searchTask?.cancel()
        error = nil
        isSearching = true
        results = []
        selectedID = nil
        let requestedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let requestedSource = source
        searchTask = Task { @MainActor in
            do {
                let service = MetadataService()
                let found: [MetadataCandidate]
                if let url = URL(string: requestedQuery), ["https", "http"].contains(url.scheme?.lowercased() ?? "") {
                    found = [try await service.fetchPage(url: url)]
                } else {
                    found = try await service.search(query: requestedQuery, source: requestedSource)
                }
                guard !Task.isCancelled else { return }
                results = found
                selectedID = found.first?.id
                searched = true
            } catch {
                guard !Task.isCancelled else { return }
                self.error = L(error.localizedDescription)
                searched = true
            }
            isSearching = false
        }
    }

    private func applySelected() {
        guard let candidate = selected else { return }
        isApplying = true
        error = nil
        searchTask = Task { @MainActor in
            do {
                var cover: Data?
                if includeCover, let url = candidate.coverURL {
                    cover = try await MetadataService().downloadCover(url: url)
                }
                guard !Task.isCancelled else { return }
                editor.apply(candidate)
                if let cover { editor.setCover(cover) }
                isApplying = false
                dismiss()
            } catch {
                guard !Task.isCancelled else { return }
                self.error = LFormat("Не удалось загрузить обложку: %@. Можно отключить загрузку обложки и применить только сведения.", L(error.localizedDescription))
                isApplying = false
            }
        }
    }
}
