import Foundation
import Combine
import FolioCore

enum BatchMetadataField: String, CaseIterable, Identifiable, Sendable {
    case authors, series, publicationYear, publisher, language, subjects
    var id: String { rawValue }
    var title: String {
        switch self {
        case .authors: return "Авторы"
        case .series: return "Цикл"
        case .publicationYear: return "Год"
        case .publisher: return "Издательство"
        case .language: return "Язык"
        case .subjects: return "Жанры"
        }
    }
    var coreField: BookMetadataField {
        switch self {
        case .authors: return .authors
        case .series: return .series
        case .publicationYear: return .publicationYear
        case .publisher: return .publisher
        case .language: return .language
        case .subjects: return .subjects
        }
    }
    func value(_ metadata: BookMetadata) -> String {
        switch self {
        case .authors: return metadata.authors.joined(separator: "; ")
        case .series: return metadata.series
        case .publicationYear: return metadata.publicationYear
        case .publisher: return metadata.publisher
        case .language: return metadata.language
        case .subjects: return metadata.subjects.joined(separator: "; ")
        }
    }
    func set(_ value: String, in metadata: inout BookMetadata) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let list = trimmed.split(separator: ";").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        switch self {
        case .authors: metadata.authors = list
        case .series:
            if metadata.series != trimmed { metadata.seriesIndex = "" }
            metadata.series = trimmed
        case .publicationYear:
            guard trimmed.isEmpty || (trimmed.count == 4 && trimmed.allSatisfy(\.isNumber)) else {
                throw FolioError.message(L("Год должен содержать четыре цифры или оставаться пустым."))
            }
            metadata.publicationYear = trimmed
        case .publisher: metadata.publisher = trimmed
        case .language: metadata.language = trimmed
        case .subjects: metadata.subjects = list
        }
    }
}

struct BatchMetadataPlan: Sendable {
    struct Item: Identifiable, Sendable {
        var id: URL { source }
        let source: URL
        let target: URL
        let before: BookMetadata
        let after: BookMetadata
        let fingerprint: String
    }
    let fields: [BatchMetadataField]
    let items: [Item]
}

struct DuplicateGroup: Identifiable, Sendable {
    enum Kind: String, Sendable, Equatable { case exact, probable }
    let kind: Kind
    let books: [BookItem]
    let id: String

    init(kind: Kind, books: [BookItem]) {
        self.kind = kind
        self.books = books
        // Compute the original stable sort key once, off the UI thread.
        id = kind.rawValue + "\u{1f}" + books.map { $0.id.path }.joined(separator: "\u{1f}")
    }
}

