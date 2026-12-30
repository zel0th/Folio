import SwiftUI
import AppKit
import Foundation
import FolioCore

struct BatchMetadataView: View {
    @ObservedObject var store: LibraryStore
    let books: [BookItem]
    let onClose: () -> Void
    @State private var selection = Set<URL>()
    @State private var changes: [BatchMetadataField: String] = [:]
    @State private var plan: BatchMetadataPlan?
    @State private var isWorking = false
    @State private var report: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("Пакетное изменение метаданных")).font(.title2.weight(.semibold))
            if let report {
                ScrollView { Text(report).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
                HStack { Spacer(); Button(L("Готово"), action: onClose).keyboardShortcut(.defaultAction) }
            } else if let plan {
                Text(L("Проверьте изменения и имена файлов. Оригиналы будут сохранены в резервных копиях."))
                    .foregroundStyle(.secondary)
                List(plan.items) { item in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.before.title).font(.headline)
                        ForEach(plan.fields) { field in
                            Text("\(L(field.title)): \(field.value(item.before)) → \(field.value(item.after))").font(.caption)
                                .textSelection(.enabled)
                        }
                        if item.before.seriesIndex != item.after.seriesIndex {
                            Text("\(L("Номер в цикле")): \(item.before.seriesIndex) → \(item.after.seriesIndex)").font(.caption)
                        }
                        Text(item.source.lastPathComponent + " → " + item.target.lastPathComponent)
                            .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }.padding(.vertical, 4)
                }.listStyle(.inset)
                HStack {
                    Text(LFormat("Будет изменено книг: %d", plan.items.count)).foregroundStyle(.secondary)
                    Spacer()
                    Button(L("Назад")) { self.plan = nil }.disabled(isWorking)
                    Button(L("Применить изменения")) {
                        isWorking = true
                        Task {
                            report = await store.applyBatch(plan)
                            isWorking = false
                        }
                    }.buttonStyle(.borderedProminent).disabled(isWorking || plan.items.isEmpty)
                }
            } else {
                Text(L("Отметьте книги и только те поля, которые требуется изменить. Пустое выбранное поле очищается (язык становится неопределённым)."))
                    .foregroundStyle(.secondary)
                HStack {
                    Button(L("Выбрать все")) { selection = Set(books.map(\.id)) }
                    Button(L("Снять выбор")) { selection = [] }
                    Spacer()
                    Text(LFormat("Выбрано книг: %d", selection.count)).foregroundStyle(.secondary)
                }.disabled(isWorking)
                HSplitView {
                    List(books) { book in
                        Toggle(isOn: Binding(get: { selection.contains(book.id) }, set: { value in
                            if value { selection.insert(book.id) } else { selection.remove(book.id) }
                        })) {
                            VStack(alignment: .leading) {
                                Text(book.metadata.title).lineLimit(2)
                                Text(book.id.lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }.frame(minWidth: 250).disabled(isWorking)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(BatchMetadataField.allCases) { field in
                                Toggle(L(field.title), isOn: Binding(get: { changes[field] != nil }, set: { enabled in
                                    if enabled { changes[field] = "" } else { changes[field] = nil }
                                }))
                                if changes[field] != nil {
                                    TextField(L(field.title), text: Binding(get: { changes[field] ?? "" }, set: { changes[field] = $0 }))
                                        .textFieldStyle(.roundedBorder)
                                }
                            }
                            Text(L("Авторы и жанры разделяются точкой с запятой. При изменении цикла его номер сбрасывается."))
                                .font(.caption).foregroundStyle(.secondary)
                        }.padding(12)
                    }.frame(minWidth: 230).disabled(isWorking)
                }
                HStack {
                    Spacer()
                    Button(L("Отмена"), action: onClose).keyboardShortcut(.cancelAction).disabled(isWorking)
                    Button(L("Предпросмотр изменений")) {
                        let chosen = books.filter { selection.contains($0.id) }
                        let edits = changes
                        isWorking = true
                        Task {
                            do {
                                plan = try await Task.detached(priority: .utility) {
                                    try LibraryMaintenance.preview(chosen, changes: edits)
                                }.value
                            } catch { report = L(error.localizedDescription) }
                            isWorking = false
                        }
                    }.buttonStyle(.borderedProminent)
                        .disabled(selection.isEmpty || changes.isEmpty || isWorking)
                }
            }
            if isWorking { ProgressView().controlSize(.small) }
        }.padding(22).frame(width: 730, height: 560)
            .interactiveDismissDisabled(isWorking)
    }
}

struct DuplicateBooksView: View {
    let books: [BookItem]
    let reveal: (BookItem) -> Void
    let onClose: () -> Void
    @StateObject private var model: DuplicateReviewModel
    let catalogGeneration: Int
    let catalogStillCurrent: (Int) -> Bool

