import AppKit
import Combine
import CryptoKit
import ImageIO
import FolioCore
import FolioMetadata
import UniformTypeIdentifiers

func canonicalBookPath(_ url: URL) -> String {
    url.standardizedFileURL.resolvingSymlinksInPath().path.precomposedStringWithCanonicalMapping
}

func sameBookURL(_ first: URL?, _ second: URL?) -> Bool {
    guard let first, let second else { return first == nil && second == nil }
    return canonicalBookPath(first) == canonicalBookPath(second)
}

enum LibraryFilter: Hashable { case all, author(String), series(String), authorSeries(String, String), book(URL) }

struct BookOpenRequest: Codable, Hashable {
    let url: URL
    let mode: String
    let searchChapter: String?
    let searchStamp: LibraryValidationStamp?
    let sourcePath: String?
    let sourceLine: Int?
    let sourceColumn: Int?
    init(url: URL, mode: String, searchChapter: String? = nil, searchStamp: LibraryValidationStamp? = nil, sourcePath: String? = nil, sourceLine: Int? = nil, sourceColumn: Int? = nil) {
        self.url = url
        self.mode = mode
        self.searchChapter = searchChapter
        self.searchStamp = searchStamp
        self.sourcePath = sourcePath
        self.sourceLine = sourceLine
        self.sourceColumn = sourceColumn
    }
}

struct ResourceChange: Identifiable {
    var id: String { path }
    let path: String
    let before: String
    let after: String
}

@MainActor private final class WeakLibraryStore {
    weak var value: LibraryStore?
    init(_ value: LibraryStore) { self.value = value }
}