enum LibraryMaintenance {
    static func destinationKey(_ url: URL) -> String {
        canonicalBookPath(url).precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func requireRegularEPUB(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard url.pathExtension.lowercased() == "epub", values.isRegularFile == true, values.isSymbolicLink != true else {
            throw FolioError.message(LFormat("Недоступный файл EPUB: %@", url.lastPathComponent))
        }
    }

    static func preview(_ books: [BookItem], changes: [BatchMetadataField: String]) throws -> BatchMetadataPlan {
        let files = books.sorted { $0.id.path < $1.id.path }
        let fields = BatchMetadataField.allCases.filter { changes[$0] != nil }
        var items: [BatchMetadataPlan.Item] = []
        for book in files {
            try requireRegularEPUB(book.id)
            let fingerprint = try BookEditor.fingerprint(book.id)
            let document = try EPUBDocument(url: book.id)
            let actual = document.metadata
            guard actual == book.metadata, try BookEditor.fingerprint(book.id) == fingerprint else {
                throw FolioError.message(LFormat("Файл изменился после обновления библиотеки: %@", book.id.lastPathComponent))
            }
            var after = actual
            for field in fields { if let value = changes[field] { try field.set(value, in: &after) } }
            guard after != actual else { continue }
            // The independent EPUB writer may normalize required fields.
            // Show the actual values that would be serialized and reject
            // any change to a field not explicitly selected.
            try document.updateMetadata(after, fields: Set(fields.map(\.coreField)))
            after = document.metadata
            var untouched = actual
            for field in fields {
                switch field {
                case .authors: untouched.authors = after.authors
                case .series: untouched.series = after.series; untouched.seriesIndex = after.seriesIndex
                case .publicationYear: untouched.publicationYear = after.publicationYear
                case .publisher: untouched.publisher = after.publisher
                case .language: untouched.language = after.language
                case .subjects: untouched.subjects = after.subjects
                }
            }
            guard untouched == after else {
                throw FolioError.message(LFormat("Не выбранные поля книги изменились бы при сохранении: %@", book.id.lastPathComponent))
            }
            guard after != actual else { continue }
            let target = book.id.deletingLastPathComponent().appendingPathComponent(BookNaming.filename(for: after))
            items.append(BatchMetadataPlan.Item(source: book.id, target: target, before: actual, after: after, fingerprint: fingerprint))
        }
        var destinations = Set<String>()
        for item in items {
            guard destinations.insert(destinationKey(item.target)).inserted else {
                throw FolioError.message(LFormat("Имя уже занято: %@. Измените метаданные; другая книга не будет перезаписана.", item.target.lastPathComponent))
            }
            if !sameBookURL(item.target, item.source) {
                let siblingKeys = try FileManager.default.contentsOfDirectory(at: item.target.deletingLastPathComponent(),
                    includingPropertiesForKeys: nil).map(destinationKey)
                guard !siblingKeys.contains(destinationKey(item.target)) else {
                    throw FolioError.message(LFormat("Имя уже занято: %@. Измените метаданные; другая книга не будет перезаписана.", item.target.lastPathComponent))
                }
            }
        }
        return BatchMetadataPlan(fields: fields, items: items)
    }

    /// Every item is revalidated after preview. Existing files are never replaced
    /// by a different book; the original edition has a verified backup.
    static func verify(_ item: BatchMetadataPlan.Item) throws {
        try requireRegularEPUB(item.source)
        guard try BookEditor.fingerprint(item.source) == item.fingerprint else {
            throw FolioError.message(LFormat("Файл изменился после обновления библиотеки: %@", item.source.lastPathComponent))
        }
        if !sameBookURL(item.target, item.source) {
            let siblings = try FileManager.default.contentsOfDirectory(at: item.target.deletingLastPathComponent(),
                includingPropertiesForKeys: nil)
            guard !siblings.map(destinationKey).contains(destinationKey(item.target)) else {
                throw FolioError.message(LFormat("Имя уже занято: %@. Измените метаданные; другая книга не будет перезаписана.", item.target.lastPathComponent))
            }
        }
    }

    static func duplicateGroups(_ books: [BookItem],
        checkCancellation: () throws -> Void = { try Task.checkCancellation() },
        onProgress: (DuplicateScanProgress) -> Void = { _ in }) throws -> [DuplicateGroup] {
        try checkCancellation()
        let active = books.sorted { $0.id.path < $1.id.path }
        var lastUpdate: UInt64 = 0
        func progress(_ phase: DuplicateScanProgress.Phase, _ completed: Int, _ total: Int) {
            let now = DispatchTime.now().uptimeNanoseconds
            // Never enqueue one UI graph update per book in a large collection.
            if completed == 0 || completed == total || now - lastUpdate >= 150_000_000 {
                lastUpdate = now
                onProgress(DuplicateScanProgress(phase: phase, completed: completed, total: total))
            }
        }

        progress(.validating, 0, active.count)
        var bySize: [Int64: [BookItem]] = [:]
        for (index, book) in active.enumerated() {
            try checkCancellation()
            try requireRegularEPUB(URL(fileURLWithPath: book.id.path))
            guard Int64(try URL(fileURLWithPath: book.id.path).resourceValues(forKeys: [.fileSizeKey]).fileSize ?? -1) == book.fileSize else {
                throw FolioError.message(LFormat("Файл изменился после обновления библиотеки: %@", book.id.lastPathComponent))
            }
            bySize[book.fileSize, default: []].append(book)
            progress(.validating, index + 1, active.count)
        }
        var result: [DuplicateGroup] = []
        var exactGroupByURL: [URL: Int] = [:]
        // Only size collisions need a streaming full SHA-256; equal titles
        // alone are not treated as byte-identical files.
        let hashTotal = bySize.values.reduce(0) { $0 + ($1.count > 1 ? $1.count : 0) }
        var hashed = 0
        progress(.hashing, 0, hashTotal)
        for sameSize in bySize.values where sameSize.count > 1 {
            try checkCancellation()
            var byDigest: [String: [BookItem]] = [:]
            for book in sameSize {
                try checkCancellation()
                try requireRegularEPUB(URL(fileURLWithPath: book.id.path))
                let before = try URL(fileURLWithPath: book.id.path).resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                let digest = try BookEditor.fingerprint(book.id, checkCancellation: checkCancellation)
                // Resource values on the original URL may be cached. Fetch
                // them via a fresh URL to check for a change during hashing.
                let after = try URL(fileURLWithPath: book.id.path).resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey])
                guard after.isRegularFile == true, after.isSymbolicLink != true, before.fileSize == after.fileSize, before.contentModificationDate == after.contentModificationDate,
                      Int64(after.fileSize ?? -1) == book.fileSize else {
                    throw FolioError.message(LFormat("Файл изменился после обновления библиотеки: %@", book.id.lastPathComponent))
                }
                byDigest[digest, default: []].append(book)
                hashed += 1
                progress(.hashing, hashed, hashTotal)
            }
            for group in byDigest.values where group.count > 1 {
                try checkCancellation()
                let index = result.count
                for book in group { exactGroupByURL[book.id] = index }
                result.append(DuplicateGroup(kind: .exact, books: group))
            }
        }

