import Combine
import CryptoKit
import Foundation

/// Editors of the same file share a destination, so an open reader follows a
/// confirmed rename made in a different tab. Each reader keeps its own cursor.
@MainActor
final class ReadingPositionFile: ObservableObject {
    private static let files = NSMapTable<NSString, ReadingPositionFile>.strongToWeakObjects()
    private static let writer = DispatchQueue(label: "com.zel0th.Folio.reading-positions", qos: .utility)
    private var url: URL
    private var bookURL: URL
    private var fingerprint: String
    @Published private(set) var annotations: [ReaderAnnotation] = []
    @Published private(set) var annotationStorageError = false
    private(set) var latest: ReaderPosition?

    private static var support: URL {
         ProcessInfo.processInfo.environment["FOLIO_DATA_DIRECTORY"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        } ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }
    private static func location(for book: URL, fingerprint: String) -> URL {
        // Names, titles and OPF identifiers can all coincide across editions.
        let key = canonicalBookPath(book) + "\0" + fingerprint
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return support.appendingPathComponent("Folio/ReadingPositions/v1", isDirectory: true)
            .appendingPathComponent(digest + ".plist")
    }

    static func open(_ book: URL, fingerprint: String) -> ReadingPositionFile {
        let url = location(for: book, fingerprint: fingerprint)
        if let existing = files.object(forKey: url.path as NSString) { return existing }
        let file = ReadingPositionFile(url: url, book: book, fingerprint: fingerprint)
        files.setObject(file, forKey: url.path as NSString)
        return file
    }

    private init(url: URL, book: URL, fingerprint: String) {
        self.url = url
        bookURL = book
        self.fingerprint = fingerprint
        latest = Self.writer.sync {
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 32_768,
                  let data = try? Data(contentsOf: url),
                  let position = try? PropertyListDecoder().decode(ReaderPosition.self, from: data),
                  position.anchor.isValid else { return nil }
            return position
        }
        let annotationPath = Self.annotationURL(for: url)
        if let loaded = Self.writer.sync(execute: { Self.readAnnotations(at: annotationPath) }) { annotations = loaded }
        else { annotationStorageError = true }
    }

    func record(_ position: ReaderPosition) {
        guard latest != position else { noteRecent(); return }
        latest = position
        let destination = url
        Self.writer.async { Self.write(position, to: destination) }
        noteRecent()
    }

    /// Called only after Folio has successfully saved/moved this exact EPUB.
    /// Never infer transfers by scanning for a matching title or identifier.
    func move(to book: URL, fingerprint: String) {
        let destination = Self.location(for: book, fingerprint: fingerprint)
        guard destination != url else { return }
        let old = url
        let oldBook = bookURL
        bookURL = book
        self.fingerprint = fingerprint
        Self.files.removeObject(forKey: old.path as NSString)
        url = destination
        Self.files.setObject(self, forKey: destination.path as NSString)
        let savedAnnotations = annotations, savedPosition = latest
        let shouldFlag = annotationStorageError
        let oldAnnotationPath = Self.annotationURL(for: old), newAnnotationPath = Self.annotationURL(for: destination)
        let merged = Self.writer.sync { () -> ([ReaderAnnotation], Bool) in
            let oldAnnotations = oldAnnotationPath, newAnnotations = newAnnotationPath
            let destinationValues = Self.readAnnotations(at: newAnnotations)
            var combined = destinationValues ?? []
            var ids = Set(combined.map(\.id))
            combined += savedAnnotations.filter { ids.insert($0.id).inserted }
            let transferred = !shouldFlag && destinationValues != nil &&
                (savedAnnotations.isEmpty || Self.writeAnnotations(combined, to: newAnnotations))
            if transferred && !savedAnnotations.isEmpty { try? FileManager.default.removeItem(at: oldAnnotations) }
            if let position = savedPosition, Self.write(position, to: destination) {
                try? FileManager.default.removeItem(at: old)
            }
            return (combined, transferred)
        }
        annotations = merged.0
        annotationStorageError = !merged.1
        if latest != nil {
            Self.removeRecent(book: oldBook)
            lastRecentWrite = .distantPast
            noteRecent()
        }
    }


    private static func annotationURL(for positionURL: URL) -> URL {
        support.appendingPathComponent("Folio/ReadingAnnotations/v1", isDirectory: true)
            .appendingPathComponent(positionURL.lastPathComponent)
    }