@MainActor
final class LibraryStore: ObservableObject {
    private static var instances: [WeakLibraryStore] = []
    private static var batchWritingPaths = Set<String>()
    @Published var books: [BookItem] = [] {
        didSet {
            duplicateCatalogGeneration &+= 1
            filteredSnapshot = nil
            booksByURL = Dictionary(books.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
    }
    @Published var selection: URL?
    @Published var query = "" { didSet { filteredSnapshot = nil } }
    @Published var filter: LibraryFilter = .all {
        didSet {
            filteredSnapshot = nil
            // Programmatic selection supersedes a queued native sidebar event.
            sidebarSelectionGeneration &+= 1
        }
    }
    @Published var isBusy = false
    @Published var status = L("Выберите папку с книгами")
    @Published var errorMessage: String?
    @Published var editor: BookEditor?
    @Published var showingMetadataSearch = false
    @Published var libraryURL: URL? {
        didSet {
            guard oldValue != nil, !sameBookURL(oldValue, libraryURL) else { return }
            // Never display the preceding folder's books while the replacement
            // folder is being scanned, even when the latter is unavailable.
            books = []
            selection = nil
            filter = .all
        }
    }
    private var accessURL: URL?
    private var refreshRequested = false
    private var refreshGeneration = 0
    // Duplicate review snapshots are invalidated even if a refresh yields
    // equal-looking metadata (the actual book bytes may have changed).
    private(set) var duplicateCatalogGeneration = 0
    private var booksByURL: [URL: BookItem] = [:]
    private var filteredSnapshot: [BookItem]?
    private var sidebarSelectionGeneration = 0
    private var excludedPaths: Set<String> { Set(UserDefaults.standard.stringArray(forKey: "excludedBookPaths") ?? []) }
    var hasExcludedBooks: Bool {
        guard let folder = libraryURL else { return false }
        return excludedPaths.contains { sameBookURL(URL(fileURLWithPath: $0).deletingLastPathComponent(), folder) }
    }

    var selectedBook: BookItem? {
        guard let selection else { return nil }
        if let book = booksByURL[selection] { return book }
        // Catalog URLs already have a canonical parent; only a selection from
        // an external open-file request needs symlink resolution here.
        let selectedPath = canonicalBookPath(selection)
        return books.first { $0.id.standardizedFileURL.path.precomposedStringWithCanonicalMapping == selectedPath }
    }
    /// SwiftUI List uses an AppKit table/outline view on macOS. Its selection
    /// binding may be written inside the table delegate callback. Never publish
    /// a filter or selected book, and hence rebuild the split hosts, on that stack.
    func requestSidebarSelection(_ value: LibraryFilter?) {
        guard let value else { return }
        sidebarSelectionGeneration &+= 1
        let generation = sidebarSelectionGeneration
        // Even an unchanged selection cancels an earlier pending request.
        guard value != filter || needsBookSelection(value) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.sidebarSelectionGeneration == generation,
                  self.filter != value || self.needsBookSelection(value) else { return }
            if case .book(let url) = value, self.booksByURL[url] == nil { return }
            if self.filter != value { self.filter = value }
            if case .book(let url) = value, self.selection != url { self.selection = url }
        }
    }

    private func needsBookSelection(_ value: LibraryFilter) -> Bool {
        if case .book(let url) = value { return selection != url }
        return false
    }

    var filteredBooks: [BookItem] {
        if let filteredSnapshot { return filteredSnapshot }
        if filter == .all && query.isEmpty { filteredSnapshot = books; return books }
        let requestedBook: URL?
        if case .book(let url) = filter { requestedBook = url } else { requestedBook = nil }
        let requestedPath = requestedBook.map(canonicalBookPath)
        let result = books.filter { book in
            let matches: Bool
            switch filter {
            case .all: matches = true
            case .author(let author): matches = author.isEmpty ? book.metadata.authors.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) : book.metadata.authors.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines) == author }
            case .series(let series): matches = book.metadata.series == series
            case .authorSeries(let author, let series): matches = (author.isEmpty ? book.metadata.authors.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) : book.metadata.authors.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines) == author }) && book.metadata.series == series
            case .book(let url): matches = book.id == url || book.id.standardizedFileURL.path.precomposedStringWithCanonicalMapping == requestedPath
            }
            guard matches else { return false }
            if query.isEmpty { return true }
            let text = ([book.metadata.title, book.metadata.series] + book.metadata.authors).joined(separator: " ")
            return text.localizedCaseInsensitiveContains(query)
        }
        filteredSnapshot = result
        return result
    }

    init(loadLibrary: Bool = true) {
        if let path = ProcessInfo.processInfo.environment["FOLIO_LIBRARY"] {
            libraryURL = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            let defaults = UserDefaults.standard
            let bookmark = defaults.data(forKey: "libraryBookmark")
            var stale = false
            if let bookmark, let url = try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI], bookmarkDataIsStale: &stale) {
                if url.startAccessingSecurityScopedResource() { accessURL = url }
                libraryURL = url
                let path = canonicalBookPath(url)
                if defaults.string(forKey: "libraryFolderPath") != path { defaults.set(path, forKey: "libraryFolderPath") }
            } else if let path = defaults.string(forKey: "libraryFolderPath") ?? bookmark.flatMap({
                URL.resourceValues(forKeys: [.pathKey], fromBookmarkData: $0)?.path
            }), path.hasPrefix("/") {
                // Bookmark resolution can fail while an external volume is
                // disconnected. The last selected path still identifies its index.
                libraryURL = URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        if loadLibrary, libraryURL != nil { refresh() }
        Self.instances.removeAll { $0.value == nil }
        Self.instances.append(WeakLibraryStore(self))
    }

    static func prepareToQuit() -> Bool {
        for store in instances.compactMap(\.value) {
            if !store.confirmEditorCanClose() { return false }
        }
        ReadingPositionFile.flush()
        return true
    }

    private func notifyLibraryChanged() {
        for other in Self.instances.compactMap(\.value) where other !== self && sameBookURL(other.libraryURL, libraryURL) {
            other.refresh()
        }
    }

    func openDocument(_ request: BookOpenRequest) {
        guard !Self.batchWritingPaths.contains(canonicalBookPath(request.url)) else { errorMessage = L("Идёт пакетное изменение книги."); return }
        do {
            if let stamp = request.searchStamp, LibraryValidationStamp.read(request.url) != stamp {
                errorMessage = L("Файл изменён. Повторите поиск.")
                return
            }
            let opened = try BookEditor(url: request.url)
            if let chapter = request.searchChapter {
                guard let stamp = request.searchStamp, LibraryValidationStamp.read(request.url) == stamp,
                      opened.jumpToSearchChapter(chapter) else {
                    errorMessage = L("Файл изменён. Повторите поиск.")
                    return
                }
            }
            if let path = request.sourcePath {
                guard let stamp = request.searchStamp, LibraryValidationStamp.read(request.url) == stamp,
                      opened.resources.contains(where: { $0.id == path && $0.isEditable }) else {
                    errorMessage = L("Ресурс недоступен для редактирования или файл изменён.")
                    return
                }
                opened.selectResource(path)
                guard opened.selectedResource == path, opened.errorMessage == nil else {
                    errorMessage = opened.errorMessage ?? L("Ресурс недоступен для редактирования или файл изменён.")
                    return
                }
                opened.sourceJumpLine = request.sourceLine
                opened.sourceJumpColumn = request.sourceColumn
            }
            editor = opened
            editor?.workspaceTab = request.mode
            selection = request.url
            if libraryURL == nil { libraryURL = request.url.deletingLastPathComponent() }
        } catch { errorMessage = L(error.localizedDescription) }
    }

    func chooseLibrary() {
        guard !isBusy, discardOrSaveEditor() else { return }
        let panel = NSOpenPanel()
        panel.title = L("Папка библиотеки")
        panel.message = L("Все EPUB будут храниться прямо в этой папке. Вложенные папки не используются.")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = L("Выбрать")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        accessURL?.stopAccessingSecurityScopedResource()
        accessURL = url.startAccessingSecurityScopedResource() ? url : nil
        libraryURL = url
        let data = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: [.pathKey], relativeTo: nil)
        UserDefaults.standard.set(data, forKey: "libraryBookmark")
        UserDefaults.standard.set(canonicalBookPath(url), forKey: "libraryFolderPath")
        selection = nil
        filter = .all
        refresh()
    }

    func refresh() {
        guard let folder = libraryURL else { return }
        guard !isBusy else { refreshRequested = true; return }
        duplicateCatalogGeneration &+= 1
        isBusy = true
        refreshGeneration += 1
        let generation = refreshGeneration
        status = L("Чтение EPUB…")
        Task<Void, Never> { [weak self] in
            let cached = await LibraryCatalogCache.shared.startupSnapshot(in: folder)
            if let self, sameBookURL(self.libraryURL, folder), self.books.isEmpty {
                self.applyCatalog(cached)
                if !cached.isEmpty {
                    self.status = LFormat("Книг: %d", self.books.count) + " · " + L("Проверка изменений…")
                }
            }
            let showProgress = cached.isEmpty && (self?.books.isEmpty ?? false)
            let progress: (@Sendable ([BookItem]) -> Void)?
            if showProgress {
                progress = { [weak self] entries in
                    _ = Task<Void, Never> { @MainActor [weak self] in
                        guard let self, self.refreshGeneration == generation,
                              self.isBusy, sameBookURL(self.libraryURL, folder) else { return }
                        self.applyCatalog(entries)
                        self.status = L("Чтение EPUB…") + " " + String(entries.count)
                    }
                }
            } else { progress = nil }
            let result = await LibraryCatalogCache.shared.scan(folder, onProgress: progress)
            guard let self else { return }
            // Reject already queued partial snapshots after the complete scan.
            self.refreshGeneration += 1
            if sameBookURL(self.libraryURL, folder) {
                if result.folderUnavailable {
                    // The on-disk cache is disposable. Keep the current folder's
                    // already visible snapshot even if its index was evicted.
                    self.applyCatalog(result.books.isEmpty ? self.books : result.books)
                    self.status = LFormat("Папка недоступна · Книг в кэше: %d", self.books.count)
                } else {
                    self.applyCatalog(result.books)
                    self.status = LFormat("Книг: %d", self.books.count) + (result.failures.isEmpty ? "" : LFormat(" · Не прочитано: %d", result.failures.count))
                    if !result.failures.isEmpty { self.errorMessage = L("Не удалось прочитать некоторые файлы:") + "\n\n" + result.failures.prefix(12).map(L).joined(separator: "\n") }
                }
            }
            self.isBusy = false
            if self.refreshRequested || !sameBookURL(self.libraryURL, folder) {
                self.refreshRequested = false
                self.refresh()
            }
        }
    }

    private func applyCatalog(_ entries: [BookItem]) {
        let excluded = excludedPaths
        let visible = excluded.isEmpty ? entries : entries.filter {
            !excluded.contains($0.id.standardizedFileURL.path.precomposedStringWithCanonicalMapping)
        }
        if books != visible { books = visible }
        if selectedBook == nil { selection = books.first?.id }
    }

    func importBooks() {
        guard !isBusy else { return }
        if libraryURL == nil { chooseLibrary() }
        guard libraryURL != nil else { return }
        let panel = NSOpenPanel()
        panel.title = L("Добавить EPUB")
        panel.message = L("Книги будут скопированы в папку библиотеки и получат имена по метаданным.")
        panel.allowedContentTypes = [UTType(filenameExtension: "epub") ?? .data]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        importURLs(panel.urls)
    }

    func importURLs(_ urls: [URL]) {
        guard !isBusy else { return }
        if libraryURL == nil { chooseLibrary() }
        guard let folder = libraryURL else { return }
        isBusy = true
        status = L("Добавление книг…")
        Task {
            let failures = await Task.detached(priority: .userInitiated) {
                var failures: [String] = []
                for source in urls {
                    let scoped = source.startAccessingSecurityScopedResource()
                    defer { if scoped { source.stopAccessingSecurityScopedResource() } }
                    do {
                        guard source.pathExtension.lowercased() == "epub" else { throw FolioError.message(L("Поддерживаются только файлы EPUB.")) }
                        let document = try EPUBDocument(url: source)
                        let destination = folder.appendingPathComponent(BookNaming.filename(for: document.metadata))
                        if sameBookURL(source, destination) { continue }
                        guard !FileManager.default.fileExists(atPath: destination.path) else { throw FolioError.message(LFormat("Книга с таким именем уже существует: %@", destination.lastPathComponent)) }
                        try FileManager.default.copyItem(at: source, to: destination)
                    } catch { failures.append("\(source.lastPathComponent): \(error.localizedDescription)") }
                }
                return failures
            }.value
            isBusy = false
            refresh()
            notifyLibraryChanged()
            if !failures.isEmpty { errorMessage = failures.joined(separator: "\n") }
        }
    }

    func openEditor(_ book: BookItem) {
        guard !isBusy else { return }
        guard !Self.batchWritingPaths.contains(canonicalBookPath(book.id)) else { errorMessage = L("Идёт пакетное изменение книги."); return }
        if sameBookURL(editor?.originalURL, book.id) { return }
        guard discardOrSaveEditor() else { return }
        do {
            editor = try BookEditor(url: book.id)
            selection = book.id
        } catch { errorMessage = L(error.localizedDescription) }
    }

    func reveal(_ book: BookItem) { NSWorkspace.shared.activateFileViewerSelecting([book.id]) }

    @discardableResult
    func saveEditor() -> Bool {
        guard let editor else { return true }
        guard !Self.batchWritingPaths.contains(canonicalBookPath(editor.originalURL)) else { errorMessage = L("Идёт пакетное изменение книги."); return false }
        do {
            try editor.commitSourceThrowing()
            guard !editor.metadata.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw FolioError.message(L("Укажите название книги.")) }
            let year = editor.metadata.publicationYear
            guard year.isEmpty || (year.count == 4 && year.allSatisfy(\.isNumber)) else { throw FolioError.message(L("Год должен содержать четыре цифры или оставаться пустым.")) }
            guard try BookEditor.fingerprint(editor.originalURL) == editor.originalFingerprint else {
                throw FolioError.message(L("Файл изменён другой программой после открытия. Закройте редактор и откройте книгу заново, чтобы не потерять внешние изменения."))
            }
            let target = editor.originalURL.deletingLastPathComponent().appendingPathComponent(BookNaming.filename(for: editor.metadata))
            if !sameBookURL(target, editor.originalURL) && FileManager.default.fileExists(atPath: target.path) {
                throw FolioError.message(LFormat("Имя уже занято: %@. Измените метаданные; другая книга не будет перезаписана.", target.lastPathComponent))
            }
            try editor.document.updateMetadata(editor.metadata)
            try editor.backupOriginal()
            try editor.document.save(to: editor.originalURL)
            if !sameBookURL(target, editor.originalURL) {
                do {
                    try FileManager.default.moveItem(at: editor.originalURL, to: target)
                } catch {
                    // The atomic save succeeded even if a late collision blocked
                    // the move. Keep the position with the file we actually wrote.
                    if let fingerprint = try? BookEditor.fingerprint(editor.originalURL) {
                        editor.positionFile.move(to: editor.originalURL, fingerprint: fingerprint)
                    }
                    throw error
                }
            }
            let activeTab = editor.workspaceTab
            let resource = editor.selectedResource
            let readerFontSize = editor.readerFontSize
            let readerShowsChapters = editor.readerShowsChapters
            let replacement = try BookEditor(url: target, savedFrom: editor)
            replacement.workspaceTab = activeTab
            if activeTab == "reader" || replacement.readingPosition == nil {
                replacement.readerPath = editor.readerPath
                replacement.readerFragment = editor.readerFragment
            }
            replacement.readerFontSize = readerFontSize
            replacement.readerShowsChapters = readerShowsChapters
            if let resource { replacement.selectResource(resource) }
            self.editor = replacement
            selection = target
            status = LFormat("Сохранено: %@", target.lastPathComponent)
            refresh()
            notifyLibraryChanged()
            return true
        } catch {
            errorMessage = L(error.localizedDescription)
            return false
        }
    }

    func closeEditor() {
        if discardOrSaveEditor() { refresh() }
    }

    @discardableResult
    func discardOrSaveEditor() -> Bool {
        guard confirmEditorCanClose() else { return false }
        editor = nil
        return true
    }

    /// Closing a native window must not replace its scene while AppKit tears it down.
    @discardableResult
    func confirmEditorCanClose() -> Bool {
        guard let current = editor else { return true }
        if current.isDirty {
            let alert = NSAlert()
            alert.messageText = L("Сохранить изменения в книге?")
            alert.informativeText = current.metadata.title
            alert.addButton(withTitle: L("Сохранить"))
            alert.addButton(withTitle: L("Отмена"))
            alert.addButton(withTitle: L("Не сохранять"))
            switch alert.runModal() {
            case .alertFirstButtonReturn: guard saveEditor() else { return false }
            case .alertSecondButtonReturn: return false
            default: break
            }
        }
        return true
    }


    func canRepairBook(_ url: URL) -> Bool {
        !isBusy && Self.batchWritingPaths.isEmpty &&
        !Self.instances.compactMap(\.value).contains(where: { sameBookURL($0.editor?.originalURL, url) })
    }

    func applyRepair(_ preview: LibraryRepairPreview) async throws -> URL {
        let url = preview.source.url
        guard LibraryValidationStamp.read(url) == preview.source.stamp else { throw LibraryRepairError.stale }
        guard canRepairBook(url), let folder = libraryURL,
              sameBookURL(url.deletingLastPathComponent(), folder) else { throw LibraryRepairError.conflict }
        Self.batchWritingPaths = [canonicalBookPath(url)]
        isBusy = true
        defer {
            Self.batchWritingPaths.removeAll()
            isBusy = false
            refresh()
            notifyLibraryChanged()
        }
        let backup = try await Task.detached(priority: .utility) { try LibraryRepair.apply(preview) }.value
        ReadingPositionFile.open(url, fingerprint: preview.fingerprint).move(to: url, fingerprint: preview.stagedFingerprint)
        return backup
    }

    /// Apply a confirmed immutable preview. Each file has an original backup;
    /// a late move collision stops the batch rather than overwriting a book.
    func applyBatch(_ plan: BatchMetadataPlan) async -> String {
        let paths = Set(plan.items.flatMap { [canonicalBookPath($0.source), canonicalBookPath($0.target)] })
        guard !isBusy, Self.batchWritingPaths.isEmpty,
              let folder = libraryURL, !plan.items.isEmpty,
              plan.items.allSatisfy({ sameBookURL($0.source.deletingLastPathComponent(), folder) && sameBookURL($0.target.deletingLastPathComponent(), folder) }),
              !Self.instances.compactMap(\.value).contains(where: { other in
                  other.editor.map { paths.contains(canonicalBookPath($0.originalURL)) } ?? false
              }) else { return L("Закройте выбранные книги и завершите другие операции перед пакетным изменением.") }
        Self.batchWritingPaths = paths
        isBusy = true
        defer {
            Self.batchWritingPaths.removeAll()
            isBusy = false
            refresh()
            notifyLibraryChanged()
        }
        var completed = 0
        do {
            // Preflight all entries before the first write.
            try await Task.detached(priority: .utility) {
                for item in plan.items { try LibraryMaintenance.verify(item) }
            }.value
            for item in plan.items {
                let result = try await Task.detached(priority: .utility) { () -> (URL, String, String?) in
                    try LibraryMaintenance.verify(item)
                    let document = try EPUBDocument(url: item.source)
                    try document.updateMetadata(item.after, fields: Set(plan.fields.map(\.coreField)))
                    let backupRoot = ProcessInfo.processInfo.environment["FOLIO_DATA_DIRECTORY"].map {
                        URL(fileURLWithPath: $0, isDirectory: true)
                    } ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                    let backup = backupRoot.appendingPathComponent("Folio/Backups", isDirectory: true)
                        .appendingPathComponent(item.fingerprint + ".epub")
                    try FileManager.default.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if !FileManager.default.fileExists(atPath: backup.path) { try FileManager.default.copyItem(at: item.source, to: backup) }
                    guard try BookEditor.fingerprint(backup) == item.fingerprint else {
                        throw FolioError.message(L("Не удалось проверить резервную копию книги."))
                    }
                    try LibraryMaintenance.verify(item)
                    try document.save(to: item.source)
                    let fingerprint = try BookEditor.fingerprint(item.source)
                    if !sameBookURL(item.target, item.source) {
                        do { try FileManager.default.moveItem(at: item.source, to: item.target) }
                        catch { return (item.source, fingerprint, error.localizedDescription) }
                    }
                    return (item.target, fingerprint, nil)
                }.value
                ReadingPositionFile.open(item.source, fingerprint: item.fingerprint).move(to: result.0, fingerprint: result.1)
                completed += 1
                if let error = result.2 {
                    return LFormat("Изменено книг: %d", completed) + "\n" +
                        L("Последняя книга сохранена под прежним именем. Пакетная операция остановлена.") + "\n" + error
                }
            }
            return LFormat("Изменено книг: %d", completed)
        } catch {
            return LFormat("Изменено книг: %d", completed) + "\n" + L(error.localizedDescription)
        }
    }

    func renameLibrary() {
        guard Self.batchWritingPaths.isEmpty else { errorMessage = L("Идёт пакетное изменение книги."); return }
        guard !isBusy, discardOrSaveEditor() else { return }
        let changes = books.compactMap { book -> (URL, URL)? in
            let target = book.id.deletingLastPathComponent().appendingPathComponent(BookNaming.filename(for: book.metadata))
            return sameBookURL(target, book.id) ? nil : (book.id, target)
        }
        guard !changes.isEmpty else { status = L("Имена книг уже соответствуют шаблону"); return }
        let destinations = changes.map { $0.1.path.lowercased() }
        guard Set(destinations).count == destinations.count,
              changes.allSatisfy({ !FileManager.default.fileExists(atPath: $0.1.path) }) else {
            errorMessage = L("Есть совпадающие имена книг. Уточните метаданные этих книг перед переименованием.")
            return
        }
        let alert = NSAlert()
        alert.messageText = LFormat("Переименовать книг: %d?", changes.count)
        alert.informativeText = changes.prefix(6).map { "\($0.0.lastPathComponent) → \($0.1.lastPathComponent)" }.joined(separator: "\n")
        alert.addButton(withTitle: L("Переименовать"))
        alert.addButton(withTitle: L("Отмена"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            for (old, new) in changes {
                let fingerprint = try BookEditor.fingerprint(old)
                let positions = ReadingPositionFile.open(old, fingerprint: fingerprint)
                try FileManager.default.moveItem(at: old, to: new)
                positions.move(to: new, fingerprint: fingerprint)
            }
        }
        catch { errorMessage = L(error.localizedDescription) }
        refresh()
        notifyLibraryChanged()
    }

    func requestRemoval(_ book: BookItem) {
        guard !Self.batchWritingPaths.contains(canonicalBookPath(book.id)) else { errorMessage = L("Идёт пакетное изменение книги."); return }
        guard !isBusy else { return }
        if Self.instances.compactMap(\.value).contains(where: { sameBookURL($0.editor?.originalURL, book.id) && $0.editor?.isDirty == true }) {
            errorMessage = L("Сначала сохраните или отмените изменения этой книги в открытой вкладке.")
            return
        }
        let alert = NSAlert()
        alert.messageText = L("Удалить книгу?")
        alert.informativeText = book.metadata.title + "\n\n" + L("Убрать из библиотеки — файл останется на диске. Переместить в Корзину — удалить EPUB из папки книг.")
        alert.addButton(withTitle: L("Убрать из библиотеки"))
        alert.addButton(withTitle: L("Переместить в Корзину"))
        alert.addButton(withTitle: L("Отмена"))
        switch alert.runModal() {
        case .alertFirstButtonReturn: excludeBook(book.id)
        case .alertSecondButtonReturn:
            do {
                try FileManager.default.trashItem(at: book.id, resultingItemURL: nil)
                for store in Self.instances.compactMap(\.value) where sameBookURL(store.editor?.originalURL, book.id) {
                    store.editor = nil
                }
                refresh()
                notifyLibraryChanged()
            } catch { errorMessage = L(error.localizedDescription) }
        default: break
        }
    }

    func excludeBook(_ url: URL) {
        var paths = excludedPaths
        paths.insert(canonicalBookPath(url))
        UserDefaults.standard.set(Array(paths).sorted(), forKey: "excludedBookPaths")
        books.removeAll { sameBookURL($0.id, url) }
        if sameBookURL(selection, url) { selection = books.first?.id }
        status = L("Книга убрана из библиотеки. Файл сохранён на диске.")
        notifyLibraryChanged()
    }

    func restoreExcludedBooks() {
        guard let folder = libraryURL else { return }
        let retained = excludedPaths.filter { !sameBookURL(URL(fileURLWithPath: $0).deletingLastPathComponent(), folder) }
        UserDefaults.standard.set(Array(retained).sorted(), forKey: "excludedBookPaths")
        refresh()
        notifyLibraryChanged()
    }
}

