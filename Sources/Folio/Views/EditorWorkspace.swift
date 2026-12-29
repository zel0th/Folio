import SwiftUI
import AppKit
import FolioCore

private enum BookWorkspaceSheet: Identifiable {
    case optimization
    case coverSearch
    case rename(String)
    case deletion(String, [String])
    var id: String {
        switch self {
        case .optimization: return "optimization"
        case .coverSearch: return "cover-search"
        case .rename(let path): return "rename:" + path
        case .deletion(let path, _): return "delete:" + path
        }
    }
}

struct EditorWorkspace: View {
    @ObservedObject private var preferences = AppPreferences.shared
    @EnvironmentObject private var store: LibraryStore
    @ObservedObject var editor: BookEditor
    @FolioState private var presentedSheet: BookWorkspaceSheet?
    @StateObject private var windowHandle = BookWindowHandle()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Button(action: goBack) { Label(L("Библиотека"), systemImage: "chevron.left") }
                    .buttonStyle(.borderless)
                Divider().frame(height: 18)
                Text(editor.originalURL.lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                Label(editor.isDirty ? L("Есть изменения") : L("Сохранено"), systemImage: editor.isDirty ? "circle.fill" : "checkmark")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(.horizontal, 20).padding(.vertical, 11)
            Picker(L("Раздел книги"), selection: $editor.workspaceTab) {
                Text(L("Сведения")).tag("metadata")
                Text(L("Содержимое")).tag("content")
                Text(L("Чтение")).tag("reader")
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 570)
            .padding(.horizontal, 20).padding(.bottom, 12)
            Divider()
            Group {
                switch editor.workspaceTab {
                case "content": ResourceEditor(editor: editor, presentedSheet: $presentedSheet)
                case "reader": ReaderView(editor: editor)
                default: MetadataEditor(editor: editor, onSearchCover: { presentedSheet = .coverSearch })
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(BookWindowReader(handle: windowHandle))
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { store.showingMetadataSearch = true } label: { Label(L("Найти сведения"), systemImage: "sparkle.magnifyingglass") }
                    .help(L("Найти метаданные и обложку"))
                Button(action: editor.chooseCover) { Label(L("Обложка"), systemImage: "photo") }
                    .help(L("Выбрать обложку из файла"))
                Button { _ = store.saveEditor() } label: { Label(L("Сохранить"), systemImage: "square.and.arrow.down") }
                    .disabled(store.isBusy || !editor.isDirty).keyboardShortcut("s", modifiers: .command)
                    .help(L("Сохранить изменения внутри EPUB (⌘S)"))
            }
        }
        .sheet(item: $presentedSheet) { sheet in
            switch sheet {
            case .coverSearch:
                CoverSearchBrowser(query: ([editor.metadata.title] + editor.metadata.authors).joined(separator: " ")) {
                    editor.setCover($0)
                }
            case .optimization:
                OptimizationChangesView(editor: editor, onClose: { presentedSheet = nil })
            case .rename(let path):
                RenameResourceView(editor: editor, path: path, onClose: { presentedSheet = nil })
            case .deletion(let path, let changes):
                DeleteResourceView(editor: editor, path: path, changes: changes, onClose: { presentedSheet = nil })
            }
        }
        .onChange(of: editor.workspaceTab) { _, _ in presentedSheet = nil }
        .onDisappear { presentedSheet = nil }
        .alert(L("Не удалось изменить книгу"), isPresented: Binding(get: { editor.errorMessage != nil }, set: { if !$0 { editor.errorMessage = nil } })) {
            Button(L("Понятно"), role: .cancel) { editor.errorMessage = nil }
        } message: { Text(editor.errorMessage.map { L($0) } ?? "") }
    }

    private func goBack() {
        FolioWindowLifecycle.goBack(from: windowHandle.window) {
            store.closeEditor()
            return store.editor == nil
        }
    }
}

