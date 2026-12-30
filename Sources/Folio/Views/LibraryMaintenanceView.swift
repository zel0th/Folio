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

/// Keep the duplicate search sheet's UI in a stable AppKit hierarchy.
/// Repeated scan updates no longer replace SwiftUI accessibility subtrees.
struct DuplicateBooksView: NSViewControllerRepresentable {
    let books:[BookItem]
    let reveal:(BookItem)->Void
    let onClose:()->Void
    let injectedModel:DuplicateReviewModel?
    let catalogGeneration:Int
    let catalogStillCurrent:(Int)->Bool

    @MainActor
    init(books:[BookItem],reveal:@escaping (BookItem)->Void,onClose:@escaping ()->Void,
         model:DuplicateReviewModel?=nil,catalogGeneration:Int=0,
         catalogStillCurrent:@escaping (Int)->Bool={_ in true}) {
        self.books=books;self.reveal=reveal;self.onClose=onClose
        self.injectedModel=model;self.catalogGeneration=catalogGeneration
        self.catalogStillCurrent=catalogStillCurrent
    }
    func makeNSViewController(context:Context)->DuplicateReviewController {
        DuplicateReviewController(books:books,reveal:reveal,onClose:onClose,
            model:injectedModel ?? DuplicateReviewModel(),catalogGeneration:catalogGeneration,
            catalogStillCurrent:catalogStillCurrent)
    }
    func updateNSViewController(_ controller:DuplicateReviewController,context:Context) {
        controller.updateInput(books:books,reveal:reveal,onClose:onClose,
                               generation:catalogGeneration,isCurrent:catalogStillCurrent)
    }
    func sizeThatFits(_ proposal:ProposedViewSize,nsViewController:DuplicateReviewController,context:Context)->CGSize? {
        CGSize(width:790,height:580)
    }
    static func dismantleNSViewController(_ controller:DuplicateReviewController,coordinator:()) {
        controller.endReview()
    }
}