enum FolioError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

@MainActor
final class BookEditor: ObservableObject {
    let document: EPUBDocument
    let originalURL: URL
    let originalFingerprint: String
    let openedValidationStamp: LibraryValidationStamp?
    @Published var metadata: BookMetadata { didSet { if metadata != oldValue { isDirty = true } } }
    @Published var selectedResource: String?
    @Published var sourceJumpLine: Int?
    @Published var sourceJumpColumn: Int?
    @Published var sourceText = "" { didSet { if !loading && oldValue != sourceText { isDirty = true } } }
    @Published var isDirty = false
    @Published var coverData: Data?
    @Published var previewURL: URL?
    @Published var issues: [String] = []
    @Published var errorMessage: String?
    @Published var workspaceTab = "metadata"
    @Published var changedResourceIDs: Set<String> = []
    @Published private(set) var optimizationPreview: [ResourceChange]?
    @Published var optimizationChanges: [ResourceChange] = []
    @Published var optimizationMessage = ""
    @Published var previewRevision = 0
    @Published var readerPath = ""
    @Published var readerFragment: String?
    @Published var readerFontSize = 19.0
    @Published var readerShowsChapters = true
    let positionFile: ReadingPositionFile
    @Published private(set) var readingPosition: ReaderPosition?
    private var draftPosition: ReaderPosition?
    private var chapterRenames: [(old: String, new: String)] = []
    private var previewChapters: [String: String] = [:]
    var readerAnchor: ReaderTextAnchor? {
        readingPosition?.chapter == readerPath ? readingPosition?.anchor : nil
    }
    let previewRootURL: URL?
    private var loadedSource = ""
    private var loading = false
    private var preOptimizationChangedIDs: Set<String> = []
    private var preOptimizationWasDirty = true
    private var preOptimizationMetadata: BookMetadata?
    private var preOptimizationCover: Data?
    var resources: [EPUBResource] { document.resources }