        let normalized: (String) -> String = { value in
            value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        }
        progress(.metadata, 0, active.count)
        var metadataGroups: [String: [BookItem]] = [:]
        for (index, book) in active.enumerated() {
            try checkCancellation()
            let title = normalized(book.metadata.title)
            let authors = book.metadata.authors.map(normalized).filter { !$0.isEmpty }.sorted()
            if !title.isEmpty, !authors.isEmpty {
                let key = ([title] + authors).joined(separator: "\u{1f}")
                metadataGroups[key, default: []].append(book)
            }
            progress(.metadata, index + 1, active.count)
        }
        progress(.grouping, 0, metadataGroups.count)
        var grouped = 0
        for group in metadataGroups.values {
            try checkCancellation()
            if group.count > 1 {
                // Previous code walked every exact component and constructed
                // a fresh Set for each possible group. One membership index
                // gives the same subset decision in linear total work.
                let exact = group.first.flatMap { exactGroupByURL[$0.id] }
                let alreadyExact = exact.map { index in
                    group.allSatisfy { exactGroupByURL[$0.id] == index }
                } ?? false
                if !alreadyExact { result.append(DuplicateGroup(kind: .probable, books: group)) }
            }
            grouped += 1
            progress(.grouping, grouped, metadataGroups.count)
        }
        try checkCancellation()
        let sorted = result.sorted {
            if $0.kind != $1.kind { return $0.kind == .exact }
            return $0.id < $1.id
        }
        try checkCancellation()
        return sorted
    }
}

/// Each phase is measured separately; a small number of equal-size files may
/// be much larger in bytes than an entire catalog of unique-size files.
struct DuplicateScanProgress: Sendable, Equatable {
    enum Phase: Int, Sendable, Equatable { case validating, hashing, metadata, grouping }
    let phase: Phase
    let completed: Int
    let total: Int
}

/// The result retains the complete review, but the renderer sees at most 48
/// book rows and 48 group headings. Prefix offsets let later pages be located
/// without walking all prior groups or flattening the full result on main.
struct DuplicateReviewIndex: Sendable {
    static let pageSize = 48
    struct Row: Identifiable, Sendable {
        struct ID: Hashable, Sendable { let group: Int; let book: Int }
        enum Content: Sendable {
            case heading(DuplicateGroup.Kind, Int)
            case book(BookItem)
        }
        let id: ID
        let content: Content
    }
    struct Page: Sendable {
        let index: Int
        let rows: [Row]
    }

    let groups: [DuplicateGroup]
    private let firstRows: [Int]
    let totalRows: Int

    init(groups: [DuplicateGroup]) {
        self.groups = groups.filter { !$0.books.isEmpty }
        var offsets: [Int] = []
        var total = 0
        for group in self.groups {
            offsets.append(total)
            total += group.books.count
        }
        firstRows = offsets
        totalRows = total
    }

    var pageCount: Int { max(1, (totalRows + Self.pageSize - 1) / Self.pageSize) }