    private nonisolated static func readAnnotations(at url: URL) -> [ReaderAnnotation]? {
        if !FileManager.default.fileExists(atPath: url.path) { return [] }
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 16 * 1024 * 1024,
              let data = try? Data(contentsOf: url),
              let values = try? PropertyListDecoder().decode([ReaderAnnotation].self, from: data),
              values.allSatisfy(\.isValid), Set(values.map(\.id)).count == values.count else { return nil }
        return values
    }

    private nonisolated static func writeAnnotations(_ values: [ReaderAnnotation], to file: URL) -> Bool {
        do {
            let data = try PropertyListEncoder().encode(values)
            guard data.count <= 16 * 1024 * 1024 else { return false }
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try data.write(to: file, options: .atomic)
            return true
        } catch { return false }
    }

    @discardableResult
    func updateAnnotations(_ values: [ReaderAnnotation]) -> Bool {
        guard !annotationStorageError, values.count <= 2000, values.allSatisfy(\.isValid),
              Set(values.map(\.id)).count == values.count else { return false }
        let file = Self.annotationURL(for: url)
        guard Self.writer.sync(execute: { Self.writeAnnotations(values, to: file) }) else { return false }
        annotations = values
        return true
    }

    // The compact recent index is advisory. On open the full EPUB fingerprint
    // and exact sidecar key still decide whether a position belongs to this book.
    private struct Recent: Codable, Sendable {
        let path: String
        let fingerprint: String
        let size: Int
        let modified: Date
        let date: Date
    }
    private var lastRecentWrite = Date.distantPast
    static let didChangeRecent = Notification.Name("FolioReadingRecentChanged")
    private static var recentURL: URL { support.appendingPathComponent("Folio/ReadingPositions/recent.plist") }
    private nonisolated static func readRecents(from file: URL) -> [Recent] {
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 1_048_576,
              let bytes = try? Data(contentsOf: file) else { return [] }
        return (try? PropertyListDecoder().decode([Recent].self, from: bytes)) ?? []
    }
    private nonisolated static func writeRecents(_ records: [Recent], file: URL) {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try PropertyListEncoder().encode(records).write(to: file, options: .atomic)
        } catch { NSLog("Folio could not save its local recent-reading index.") }
    }
    private static func removeRecent(book: URL) {
        let file = recentURL
        let path = canonicalBookPath(book)
        writer.sync { writeRecents(readRecents(from: file).filter { $0.path != path }, file: file) }
    }
    func noteRecent() {
        let now = Date()
        guard latest != nil, now.timeIntervalSince(lastRecentWrite) >= 30,
              let stamp = try? bookURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = stamp.fileSize, let modified = stamp.contentModificationDate else { return }
        lastRecentWrite = now
        let file = Self.recentURL
        let notification = Self.didChangeRecent
        let entry = Recent(path: canonicalBookPath(bookURL), fingerprint: fingerprint, size: size, modified: modified, date: now)
        Self.writer.async {
            var records = Self.readRecents(from: file).filter { $0.path != entry.path }
            records.insert(entry, at: 0)
            Self.writeRecents(Array(records.prefix(100)), file: file)
            DispatchQueue.main.async { NotificationCenter.default.post(name: notification, object: nil) }
        }
    }

    static func recentBooks(in books: [BookItem]) -> [BookItem] {
        let file = recentURL
        let recent = writer.sync { Self.readRecents(from: file) }
        var folders: [URL: String] = [:]
        let byPath = Dictionary(books.map { book -> (String, BookItem) in
            let parent = book.id.deletingLastPathComponent()
            let directory = folders[parent] ?? canonicalBookPath(parent)
            folders[parent] = directory
            let path = URL(fileURLWithPath: directory, isDirectory: true)
                .appendingPathComponent(book.id.lastPathComponent).path.precomposedStringWithCanonicalMapping
            return (path, book)
        }, uniquingKeysWith: { first, _ in first })
        return Array(recent.sorted { $0.date > $1.date }.compactMap { entry -> BookItem? in
            guard let book = byPath[entry.path], Int64(entry.size) == book.fileSize,
                  let stamp = try? book.id.resourceValues(forKeys: [.contentModificationDateKey]),
                  stamp.contentModificationDate == entry.modified else { return nil }
            return book
        }.prefix(12))
    }

    static func flush() { writer.sync {} }

    @discardableResult
    private nonisolated static func write(_ position: ReaderPosition, to file: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try PropertyListEncoder().encode(position).write(to: file, options: .atomic)
            return true
        } catch {
            NSLog("Folio could not save the local reading position (%ld).", (error as NSError).code)
            return false
        }
    }
}