    init(url: URL, savedFrom previous: BookEditor? = nil) throws {
        originalURL = url
        let before = LibraryValidationStamp.read(url)
        originalFingerprint = try Self.fingerprint(url)
        document = try EPUBDocument(url: url)
        let after = LibraryValidationStamp.read(url)
        openedValidationStamp = before == after ? after : nil
        if let previous {
            previous.positionFile.move(to: url, fingerprint: originalFingerprint)
            previous.commitReadingPosition()
        }
        positionFile = ReadingPositionFile.open(url, fingerprint: originalFingerprint)
        metadata = document.metadata
        coverData = document.coverData
        previewRootURL = FileManager.default.temporaryDirectory.appendingPathComponent("Folio-Preview-\(UUID().uuidString)", isDirectory: true)
        issues = document.validate()
        if let first = document.readingOrder.first ?? resources.first(where: \.isEditable) { selectResource(first.id) }
        if let saved = positionFile.latest, document.readingOrder.contains(where: { $0.id == saved.chapter }) {
            readingPosition = saved
            readerPath = saved.chapter
        }
        isDirty = false
    }

    /// WebKit sends only a chapter URL from the active private preview. Store
    /// its stable EPUB path, never the temporary extraction URL or a page index.
    func recordReadingPosition(_ source: URL, _ anchor: ReaderTextAnchor) {
        guard source.isFileURL,
              let chapter = previewChapters[source.standardizedFileURL.path] ?? previewChapters[canonicalBookPath(source)] else { return }
        let position = ReaderPosition(chapter: chapter, anchor: anchor)
        guard readingPosition != position else { positionFile.noteRecent(); return }
        readingPosition = position
        // An unsaved XHTML edit may introduce a passage or even a chapter
        // path that does not exist in the book on disk.
        if changedResourceIDs.contains(chapter) || chapterRenames.contains(where: { $0.new == chapter }) {
            draftPosition = position
        } else {
            draftPosition = nil
            positionFile.record(position)
        }
    }