    func page(_ requested: Int) -> Page {
        let page = min(max(0, requested), pageCount - 1)
        guard totalRows > 0 else { return Page(index: page, rows: []) }
        let start = page * Self.pageSize
        let stop = min(totalRows, start + Self.pageSize)
        // The first group whose offset lies after the page's first book.
        var low = 0, high = firstRows.count
        while low < high {
            let mid = low + (high - low) / 2
            if firstRows[mid] <= start { low = mid + 1 } else { high = mid }
        }
        var groupIndex = max(0, low - 1)
        var position = start
        var rows: [Row] = []
        while position < stop {
            let group = groups[groupIndex]
            let offset = firstRows[groupIndex]
            let end = min(stop, offset + group.books.count)
            // Repeat the group heading when a long group continues on a new
            // page, so a book's exact/probable status never becomes ambiguous.
            rows.append(Row(id: .init(group: groupIndex, book: -1),
                            content: .heading(group.kind, group.books.count)))
            for i in (position - offset)..<(end - offset) {
                rows.append(Row(id: .init(group: groupIndex, book: i), content: .book(group.books[i])))
            }
            position = end
            groupIndex += 1
        }
        return Page(index: page, rows: rows)
    }
}

private final class DuplicateScanCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    func check() throws {
        lock.lock(); let stopped = cancelled; lock.unlock()
        if stopped { throw CancellationError() }
    }
}

/// One utility queue process-wide. A slow filesystem read may still wait in
/// the OS, but closing/reopening the sheet cannot create parallel hash scans.
@MainActor
final class DuplicateReviewModel: ObservableObject {
    private static let queue = DispatchQueue(label: "Folio.DuplicateReview", qos: .utility)
    @Published private(set) var result: DuplicateReviewIndex?
    @Published private(set) var progress: DuplicateScanProgress?
    @Published private(set) var isScanning = false
    @Published private(set) var isCurrent = false
    @Published private(set) var report: String?
    @Published private(set) var pageIndex = 0
    private(set) var catalogGeneration = 0
    private var generation = UUID()
    private var cancellation: DuplicateScanCancellation?
    private var started = false

    func startIfNeeded(books: [BookItem], catalogGeneration: Int = 0) {
        guard !started else { return }
        start(books: books, catalogGeneration: catalogGeneration)
    }

    func start(books: [BookItem], catalogGeneration: Int = 0) {
        stop()
        started = true
        self.catalogGeneration = catalogGeneration
        let id = generation
        let cancellation = DuplicateScanCancellation()
        self.cancellation = cancellation
        isCurrent = false
        report = nil
        progress = DuplicateScanProgress(phase: .validating, completed: 0, total: books.count)
        isScanning = true
        Self.queue.async { [weak self] in
            let outcome: Result<DuplicateReviewIndex, Error>
            do {
                let groups = try LibraryMaintenance.duplicateGroups(books, checkCancellation: cancellation.check,
                    onProgress: { [weak self] update in
                        Task { @MainActor [weak self] in
                            guard let self, self.generation == id, self.isScanning else { return }
                            if let previous = self.progress {
                                guard update.phase.rawValue > previous.phase.rawValue ||
                                    (update.phase == previous.phase && update.completed >= previous.completed) else { return }
                            }
                            self.progress = update
                        }
                    })
                try cancellation.check()
                let review = DuplicateReviewIndex(groups: groups)
                try cancellation.check()
                outcome = .success(review)
            } catch {
                outcome = .failure(error)
            }
            Task { @MainActor [weak self] in
                guard let self, self.generation == id, self.isScanning else { return }
                self.cancellation = nil
                self.progress = nil
                self.isScanning = false
                switch outcome {
                case .success(let review):
                    self.pageIndex = 0
                    self.result = review
                    self.isCurrent = true
                case .failure(let error):
                    self.report = error is CancellationError ? L("Поиск дубликатов отменён.") : L(error.localizedDescription)
                }
            }
        }
    }

    func showPage(_ index: Int) {
        guard let result else { return }
        pageIndex = min(max(0, index), result.pageCount - 1)
    }

    func cancel() {
        guard isScanning else { return }
        stop()
        report = L("Поиск дубликатов отменён.")
    }

    func invalidateCatalog() {
        stop()
        isCurrent = false
        report = L("Каталог изменился. Повторите поиск.")
    }

    func stop() {
        generation = UUID()
        cancellation?.cancel()
        cancellation = nil
        isScanning = false
        progress = nil
    }

    deinit { cancellation?.cancel() }
}
