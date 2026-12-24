import SwiftUI
import AppKit
import UniformTypeIdentifiers
import FolioCore

struct ReaderView: View {
    @ObservedObject private var preferences = AppPreferences.shared
    @ObservedObject var editor: BookEditor
    @ObservedObject private var positionFile: ReadingPositionFile
    @State private var selectedText: ReaderSelection?
    @State private var annotationsVisible = false
    @State private var jumpID = UUID()
    @State private var noteDraft: NoteDraft?
    @State private var deletion: ReaderAnnotation?

    init(editor: BookEditor) {
        self.editor = editor
        self._positionFile = ObservedObject(wrappedValue: editor.positionFile)
    }

    private struct NoteDraft: Identifiable {
        let id = UUID()
        let existingID: UUID?
        let selection: ReaderSelection?
        var text: String
    }
    @Environment(\.colorScheme) private var colorScheme
    @FolioState private var chapterTitles: [String: String] = [:]
    @StateObject private var pagination = ReaderPaginationController()

    private var chapters: [EPUBResource] { editor.document.readingOrder }
    private var allDocuments: [EPUBResource] { editor.resources.filter { $0.mediaType.contains("html") } }
    private var selectedIndex: Int? { chapters.firstIndex { $0.id == editor.readerPath } }
    private var isPaged: Bool { preferences.readerLayout == "paged" }
    private var chapterURL: URL? {
        guard let root = editor.previewRootURL, !editor.readerPath.isEmpty else { return nil }
        var components = URLComponents(url: root.appendingPathComponent(editor.readerPath), resolvingAgainstBaseURL: false)
        components?.fragment = editor.readerFragment
        return components?.url
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Button { editor.readerShowsChapters.toggle() } label: { Label(L("Главы"), systemImage: "list.bullet") }
                    .help(L("Показать список глав"))
                Button { if isPaged { pagination.move(-1) } else { move(-1) } } label: { Image(systemName: isPaged && pagination.location.isRightToLeft ? "chevron.right" : "chevron.left") }
                    .disabled(isPaged ? !pagination.location.canGoBack : (selectedIndex == nil || selectedIndex == 0))
                    .help(L(isPaged ? "Предыдущая страница" : "Предыдущая глава"))
                    .accessibilityLabel(L(isPaged ? "Предыдущая страница" : "Предыдущая глава"))
                Button { if isPaged { pagination.move(1) } else { move(1) } } label: { Image(systemName: isPaged && pagination.location.isRightToLeft ? "chevron.left" : "chevron.right") }
                    .disabled(isPaged ? !pagination.location.canGoForward : (selectedIndex == nil || selectedIndex == chapters.count - 1))
                    .help(L(isPaged ? "Следующая страница" : "Следующая глава"))
                    .accessibilityLabel(L(isPaged ? "Следующая страница" : "Следующая глава"))
                if let index = selectedIndex {
                    Text(LFormat("Глава %d из %d", index + 1, chapters.count)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Menu {
                    Button { addBookmark() } label: { Label(L("Добавить закладку"), systemImage: "bookmark") }
                        .disabled(!annotationsEnabled || editor.readerAnchor == nil)
                    Button { addHighlight() } label: { Label(L("Выделить текст"), systemImage: "highlighter") }
                        .disabled(!annotationsEnabled || selectedText == nil)
                    Button {
                        noteDraft = NoteDraft(existingID: nil, selection: selectedText, text: "")
                    } label: { Label(L("Добавить заметку"), systemImage: "note.text") }
                        .disabled(!annotationsEnabled || (selectedText == nil && editor.readerAnchor == nil))
                    Divider()
                    Button { exportAnnotations() } label: { Label(L("Экспортировать пометки в Markdown…"), systemImage: "square.and.arrow.up") }
                        .disabled(!canExportAnnotations)
                        .accessibilityIdentifier("reader-export-markdown")
                } label: { Image(systemName: "bookmark.fill").accessibilityLabel(L("Добавить пометку")) }
                .menuStyle(.borderlessButton).fixedSize()
                .help(L("Добавить пометку"))
                Button { annotationsVisible.toggle() } label: { Image(systemName: "list.bullet.rectangle") }
                    .help(L("Пометки")).accessibilityLabel(L("Пометки"))
                Picker(L("Режим чтения"), selection: $preferences.readerLayout) {
                    Text(L("Страницы")).tag("paged")
                    Text(L("По главам")).tag("chapters")
                    Text(L("Сплошное полотно")).tag("continuous")
                }.labelsHidden().frame(width: 155)
                Image(systemName: "textformat.size.smaller").accessibilityHidden(true)
                Slider(value: $editor.readerFontSize, in: 13...30, step: 1).frame(width: 120).accessibilityLabel(L("Размер шрифта"))
                Image(systemName: "textformat.size.larger").accessibilityHidden(true)
                Text("\(Int(editor.readerFontSize))").font(.caption).monospacedDigit().frame(width: 23)
            }.padding(.horizontal, 18).padding(.vertical, 11)
            Divider()
            HSplitView {
                if editor.readerShowsChapters {
                    List(selection: Binding<String?>(get: { editor.readerPath }, set: { if let value = $0 { select(value) } })) {
                        ForEach(Array(chapters.enumerated()), id: \.element.id) { index, chapter in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text("\(index + 1)").font(.caption).monospacedDigit().foregroundStyle(.secondary).frame(width: 24, alignment: .trailing)
                                Text(chapterTitles[chapter.id] ?? chapter.name).lineLimit(2)
                            }.padding(.vertical, 6).tag(chapter.id)
                        }
                    }.listStyle(.sidebar).frame(minWidth: 170, idealWidth: 230, maxWidth: 340)
                }
                if let url = chapterURL, let root = editor.previewRootURL {
                    if isPaged {
                        EPUBPagedReader(url: url, rootURL: root,
                                        chapterURLs: chapters.map { root.appendingPathComponent($0.id) },
                                        revision: editor.previewRevision,
                                        readerStyle: EPUBReaderStyle(fontSize: editor.readerFontSize, dark: colorScheme == .dark),
                                        spreads: preferences.readerPageSpread,
                                        allowedDocuments: allDocuments.map { root.appendingPathComponent($0.id) },
                                        pagination: pagination,
                                        initialAnchor: editor.readerAnchor,
                                        onAnchor: editor.recordReadingPosition,
                                        annotations: positionFile.annotations, onSelection: { selectedText = $0 },
                                        onNavigate: navigate)
                            .id(jumpID)
                            .frame(minWidth: 330, maxWidth: .infinity, maxHeight: .infinity)
                            .overlay {
                                if let message = pagination.location.error {
                                    ContentUnavailableView(L("Не удалось открыть режим чтения."), systemImage: "book.closed", description: Text(message))
                                } else if pagination.location.isLoading {
                                    ProgressView().padding(16).background(.regularMaterial, in: .rect(cornerRadius: 12))
                                }
                            }
                    } else if preferences.readerLayout == "continuous", chapters.contains(where: { $0.id == editor.readerPath }) {
                        EPUBContinuousReader(url: url, rootURL: root,
                                             chapterURLs: chapters.map { root.appendingPathComponent($0.id) },
                                             revision: editor.previewRevision,
                                             readerStyle: EPUBReaderStyle(fontSize: editor.readerFontSize, dark: colorScheme == .dark),
                                             allowedDocuments: allDocuments.map { root.appendingPathComponent($0.id) },
                                             initialAnchor: editor.readerAnchor,
                                             onAnchor: editor.recordReadingPosition, annotations: positionFile.annotations,
                                             onSelection: { selectedText = $0 }, onNavigate: navigate)
                            .id(jumpID)
                            .frame(minWidth: 330, maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        EPUBPreview(url: url, rootURL: root, revision: editor.previewRevision,
                                readerStyle: EPUBReaderStyle(fontSize: editor.readerFontSize, dark: colorScheme == .dark),
                                allowedDocuments: allDocuments.map { root.appendingPathComponent($0.id) },
                                onNavigate: navigate)
                            .frame(minWidth: 330, maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    ContentUnavailableView(L("В книге нет глав"), systemImage: "book", description: Text(L("Проверьте порядок чтения EPUB.")))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if annotationsVisible { annotationPanel.frame(minWidth: 200, idealWidth: 245, maxWidth: 350) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if isPaged {
                Divider()
                HStack {
                    Text(pageStatus).fixedSize(horizontal: false, vertical: true).layoutPriority(1)
                    Spacer(minLength: 12)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 18) {
                            Text(L("← → · Пробел · Жест трекпада")).foregroundStyle(.secondary).fixedSize()
                            pageLayoutPicker
                        }
                        pageLayoutPicker
                    }
                }.font(.caption).monospacedDigit().padding(.horizontal, 18).padding(.vertical, 9)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            editor.updatePreview()
            if editor.readerPath.isEmpty { editor.readerPath = chapters.first?.id ?? "" }
            updateTitles()
            positionFile.noteRecent()
        }
        .onChange(of: editor.readerPath) { _, _ in selectedText = nil }
        .onChange(of: preferences.readerLayout) { _, _ in selectedText = nil }
        .onChange(of: editor.previewRevision) { _, _ in
            if !allDocuments.contains(where: { $0.id == editor.readerPath }) { editor.readerPath = chapters.first?.id ?? "" }
            selectedText = nil
            updateTitles()
        }
        .sheet(item: $noteDraft) { draft in noteSheet(draft) }
        .confirmationDialog(L("Удалить пометку?"),
            isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }),
            presenting: deletion) { annotation in
            Button(L("Удалить"), role: .destructive) { editor.removeAnnotation(annotation.id); deletion = nil }
            Button(L("Отмена"), role: .cancel) { deletion = nil }
        }
    }

    private var annotationsEnabled: Bool {
        !editor.isDirty && !positionFile.annotationStorageError && preferences.readerLayout != "chapters"
    }

    private var canExportAnnotations: Bool {
        !editor.isDirty && !positionFile.annotationStorageError && !positionFile.annotations.isEmpty
    }

    private func exportAnnotations() {
        guard canExportAnnotations else { return }
        let panel = NSSavePanel()
        panel.title = L("Экспортировать пометки в Markdown…")
        panel.nameFieldStringValue = AnnotationMarkdownExport.suggestedFilename(metadata: editor.metadata)
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.canCreateDirectories = true
        panel.allowsOtherFileTypes = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard canExportAnnotations else { return }
        let markdown = AnnotationMarkdownExport.render(metadata: editor.metadata,
            annotations: positionFile.annotations, chapterTitles: chapterTitles, language: FolioLocalization.currentLanguage)
        do { try AnnotationMarkdownExport.write(markdown, to: url) }
        catch {
            editor.errorMessage = L("Не удалось экспортировать пометки. Выберите новое имя файла Markdown.")
        }
    }

    private func addBookmark() {
        if editor.addAnnotation(kind: .bookmark) { annotationsVisible = true }
    }
    private func addHighlight() {
        guard let selectedText else { return }
        if editor.addAnnotation(kind: .highlight, selection: selectedText) { annotationsVisible = true }
    }

    private func annotationTitle(_ annotation: ReaderAnnotation) -> String {
        switch annotation.kind {
        case .bookmark: return L("Закладка")
        case .highlight: return L("Выделение")
        case .note: return L("Заметка")
        }
    }
    private func annotationIcon(_ annotation: ReaderAnnotation) -> String {
        switch annotation.kind {
        case .bookmark: return "bookmark"
        case .highlight: return "highlighter"
        case .note: return "note.text"
        }
    }

    private var annotationPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("Пометки")).font(.headline)
                Spacer()
                Button { exportAnnotations() } label: { Image(systemName: "square.and.arrow.up") }
                    .help(L("Экспортировать пометки в Markdown…"))
                    .accessibilityLabel(L("Экспортировать пометки в Markdown…"))
                    .disabled(!canExportAnnotations)
                    .buttonStyle(.borderless)
            }.padding(.horizontal, 12)
            if preferences.readerLayout == "chapters" {
                Text(L("Для точных пометок выберите страницы или сплошное полотно."))
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12)
            }
            if positionFile.annotationStorageError {
                Text(L("Не удалось сохранить пометки. Исходные записи сохранены для восстановления."))
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12)
            }
            if editor.isDirty {
                Text(L("Сначала сохраните изменения книги."))
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12)
            }
            if positionFile.annotations.isEmpty {
                ContentUnavailableView(L("Нет пометок"), systemImage: "bookmark", description: Text(L("Создайте закладку или выделите текст.")))
            } else {
                List(positionFile.annotations.sorted { $0.createdAt > $1.createdAt }) { annotation in
                    VStack(alignment: .leading, spacing: 6) {
                        Label(annotationTitle(annotation), systemImage: annotationIcon(annotation)).font(.caption).foregroundStyle(.secondary)
                        Text(chapterTitles[annotation.position.chapter] ?? annotation.position.chapter).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        if !annotation.quote.isEmpty { Text(annotation.quote).lineLimit(4) }
                        if !annotation.note.isEmpty { Text(annotation.note).lineLimit(4) }
                        HStack {
                            Button(L("Перейти")) {
                                guard editor.jumpToAnnotation(annotation) else { return }
                                if preferences.readerLayout == "chapters" { preferences.readerLayout = "paged" }
                                selectedText = nil
                                jumpID = UUID()
                            }
                            if annotation.kind == .note {
                                Button(L("Изменить")) { noteDraft = NoteDraft(existingID: annotation.id, selection: nil, text: annotation.note) }
                            }
                            Spacer()
                            Button { deletion = annotation } label: { Image(systemName: "trash") }
                                .accessibilityLabel(L("Удалить"))
                        }.buttonStyle(.borderless).font(.caption)
                    }.padding(.vertical, 4)
                }.listStyle(.inset)
            }
        }.padding(.vertical, 12)
    }

    private func noteSheet(_ draft: NoteDraft) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L(draft.existingID == nil ? "Добавить заметку" : "Изменить заметку")).font(.title2.weight(.semibold))
            if let quote = draft.selection?.quote { Text(quote).font(.callout).foregroundStyle(.secondary).lineLimit(5) }
            TextEditor(text: Binding(get: { noteDraft?.text ?? "" }, set: { noteDraft?.text = $0 }))
                .font(.body).frame(minHeight: 140).accessibilityLabel(L("Заметка"))
            HStack {
                Text("\(noteDraft?.text.utf16.count ?? 0) / 4096").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(L("Отмена")) { noteDraft = nil }.keyboardShortcut(.cancelAction)
                Button(L("Сохранить")) {
                    guard let current = noteDraft else { return }
                    let success: Bool
                    if let id = current.existingID { success = editor.editAnnotation(id, note: current.text) }
                    else { success = editor.addAnnotation(kind: .note, selection: current.selection, note: current.text) }
                    if success { noteDraft = nil; annotationsVisible = true }
                }.keyboardShortcut(.defaultAction)
                    .disabled((noteDraft?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) || (noteDraft?.text.utf16.count ?? 0) > 4096)
            }
        }.padding(22).frame(width: 450)
    }

    private var pageStatus: String {
        let location = pagination.location
        if location.endPage > location.page {
            return LFormat("Страницы %d–%d из %d в главе", location.page, location.endPage, location.count)
        }
        return LFormat("Страница %d из %d в главе", location.page, location.count)
    }

    private var pageLayoutPicker: some View {
        Picker(L("Страниц в развороте"), selection: $preferences.readerPageSpread) {
            Label(L("Одна страница"), systemImage: "rectangle").tag(false)
            Label(L("Две страницы"), systemImage: "rectangle.split.2x1").tag(true)
        }
        .labelStyle(.iconOnly)
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .frame(width: 90)
        .accessibilityIdentifier("readerPageSpread")
        .help(L("Одна страница или разворот. В узком окне разворот временно заменяется одной страницей."))
    }

    private func select(_ path: String) { editor.readerPath = path; editor.readerFragment = nil }
    private func move(_ offset: Int) {
        guard let index = selectedIndex, chapters.indices.contains(index + offset) else { return }
        select(chapters[index + offset].id)
    }
    private func navigate(_ url: URL) {
        guard let root = editor.previewRootURL,
              let resource = allDocuments.first(where: { ReaderDocumentBuilder.canonicalPath(root.appendingPathComponent($0.id)) == ReaderDocumentBuilder.canonicalPath(url) }) else { return }
        editor.readerPath = resource.id
        editor.readerFragment = URLComponents(url: url, resolvingAgainstBaseURL: false)?.fragment
    }
    private func updateTitles() {
        chapterTitles = Dictionary(chapters.map { ($0.id, chapterTitle($0)) }, uniquingKeysWith: { first, _ in first })
    }
    private func chapterTitle(_ chapter: EPUBResource) -> String {
        guard let text = try? editor.document.text(for: chapter.id),
              let regex = try? NSRegularExpression(pattern: "(?is)<(?:[A-Za-z_][\\w.-]*:)?(?:h1|h2|title)\\b[^>]*>(.*?)</(?:[A-Za-z_][\\w.-]*:)?(?:h1|h2|title)\\s*>"),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return chapter.name }
        let title = String(text[range]).replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&quot;", with: "\"").trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? chapter.name : String(title.prefix(180))
    }
}