    /// Use only validated preview URLs and the current committed edition.
    /// Unsaved XHTML edits never create annotations in the on-disk edition.
    @discardableResult
    func addAnnotation(kind: ReaderAnnotationKind, selection: ReaderSelection? = nil, note: String = "") -> Bool {
        guard !isDirty else { errorMessage = L("Сначала сохраните изменения книги."); return false }
        let position: ReaderPosition
        let quote: String
        if let selection {
            guard let chapter = previewChapters[selection.source.standardizedFileURL.path] ?? previewChapters[canonicalBookPath(selection.source)] else { return false }
            position = ReaderPosition(chapter: chapter, anchor: selection.anchor)
            quote = selection.quote
        } else {
            guard let current = readingPosition, current.chapter == readerPath else { return false }
            position = current
            quote = ""
        }
        let item = ReaderAnnotation(kind: kind, position: position, quote: quote,
                                    note: note.trimmingCharacters(in: .whitespacesAndNewlines))
        return saveAnnotations(positionFile.annotations + [item])
    }

    @discardableResult
    func editAnnotation(_ id: UUID, note: String) -> Bool {
        var values = positionFile.annotations
        guard let index = values.firstIndex(where: { $0.id == id }), values[index].kind == .note else { return false }
        values[index].note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return saveAnnotations(values)
    }