/// Capture this scene's own window without publishing during view attachment.
/// A click must never close whichever unrelated window happens to be key.
@MainActor
private final class BookWindowHandle: ObservableObject {
    weak var window: NSWindow?
}

private struct BookWindowReader: NSViewRepresentable {
    let handle: BookWindowHandle
    func makeNSView(context: Context) -> CaptureView { CaptureView(handle: handle) }
    func updateNSView(_ view: CaptureView, context: Context) { handle.window = view.window }
    final class CaptureView: NSView {
        private weak var handle: BookWindowHandle?
        init(handle: BookWindowHandle) { self.handle = handle; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            handle?.window = window
        }
    }
}

private struct MetadataEditor: View {
    @ObservedObject private var preferences = AppPreferences.shared
    @ObservedObject var editor: BookEditor
    let onSearchCover: () -> Void
    @FolioState private var authorsText = ""
    var body: some View {
        HSplitView {
            ScrollView {
                VStack(spacing: 16) {
                    CoverView(data: editor.coverData, title: editor.metadata.title, author: editor.metadata.authors.first ?? "")
                        .aspectRatio(0.68, contentMode: .fit)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { coverButtons }
                        VStack(spacing: 8) { coverButtons }
                    }
                    Text(L("Обложка будет встроена в сам файл EPUB."))
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.padding(22)
            }.frame(minWidth: 190, idealWidth: 230, maxWidth: 340)
            Form {
                Section(L("Книга")) {
                    TextField(L("Название"), text: field(\.title))
                    TextField(L("Авторы"), text: $authorsText)
                    Text(L("Разделяйте имена нескольких авторов точкой с запятой.")).font(.caption).foregroundStyle(.secondary)
                    TextField(L("Год"), text: field(\.publicationYear))
                    TextField(L("Язык"), text: field(\.language))
                    TextField(L("Издатель"), text: field(\.publisher))
                    TextField(L("Идентификатор / ISBN"), text: field(\.identifier))
                }
                Section(L("Цикл")) {
                    TextField(L("Цикл произведений"), text: field(\.series))
                    TextField(L("Номер в цикле"), text: field(\.seriesIndex)).disabled(editor.metadata.series.isEmpty)
                    Text(L("Например, «Пространство Откровения». Издательские серии сюда не относятся."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section(L("Жанры")) {
                    GenrePicker(selection: Binding(get: { editor.metadata.subjects }, set: { editor.metadata.subjects = $0 }))
                }
                Section(L("Описание")) {
                    TextEditor(text: field(\.description)).frame(minHeight: 150).font(.body)
                        .accessibilityLabel(L("Описание книги"))
                }
                Section(L("Имя файла после сохранения")) {
                    Text(BookNaming.filename(for: editor.metadata)).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    Text(L("С циклом: год_автор_цикл_название. Без цикла: автор_название."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.formStyle(.grouped).frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear { authorsText = editor.metadata.authors.joined(separator: "; ") }
        .onChange(of: authorsText) { _, value in
            let parsed = splitValues(value)
            if parsed != editor.metadata.authors { editor.metadata.authors = parsed }
        }
        .onChange(of: editor.metadata.authors) { _, value in
            if splitValues(authorsText) != value { authorsText = value.joined(separator: "; ") }
        }
    }
    @ViewBuilder private var coverButtons: some View {
        Button(L("Изменить обложку…"), action: editor.chooseCover)
        Button(action: onSearchCover) { Label(L("Найти обложку…"), systemImage: "globe") }
            .accessibilityIdentifier("search-cover-browser")
    }
    private func splitValues(_ value: String) -> [String] {
        value.components(separatedBy: ";").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
    private func field(_ keyPath: WritableKeyPath<BookMetadata, String>) -> Binding<String> {
        Binding(get: { editor.metadata[keyPath: keyPath] }, set: { editor.metadata[keyPath: keyPath] = $0 })
    }
}

private struct ResourceEditor: View {
    @ObservedObject var editor: BookEditor
    @ObservedObject private var preferences = AppPreferences.shared
    @FolioState private var mode = 2
    @ObservedObject private var sourceChecks = SourceCheckMarkers.shared
    @FolioState private var cursor: SourceCursor?
    @FolioState private var cursorPath: String?
    @FolioState private var requestedJump: SourceJump?
    @FolioState private var showingGoto = false
    @FolioState private var visibleDiagnostics: [SourceDiagnostic] = []
    @FolioState private var activeDiagnostic: SourceDiagnostic?
    @Binding var presentedSheet: BookWorkspaceSheet?

    private var selected: EPUBResource? { editor.resources.first { $0.id == editor.selectedResource } }
    private var canPreview: Bool { selected?.mediaType.contains("html") == true }
    private var showsSource: Bool { selected?.isEditable == true && (mode != 1 || !canPreview) }
    private var currentCursor: SourceCursor? { showsSource && cursorPath == editor.selectedResource ? cursor : nil }

    var body: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(L("Файлы книги")).font(.headline)
                    Spacer()
                    Text("\(editor.resources.count)").foregroundStyle(.secondary).font(.caption)
                }.padding(14)
                Divider()
                List(editor.resources, selection: Binding<String?>(get: { editor.selectedResource }, set: { if let path = $0 { editor.selectResource(path) } })) { resource in
                    HStack(spacing: 9) {
                        Image(systemName: icon(resource)).foregroundStyle(.secondary).frame(width: 18)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(resource.name).lineLimit(1).truncationMode(.middle)
                            Text(resource.mediaType).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if editor.changedResourceIDs.contains(resource.id) {
                            Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(.orange)
                                .accessibilityLabel(L("Файл изменён"))
                        }
                    }
                    .tag(resource.id).help(resource.id).padding(.vertical, 5)
                    .listRowBackground(editor.changedResourceIDs.contains(resource.id) ? Color.orange.opacity(0.1) : Color.clear)
                    .contextMenu {
                        Button(L("Переименовать…")) { beginRename(resource) }
                        Button(L("Удалить ресурс…"), role: .destructive) { beginDelete(resource) }
                    }
                }.listStyle(.sidebar)
            }.frame(minWidth: 170, idealWidth: 225, maxWidth: 360)
            VStack(spacing: 0) {
                HStack {
                    Text(selected?.name ?? L("Выберите файл")).font(.headline).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button { if let selected { beginRename(selected) } } label: { Label(L("Переименовать"), systemImage: "pencil") }
                        .disabled(selected == nil)
                    Button(role: .destructive) { if let selected { beginDelete(selected) } } label: { Image(systemName: "trash") }
                        .help(L("Удалить ресурс…")).accessibilityLabel(L("Удалить ресурс…"))
                        .disabled(selected == nil)
                }.padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { optimizationButtons; Spacer(); previewControls }
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) { optimizationButtons; Spacer() }
                        HStack { previewControls; Spacer() }
                    }
                }.padding(.horizontal, 14).padding(.bottom, 12)
                Divider()
                resourceContent.frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                if showsSource, let activeDiagnostic, visibleDiagnostics.contains(activeDiagnostic) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: activeDiagnostic.critical ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(activeDiagnostic.critical ? Color.red : Color.orange)
                        Text(activeDiagnostic.code + " · " + activeDiagnostic.message)
                            .font(.caption).textSelection(.enabled).lineLimit(4)
                            .accessibilityIdentifier("source-diagnostic-detail")
                        Spacer(minLength: 4)
                        Button { self.activeDiagnostic = nil } label: { Image(systemName: "xmark.circle") }
                            .buttonStyle(.borderless).help(L("Скрыть замечание"))
                    }.padding(.horizontal, 12).padding(.vertical, 7)
                    Divider()
                }
                HStack {
                    Text(selected?.id ?? "XHTML · CSS · JS").lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 10)
                    if !editor.optimizationChanges.isEmpty {
                        Button(L("Изменения…")) { presentedSheet = .optimization }.buttonStyle(.borderless)
                    }
                    if showsSource {
                        if !visibleDiagnostics.isEmpty {
                            Menu {
                                ForEach(visibleDiagnostics) { finding in
                                    Button("\(finding.code) · \(finding.line)\(finding.column.map { ":\($0)" } ?? "") · \(String(finding.message.prefix(100)))") {
                                        if selectDiagnostic(finding) {
                                            requestedJump = SourceJump(line: finding.line, column: finding.column, diagnostic: true)
                                        }
                                    }
                                }
                            } label: {
                                Label(LFormat("Замечания EPUBCheck: %d", visibleDiagnostics.count), systemImage: "exclamationmark.triangle")
                            }
                            .fixedSize().accessibilityIdentifier("source-diagnostic-menu")
                        }
                        Button {
                            showingGoto = true
                        } label: {
                            Text(currentCursor.map { LFormat("Стр. %d, столб. %d", $0.line, $0.column) } ?? L("Перейти к строке…"))
                                .monospacedDigit()
                        }.buttonStyle(.borderless).keyboardShortcut("l", modifiers: .command)
                            .help(L("Перейти к строке и столбцу (⌘L)"))
                            .accessibilityIdentifier("source-cursor-position").fixedSize()
                    } else {
                        Text(L("Предпросмотр без скриптов и сети")).lineLimit(1)
                    }
                }.font(.caption2).foregroundStyle(.secondary).padding(10)
            }.frame(minWidth: 470, maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if editor.sourceJumpLine != nil { mode = 0 }
            reloadDiagnostics()
        }
        .onChange(of: editor.selectedResource) { _, _ in
            cursor = nil; cursorPath = nil; requestedJump = nil; activeDiagnostic = nil; showingGoto = false
            reloadDiagnostics()
        }
        .onChange(of: editor.isDirty) { _, _ in reloadDiagnostics() }
        .onReceive(sourceChecks.objectWillChange) { _ in
            DispatchQueue.main.async { reloadDiagnostics() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in reloadDiagnostics() }
        .onChange(of: mode) { _, _ in
            if !showsSource { showingGoto = false; activeDiagnostic = nil; cursor = nil; cursorPath = nil; requestedJump = nil }
        }
        .sheet(isPresented: $showingGoto) {
            SourceGotoView(text: editor.sourceText, cursor: currentCursor ?? SourceCursor(line: 1, column: 1)) { line, column in
                requestedJump = SourceJump(line: line, column: column)
                showingGoto = false
            }
        }
    }

    private func reloadDiagnostics() {
        guard let path = selected?.id, selected?.isEditable == true else {
            visibleDiagnostics = []; activeDiagnostic = nil; return
        }
        let current = sourceChecks.diagnostics(url: editor.originalURL, stamp: editor.openedValidationStamp, path: path, dirty: editor.isDirty)
        if current == visibleDiagnostics { return }
        let lineCount = current.isEmpty ? 0 : SourceLineIndex(editor.sourceText as NSString).lineCount
        visibleDiagnostics = current.filter { $0.line <= lineCount }
        if let activeDiagnostic, !visibleDiagnostics.contains(activeDiagnostic) { self.activeDiagnostic = nil }
    }

    @discardableResult private func selectDiagnostic(_ diagnostic: SourceDiagnostic) -> Bool {
        guard let path = selected?.id, showsSource,
              sourceChecks.diagnostics(url: editor.originalURL, stamp: editor.openedValidationStamp, path: path, dirty: editor.isDirty).contains(diagnostic) else {
            visibleDiagnostics = []; activeDiagnostic = nil
            editor.errorMessage = L("Файл изменён. Повторите проверку.")
            return false
        }
        activeDiagnostic = diagnostic
        return true
    }

    private var optimizationButtons: some View {
        Group {
            Button { editor.optimizeCurrent(); if editor.optimizationPreview != nil { presentedSheet = .optimization } } label: { Label(L("Форматировать файл"), systemImage: "text.alignleft") }
                .disabled(selected?.isEditable != true)
                .help(L("Предпросмотр форматирования текущего файла (⌥⌘F)"))
                .keyboardShortcut("f", modifiers: [.command, .option])
                .accessibilityIdentifier("format-current")
            Button { editor.optimizeAll(); if editor.optimizationPreview != nil { presentedSheet = .optimization } } label: { Label(L("Форматировать книгу"), systemImage: "books.vertical") }
                .disabled(!editor.resources.contains(where: \.isEditable))
                .accessibilityIdentifier("format-book")
        }
    }
    @ViewBuilder private var previewControls: some View {
        if canPreview {
            Picker(L("Режим редактора"), selection: $mode) {
                Text(L("Код")).tag(0)
                Text(L("Вид")).tag(1)
                Image(systemName: "rectangle.split.2x1").tag(2)
            }.pickerStyle(.segmented).frame(width: 150).labelsHidden()
            Button(action: editor.updatePreview) { Image(systemName: "arrow.clockwise") }.help(L("Обновить предпросмотр"))
        }
    }
    @ViewBuilder private var resourceContent: some View {
        if selected?.isEditable == true {
            HSplitView {
                if mode != 1 || !canPreview {
                    let path = editor.selectedResource
                    SourceCodeEditor(text: Binding(get: { editor.sourceText }, set: { editor.sourceText = $0 }), language: selected?.mediaType ?? "",
                                     theme: preferences.syntaxTheme, jumpLine: editor.sourceJumpLine, jumpColumn: editor.sourceJumpColumn,
                                     jump: requestedJump, diagnostics: editor.isDirty ? [] : visibleDiagnostics,
                                     onCursor: { position in
                                         guard path == editor.selectedResource, showsSource else { return }
                                         cursor = position; cursorPath = path
                                     }, onDiagnostic: { diagnostic in
                                         guard path == editor.selectedResource else { return false }
                                         return selectDiagnostic(diagnostic)
                                     }, onInitialJump: {
                                         guard path == editor.selectedResource else { return }
                                         editor.sourceJumpLine = nil; editor.sourceJumpColumn = nil
                                     })
                        .id(editor.selectedResource).frame(minWidth: 230, maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityLabel(L("Исходный код EPUB"))
                }
                if canPreview && mode != 0 {
                    if let url = editor.previewURL, let root = editor.previewRootURL {
                        EPUBPreview(url: url, rootURL: root, revision: editor.previewRevision)
                            .frame(minWidth: 230, maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ContentUnavailableView(L("Предпросмотр"), systemImage: "doc.richtext", description: Text(L("Нажмите кнопку обновления после изменения кода.")))
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let selected, selected.mediaType.hasPrefix("image/"), let data = editor.resourceData(selected.id), let image = NSImage(data: data) {
            VStack(spacing: 12) {
                Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
                Text(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)).font(.caption).foregroundStyle(.secondary)
            }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let selected {
            ContentUnavailableView(selected.name, systemImage: icon(selected), description: Text(L("Этот ресурс сохраняется в EPUB без изменений.")))
        } else {
            ContentUnavailableView(L("Содержимое EPUB"), systemImage: "doc.text", description: Text(L("Выберите файл в списке слева.")))
        }
    }
    private func beginRename(_ resource: EPUBResource) { presentedSheet = .rename(resource.id) }
    private func beginDelete(_ resource: EPUBResource) {
        if let changes = editor.resourceDeletionChanges(resource.id) { presentedSheet = .deletion(resource.id, changes) }
    }
    private func icon(_ resource: EPUBResource) -> String {
        if resource.mediaType.contains("html") { return "doc.richtext" }
        if resource.mediaType.contains("css") { return "curlybraces" }
        if resource.mediaType.contains("javascript") { return "chevron.left.forwardslash.chevron.right" }
        if resource.mediaType.contains("image") { return "photo" }
        return "doc"
    }
}

private struct SourceGotoView: View {
    let text: String
    let onGo: (Int, Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @FolioState private var line: String
    @FolioState private var column: String
    @FolioState private var error: String?
    @FocusState private var lineFocused: Bool

    init(text: String, cursor: SourceCursor, onGo: @escaping (Int, Int) -> Void) {
        self.text = text; self.onGo = onGo
        _line = FolioState(wrappedValue: String(cursor.line))
        _column = FolioState(wrappedValue: String(cursor.column))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(L("Перейти к строке и столбцу")).font(.title2.weight(.semibold))
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 9) {
                GridRow {
                    Text(L("Строка"))
                    TextField("", text: $line).textFieldStyle(.roundedBorder)
                        .accessibilityLabel(L("Строка")).focused($lineFocused).onSubmit(go)
                }
                GridRow {
                    Text(L("Столбец"))
                    TextField("", text: $column).textFieldStyle(.roundedBorder)
                        .accessibilityLabel(L("Столбец")).onSubmit(go)
                }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(L("Отмена")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Перейти"), action: go).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 350).onAppear { lineFocused = true }
    }
    private func go() {
        let source = text as NSString
        let index = SourceLineIndex(source)
        guard let line = Int(self.line.trimmingCharacters(in: .whitespacesAndNewlines)),
              let column = Int(self.column.trimmingCharacters(in: .whitespacesAndNewlines)),
              index.offset(line: line, column: column, text: source) != nil else {
            error = L("Строка или столбец вне диапазона.")
            return
        }
        onGo(line, column)
    }
}

private struct DeleteResourceView: View {
    @ObservedObject var editor: BookEditor
    let path: String
    let changes: [String]
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(L("Удалить ресурс из книги?"), systemImage: "trash").font(.title2.weight(.semibold))
            Text(path).font(.callout.monospaced()).textSelection(.enabled)
            Text(L("Файл будет удалён из EPUB. Оглавление, порядок чтения и внутренние ссылки будут обновлены. Связанные изображения сохранятся."))
                .fixedSize(horizontal: false, vertical: true)
            Text(L("Изменяемые файлы")).font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(changes, id: \.self) { item in
                        Label(item, systemImage: item == path ? "minus.circle" : "doc.badge.ellipsis")
                            .foregroundStyle(item == path ? Color.red : Color.primary)
                            .font(.caption.monospaced()).textSelection(.enabled)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 180)
            Text(L("Изменения вступят в силу после сохранения EPUB.")).font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L("Отмена"), role: .cancel, action: onClose).keyboardShortcut(.cancelAction)
                Button(L("Удалить"), role: .destructive) { _ = editor.deleteResource(path); onClose() }
            }
        }.padding(24).frame(width: 520)
    }
}


private struct RenameResourceView: View {
    @ObservedObject var editor: BookEditor
    let path: String
    let onClose: () -> Void
    @FolioState private var newName: String

    init(editor: BookEditor, path: String, onClose: @escaping () -> Void) {
        self.editor = editor
        self.path = path
        self.onClose = onClose
        _newName = FolioState(wrappedValue: (path as NSString).lastPathComponent)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(L("Переименовать файл книги")).font(.title2.weight(.semibold))
            Text(path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            TextField(L("Новое имя"), text: $newName).textFieldStyle(.roundedBorder).onSubmit(rename)
            Text(L("Ссылки внутри EPUB будут обновлены. Сохраните расширение файла."))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L("Отмена"), role: .cancel, action: onClose).keyboardShortcut(.cancelAction)
                Button(L("Переименовать"), action: rename).keyboardShortcut(.defaultAction)
                    .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(24).frame(width: 460)
    }

    private func rename() {
        guard !newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        editor.renameResource(path, to: newName)
        onClose()
    }
}