    @MainActor
    init(books: [BookItem], reveal: @escaping (BookItem) -> Void,
         onClose: @escaping () -> Void, model: DuplicateReviewModel? = nil,
         catalogGeneration: Int = 0, catalogStillCurrent: @escaping (Int) -> Bool = { _ in true }) {
        self.books = books
        self.reveal = reveal
        self.onClose = onClose
        self.catalogGeneration = catalogGeneration
        self.catalogStillCurrent = catalogStillCurrent
        _model = StateObject(wrappedValue: model ?? DuplicateReviewModel())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Поиск дубликатов")).font(.title2.weight(.semibold))
            Text(L("Точные копии имеют одинаковый размер и SHA-256. Совпадение названия и авторов лишь указывает на возможные дубликаты. Файлы не удаляются."))
                .foregroundStyle(.secondary)
            if model.isScanning, let progress = model.progress {
                ProgressView(value: Double(progress.completed), total: Double(max(1, progress.total))) {
                    Text(phaseTitle(progress.phase))
                } currentValueLabel: {
                    Text(LFormat("Проверено %d из %d", progress.completed, progress.total))
                }
                .accessibilityIdentifier("duplicate-scan-progress")
            }
            if let report = model.report {
                Text(report).foregroundStyle(.secondary).font(.callout).lineLimit(4)
                    .help(report)
            }
            if let result = model.result {
                let current = model.isCurrent && model.catalogGeneration == catalogGeneration &&
                    catalogStillCurrent(model.catalogGeneration)
                if !current {
                    Label(L("Показан результат предыдущей завершённой проверки."), systemImage: "clock")
                        .font(.caption).foregroundStyle(.secondary)
                }
                DuplicateReviewResults(result: result, pageIndex: model.pageIndex,
                    showPage: model.showPage, reveal: reveal, allowActions: current,
                    canAct: {
                        guard model.isCurrent, catalogStillCurrent(model.catalogGeneration) else {
                            model.invalidateCatalog()
                            return false
                        }
                        return true
                    })
            } else {
                Spacer(minLength: 0)
                if !model.isScanning && model.report == nil {
                    Text(L("Проверка файлов…")).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            HStack {
                if model.isScanning {
                    Button(L("Отменить")) { model.cancel() }
                        .accessibilityIdentifier("duplicate-scan-cancel")
                } else {
                    Button(L("Повторить поиск")) { model.start(books: books, catalogGeneration: catalogGeneration) }
                        .disabled(!catalogStillCurrent(catalogGeneration))
                        .accessibilityIdentifier("duplicate-scan-retry")
                }
                Spacer()
                Button(L("Закрыть")) { model.stop(); onClose() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("duplicate-scan-close")
            }
        }.padding(22).frame(width: 790, height: 580)
            .onAppear {
                if catalogStillCurrent(catalogGeneration) {
                    model.startIfNeeded(books: books, catalogGeneration: catalogGeneration)
                } else {
                    model.invalidateCatalog()
                }
            }
            .onChange(of: catalogGeneration) { _, _ in model.invalidateCatalog() }
            .onDisappear { model.stop() }
    }

    private func phaseTitle(_ phase: DuplicateScanProgress.Phase) -> String {
        switch phase {
        case .validating: return L("Проверка файлов…")
        case .hashing: return L("Сравнение контрольных сумм…")
        case .metadata: return L("Сравнение названий и авторов…")
        case .grouping: return L("Подготовка групп…")
        }
    }
}

/// A bounded flat scroll view. A nested List/Section over an entire library
/// builds a large accessibility preference graph in SwiftUI on macOS.
struct DuplicateReviewResults: View {
    let result: DuplicateReviewIndex
    let pageIndex: Int
    let showPage: (Int) -> Void
    let reveal: (BookItem) -> Void
    var allowActions = true
    var canAct: () -> Bool = { true }

    var body: some View {
        if result.totalRows == 0 {
            // A completed empty report needs only one static accessible status.
            // Avoid ContentUnavailableView's additional preference/layout tree
            // inside the already-presented maintenance sheet.
            VStack(spacing: 10) {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(L("Дубликаты не найдены"))
                    .font(.title3.weight(.semibold))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("duplicate-review-empty")
        } else {
            let page = result.page(pageIndex)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(LFormat("Групп: %d · Записей: %d", result.groups.count, result.totalRows))
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 8)
                    Button { showPage(page.index - 1) } label: {
                        Image(systemName: "chevron.left")
                    }.help(L("Предыдущая страница"))
                        .accessibilityLabel(L("Предыдущая страница"))
                        .disabled(page.index == 0)
                    Text(LFormat("Страница %d из %d", page.index + 1, result.pageCount))
                        .monospacedDigit().font(.caption)
                    Button { showPage(page.index + 1) } label: {
                        Image(systemName: "chevron.right")
                    }.help(L("Следующая страница"))
                        .accessibilityLabel(L("Следующая страница"))
                        .disabled(page.index + 1 == result.pageCount)
                }
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(page.rows) { row in
                            switch row.content {
                            case .heading(let kind, let count):
                                HStack {
                                    Text(L(kind == .exact ? "Точные копии" : "Возможные дубликаты"))
                                        .font(.subheadline.weight(.semibold))
                                    Spacer()
                                    Text(LFormat("Книг в группе: %d", count)).font(.caption)
                                }
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 8)
                                .accessibilityAddTraits(.isHeader)
                            case .book(let book):
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(book.metadata.title).font(.callout.weight(.medium)).lineLimit(1)
                                        // Full path remains available as a tooltip and
                                        // explicit Copy Path action, without per-row
                                        // text-selection accessibility subtrees.
                                        Text(book.id.path).font(.caption).foregroundStyle(.secondary)
                                            .lineLimit(1).truncationMode(.middle).help(book.id.path)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                    Text(ByteCountFormatter.string(fromByteCount: book.fileSize, countStyle: .file))
                                        .font(.caption).foregroundStyle(.secondary).fixedSize()
                                    Button(L("Показать в Finder")) {
                                        if canAct() { reveal(book) }
                                    }.disabled(!allowActions)
                                }
                                .padding(.vertical, 5)
                                .contextMenu {
                                    Button(L("Копировать путь")) {
                                        guard canAct() else { return }
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(book.id.path, forType: .string)
                                    }.disabled(!allowActions)
                                }
                                Divider()
                            }
                        }
                    }.padding(.horizontal, 2)
                }
                .id(page.index)
                .accessibilityIdentifier("duplicate-review-page")
            }
        }
    }
}