    func removeAnnotation(_ id: UUID) {
        _ = saveAnnotations(positionFile.annotations.filter { $0.id != id })
    }

    private func saveAnnotations(_ values: [ReaderAnnotation]) -> Bool {
        guard positionFile.updateAnnotations(values) else {
            errorMessage = L("Не удалось сохранить пометки. Проверьте объём текста и доступ к данным Folio.")
            return false
        }
        return true
    }

    /// Search indexes normalized text rather than DOM offsets; open the exact
    /// reading-order document, not a possibly incorrect character anchor.
    @discardableResult
    func jumpToSearchChapter(_ chapter: String) -> Bool {
        guard document.readingOrder.contains(where: { $0.id == chapter }) else { return false }
        readerPath = chapter
        readerFragment = nil
        readingPosition = nil
        return true
    }

    @discardableResult
    func jumpToAnnotation(_ annotation: ReaderAnnotation) -> Bool {
        guard document.readingOrder.contains(where: { $0.id == annotation.position.chapter }) else {
            errorMessage = L("Глава этой пометки отсутствует в книге.")
            return false
        }
        readingPosition = annotation.position
        readerPath = annotation.position.chapter
        readerFragment = nil
        return true
    }

    private func commitReadingPosition() {
        if !chapterRenames.isEmpty {
            var annotations = positionFile.annotations
            for index in annotations.indices {
                for rename in chapterRenames where annotations[index].position.chapter == rename.old {
                    annotations[index].position = ReaderPosition(chapter: rename.new, anchor: annotations[index].position.anchor)
                }
            }
            _ = saveAnnotations(annotations)
        }
        if let draftPosition {
            positionFile.record(draftPosition)
        } else if var saved = positionFile.latest {
            for rename in chapterRenames where saved.chapter == rename.old {
                saved = ReaderPosition(chapter: rename.new, anchor: saved.anchor)
            }
            positionFile.record(saved)
        }
    }

    deinit { if let root = previewRootURL { try? FileManager.default.removeItem(at: root) } }

