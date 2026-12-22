import SwiftUI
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
    @State private var groups: [DuplicateGroup] = []
    @State private var worker: Task<[DuplicateGroup], Error>?
    @State private var report: String?
    @State private var isScanning = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("Поиск дубликатов")).font(.title2.weight(.semibold))
            Text(L("Точные копии имеют одинаковый размер и SHA-256. Совпадение названия и авторов лишь указывает на возможные дубликаты. Файлы не удаляются."))
                .foregroundStyle(.secondary)
            if isScanning {
                Spacer()
                ProgressView(L("Проверка файлов…")).frame(maxWidth: .infinity)
                Spacer()
            } else if let report {
                ScrollView { Text(report).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
            } else if groups.isEmpty {
                ContentUnavailableView(L("Дубликаты не найдены"), systemImage: "checkmark.circle")
            } else {
                List {
                    ForEach(groups) { group in
                        Section(L(group.kind == .exact ? "Точные копии" : "Возможные дубликаты")) {
                            ForEach(group.books) { book in
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(book.metadata.title).font(.headline)
                                        Text(book.id.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                    }
                                    Spacer()
                                    Text(ByteCountFormatter.string(fromByteCount: book.fileSize, countStyle: .file))
                                        .font(.caption).foregroundStyle(.secondary)
                                    Button(L("Показать в Finder")) { reveal(book) }
                                }.padding(.vertical, 3)
                            }
                        }
                    }
                }.listStyle(.inset)
            }
            HStack {
                Spacer()
                Button(L(isScanning ? "Отмена" : "Готово")) { worker?.cancel(); onClose() }.keyboardShortcut(.cancelAction)
            }
        }.padding(22).frame(width: 750, height: 520)
            .task {
                let worker = Task.detached(priority: .utility) { try LibraryMaintenance.duplicateGroups(books) }
                self.worker = worker
                do { groups = try await worker.value }
                catch is CancellationError { }
                catch { report = L(error.localizedDescription) }
                isScanning = false
                self.worker = nil
            }
            .onDisappear { worker?.cancel() }
    }
}