    nonisolated static func fingerprint(_ url: URL, checkCancellation: () throws -> Void = {}) throws -> String {
        try checkCancellation()
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while true {
            try checkCancellation()
            guard let data = try handle.read(upToCount: 1_048_576), !data.isEmpty else { break }
            try checkCancellation()
            hash.update(data: data)
        }
        try checkCancellation()
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func selectResource(_ path: String) {
        do {
            try commitSourceThrowing()
            guard let resource = resources.first(where: { $0.id == path }) else { return }
            let text = resource.isEditable ? try document.text(for: path) : ""
            loading = true
            if selectedResource != path { sourceJumpLine = nil; sourceJumpColumn = nil }
            selectedResource = path
            sourceText = text
            loadedSource = text
            loading = false
            updatePreview()
        } catch { errorMessage = L(error.localizedDescription) }
    }

    func commitSourceThrowing() throws {
        if let path = selectedResource, sourceText != loadedSource {
            try document.updateText(sourceText, for: path)
            changedResourceIDs.insert(path)
            loadedSource = sourceText
            issues = document.validate()
        }
    }

    func commitSource() {
        do { try commitSourceThrowing() } catch { errorMessage = L(error.localizedDescription) }
    }

    func validateDraft() {
        do {
            try commitSourceThrowing()
            try document.updateMetadata(metadata)
            issues = document.validate()
        } catch { issues = [error.localizedDescription] }
    }

    func optimizeCurrent() {
        guard let resource = resources.first(where: { $0.id == selectedResource && $0.isEditable }) else { return }
        previewFormatting([resource])
    }

    func optimizeAll() {
        previewFormatting(resources.filter(\.isEditable))
    }

    private func previewFormatting(_ targets: [EPUBResource]) {
        optimizationPreview = nil
        errorMessage = nil
        do {
            guard document.allowsAutomaticFormatting else { throw FolioError.message(L("Форматирование EPUB с цифровой подписью недоступно.")) }
            var changes: [ResourceChange] = []
            var previewBytes = 0
            var considered = Set<String>()
            for resource in targets {
                guard considered.insert(resource.id).inserted,
                      let stored = try? document.text(for: resource.id),
                      let bytes = try? document.data(for: resource.id) else { continue }
                // Never turn a formatting operation into a silent encoding conversion.
                // UTF-16 or a non-roundtrippable source remains available for manual editing.
                guard bytes == Data(stored.utf8) else { continue }
                let text = selectedResource == resource.id ? sourceText : stored
                let optimized = EPUBOptimizer.optimize(text, mediaType: resource.mediaType)
                guard optimized != text else { continue }
                previewBytes += text.utf8.count + optimized.utf8.count
                guard previewBytes <= 16 * 1024 * 1024 else {
                    throw FolioError.message(L("Слишком большой объём форматирования. Обработайте отдельные файлы."))
                }
                changes.append(ResourceChange(path: resource.id, before: text, after: optimized))
            }
            // In particular, do not commit an unsaved source draft, modify dirty
            // flags, reset an existing undo batch or write an EPUB during preview.
            optimizationPreview = changes
        } catch { errorMessage = L(error.localizedDescription) }
    }

    func cancelOptimizationPreview() {
        optimizationPreview = nil
    }

    @discardableResult
    func applyOptimizationPreview() -> Bool {
        guard let changes = optimizationPreview, !changes.isEmpty else { return false }
        do {
            // Validate against the live draft, including edits made since preview.
            // A stale plan never clobbers a modified resource.
            for change in changes {
                let live: String
                if selectedResource == change.path { live = sourceText }
                else { live = try document.text(for: change.path) }
                guard live.utf8.elementsEqual(change.before.utf8) else {
                    throw FolioError.message(L("Файл изменён после предпросмотра. Повторите форматирование."))
                }
            }
            try commitSourceThrowing()
            for change in changes {
                guard try document.text(for: change.path).utf8.elementsEqual(change.before.utf8) else {
                    throw FolioError.message(L("Файл изменён после предпросмотра. Повторите форматирование."))
                }
            }
            let previousMarkers = changedResourceIDs
            let previousDirty = isDirty
            let previousMetadata = metadata
            let previousCover = coverData
            try document.replaceTextBatch(changes.map { (path: $0.path, text: $0.after) })
            optimizationChanges = changes
            optimizationPreview = nil
            preOptimizationChangedIDs = previousMarkers
            preOptimizationWasDirty = previousDirty
            preOptimizationMetadata = previousMetadata
            preOptimizationCover = previousCover
            optimizationMessage = LFormat("Изменено файлов: %d", changes.count)
            changedResourceIDs.formUnion(changes.map(\.path))
            try reloadFormattedSource()
            isDirty = true
            issues = document.validate()
            updatePreview()
            return true
        } catch {
            loading = false
            optimizationPreview = nil
            errorMessage = L(error.localizedDescription)
            return false
        }
    }

    private func reloadFormattedSource() throws {
        if let path = selectedResource, resources.contains(where: { $0.id == path && $0.isEditable }) {
            loading = true
            sourceText = try document.text(for: path)
            loadedSource = sourceText
            loading = false
        }
    }

    func undoOptimization() {
        do {
            guard !optimizationChanges.isEmpty else { return }
            for change in optimizationChanges {
                let live: String
                if selectedResource == change.path { live = sourceText }
                else { live = try document.text(for: change.path) }
                guard live.utf8.elementsEqual(change.after.utf8) else {
                    throw FolioError.message(L("После оптимизации файл был отредактирован. Отмена оптимизации могла бы удалить эти правки."))
                }
            }
            try commitSourceThrowing()
            for change in optimizationChanges {
                guard try document.text(for: change.path).utf8.elementsEqual(change.after.utf8) else {
                    throw FolioError.message(L("После оптимизации файл был отредактирован. Отмена оптимизации могла бы удалить эти правки."))
                }
            }
            try document.replaceTextBatch(optimizationChanges.map { (path: $0.path, text: $0.before) })
            changedResourceIDs.subtract(optimizationChanges.map(\.path))
            changedResourceIDs.formUnion(preOptimizationChangedIDs)
            // Preserve any other draft changes; only a formatting-only batch can
            // return a previously clean editor to the clean state.
            let restoredClean = !preOptimizationWasDirty && changedResourceIDs.isEmpty &&
                metadata == preOptimizationMetadata && coverData == preOptimizationCover
            optimizationChanges = []
            optimizationPreview = nil
            optimizationMessage = L("Оптимизация отменена.")
            preOptimizationMetadata = nil
            preOptimizationCover = nil
            try reloadFormattedSource()
            if restoredClean { isDirty = false }
            issues = document.validate()
            updatePreview()
        } catch { loading = false; errorMessage = L(error.localizedDescription) }
    }

    func resourceData(_ path: String) -> Data? { try? document.data(for: path) }

    func resourceDeletionChanges(_ path: String) -> [String]? {
        do {
            try commitSourceThrowing()
            return try document.resourceDeletionChanges(for: path)
        } catch { errorMessage = L(error.localizedDescription); return nil }
    }

    @discardableResult
    func deleteResource(_ path: String) -> Bool {
        do {
            try commitSourceThrowing()
            let oldResources = resources.map(\.id)
            let oldReadingOrder = document.readingOrder.map(\.id)
            let selectedIndex = oldResources.firstIndex(of: path) ?? 0
            let readingIndex = oldReadingOrder.firstIndex(of: path) ?? 0
            let changes = try document.deleteResource(path: path)
            let remaining = resources
            let nextSelection = selectedResource == path
                ? (remaining.isEmpty ? nil : remaining[min(selectedIndex, remaining.count - 1)].id)
                : selectedResource
            loading = true
            selectedResource = nextSelection
            if let selected = remaining.first(where: { $0.id == nextSelection }), selected.isEditable {
                sourceText = try document.text(for: selected.id)
            } else { sourceText = "" }
            loadedSource = sourceText
            loading = false
            if readerPath == path {
                let reading = document.readingOrder
                readerPath = reading.isEmpty ? "" : reading[min(readingIndex, reading.count - 1)].id
                readerFragment = nil
            }
            changedResourceIDs.remove(path)
            changedResourceIDs.formUnion(changes.filter { $0 != path })
            optimizationChanges = []
            optimizationPreview = nil
            coverData = document.coverData
            isDirty = true
            issues = document.validate()
            updatePreview()
            return true
        } catch { loading = false; errorMessage = L(error.localizedDescription); return false }
    }

    func renameResource(_ path: String, to newName: String) {
        do {
            try commitSourceThrowing()
            let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !name.contains("/"), !name.contains("\\"), name != ".", name != ".." else {
                throw FolioError.message(L("Укажите имя файла без пути и разделителей папок."))
            }
            let parent = (path as NSString).deletingLastPathComponent
            let destination = parent.isEmpty ? name : parent + "/" + name
            let changes = try document.renameResource(from: path, to: destination)
            guard !changes.isEmpty else { return }
            changedResourceIDs.remove(path)
            changedResourceIDs.formUnion(changes.filter { $0 != path })
            if readerPath == path { readerPath = destination }
            if document.readingOrder.contains(where: { $0.id == destination }) {
                chapterRenames.append((path, destination))
                if let position = readingPosition, position.chapter == path {
                    readingPosition = ReaderPosition(chapter: destination, anchor: position.anchor)
                    if draftPosition != nil { draftPosition = readingPosition }
                }
            }
            optimizationChanges = []
            optimizationPreview = nil
            isDirty = true
            let selected = selectedResource == path ? destination : selectedResource
            if let selected, let resource = resources.first(where: { $0.id == selected }) {
                let text = resource.isEditable ? try document.text(for: selected) : ""
                loading = true
                selectedResource = selected
                sourceText = text
                loadedSource = text
                loading = false
            }
            issues = document.validate()
            updatePreview()
        } catch { loading = false; errorMessage = L(error.localizedDescription) }
    }

    func chooseCover() {
        let panel = NSOpenPanel()
        panel.title = L("Выбрать обложку")
        panel.allowedContentTypes = [.jpeg, .png]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { setCover(try Data(contentsOf: url)) } catch { errorMessage = L(error.localizedDescription) }
    }

    func setCover(_ data: Data) {
        do {
            guard NSImage(data: data) != nil else { throw FolioError.message(L("Файл не является изображением.")) }
            try commitSourceThrowing()
            try document.setCover(data: data)
            if let path = selectedResource, resources.contains(where: { $0.id == path && $0.isEditable }) {
                let current = try document.text(for: path)
                loading = true
                sourceText = current
                loadedSource = current
                loading = false
            }
            coverData = document.coverData
            isDirty = true
            updatePreview()
        } catch { loading = false; errorMessage = L(error.localizedDescription) }
    }

    func apply(_ candidate: MetadataCandidate) {
        let incoming = candidate.metadata
        if !incoming.title.isEmpty { metadata.title = incoming.title }
        if !incoming.authors.isEmpty { metadata.authors = incoming.authors }
        if !incoming.publicationYear.isEmpty { metadata.publicationYear = incoming.publicationYear }
        if !incoming.language.isEmpty { metadata.language = incoming.language }
        if !incoming.publisher.isEmpty { metadata.publisher = incoming.publisher }
        if !incoming.identifier.isEmpty { metadata.identifier = incoming.identifier }
        if !incoming.description.isEmpty { metadata.description = incoming.description }
        if !incoming.subjects.isEmpty { metadata.subjects = incoming.subjects }
        if !incoming.series.isEmpty { metadata.series = incoming.series; metadata.seriesIndex = incoming.seriesIndex }
    }

    func updatePreview() {
        do {
            try commitSourceThrowing()
            guard let root = previewRootURL else { return }
            if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
            try document.extractPreview(to: root)
            let resolvedRoot = root.resolvingSymlinksInPath()
            previewChapters.removeAll(keepingCapacity: true)
            for chapter in document.readingOrder {
                for base in [root, resolvedRoot] {
                    previewChapters[base.appendingPathComponent(chapter.id).standardizedFileURL.path] = chapter.id
                }
            }
            let path = resources.first(where: { $0.id == selectedResource && $0.mediaType.contains("html") })?.id ?? document.readingOrder.first?.id
            previewURL = path.map { root.appendingPathComponent($0) }
            previewRevision += 1
        } catch { errorMessage = L(error.localizedDescription) }
    }

    func backupOriginal() throws {
        let support: URL
        if let testDirectory = ProcessInfo.processInfo.environment["FOLIO_DATA_DIRECTORY"] {
            support = URL(fileURLWithPath: testDirectory, isDirectory: true)
        } else {
            support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        }
        let folder = support.appendingPathComponent("Folio/Backups", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let backup = folder.appendingPathComponent("\(originalFingerprint).epub")
        if !FileManager.default.fileExists(atPath: backup.path) { try FileManager.default.copyItem(at: originalURL, to: backup) }
    }
}
