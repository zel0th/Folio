import Foundation
import Combine
import CryptoKit
import FolioCore
import Darwin

struct LibraryTextSearchBook: Sendable {
    let url: URL
    let title: String
    let author: String
}

struct LibraryTextSearchHit: Identifiable, Sendable {
    struct ID: Hashable { let url: URL; let chapter: String }
    var id: ID { ID(url: book.url, chapter: chapter) }
    let book: LibraryTextSearchBook
    let chapter: String
    let snippet: String
    let stamp: LibraryValidationStamp
}

struct LibraryTextSearchOmission: Identifiable, Sendable {
    enum Reason: Sendable { case missing, changed, unreadable, incomplete(Int) }
    var id: URL { book.url }
    let book: LibraryTextSearchBook
    let reason: Reason
}

struct LibraryTextSearchReport: Sendable {
    var hits: [LibraryTextSearchHit] = []
    var matchCount = 0
    var searched = 0
    var cachedBooks = 0
    var omissionCount = 0
    var omissions: [LibraryTextSearchOmission] = []
    mutating func record(_ item: LibraryTextSearchOmission) {
        omissionCount += 1
        if omissions.count < 100 { omissions.append(item) }
    }
}

/// Disposable private cache. One complete or explicitly partial bounded
/// text snapshot per path and stat identity, no global in-memory index.
struct LibraryTextCache {
    static let maximumFileBytes = 16 * 1024 * 1024
    static let maximumTotalBytes = 128 * 1024 * 1024
    static let maximumFiles = 1024
    private let directory: URL
    private struct Entry: Codable {
        let version: Int
        let stamp: LibraryValidationStamp
        let index: EPUBTextIndex
    }

    init(directory: URL? = nil) {
        self.directory = directory ??
            ProcessInfo.processInfo.environment["FOLIO_TEXT_CACHE_DIRECTORY"].map { URL(fileURLWithPath: $0, isDirectory: true) } ??
            FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Folio/TextSearch/v1", isDirectory: true)
    }

    private func cacheURL(_ book: URL) -> URL {
        let key = SHA256.hash(data: Data(book.standardizedFileURL.path.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("folio-text-v1-" + key + ".plist")
    }

    private func validDirectory(create: Bool = false) -> Bool {
        let fm = FileManager.default
        do {
            if create {
                if !fm.fileExists(atPath: directory.path) {
                    try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                }
            }
            var value = stat()
            guard directory.path.withCString({ lstat($0, &value) }) == 0,
                  (value.st_mode & S_IFMT) == S_IFDIR,
                  value.st_uid == getuid() else { return false }
            if create && (value.st_mode & 0o777) != 0o700 {
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            }
            return (value.st_mode & 0o777) == 0o700 || create
        } catch { return false }
    }

    func read(book: URL, stamp: LibraryValidationStamp) -> EPUBTextIndex? {
        guard validDirectory() else { return nil }
        let file = cacheURL(book)
        guard let before = LibraryValidationStamp.read(file),
              before.size <= Int64(Self.maximumFileBytes),
              let data = try? Data(contentsOf: file), data.count <= Self.maximumFileBytes,
              let entry = try? PropertyListDecoder().decode(Entry.self, from: data),
              entry.version == 1, entry.stamp == stamp,
              entry.index.chapters.count <= 10_000, entry.index.skippedChapters >= 0,
              entry.index.chapters.allSatisfy({ $0.path.utf8.count <= 4096 }),
              entry.index.chapters.reduce(0, { $0 + $1.text.utf8.count + $1.path.utf8.count }) <= EPUBTextIndex.maximumTextBytes,
              LibraryValidationStamp.read(file) == before else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return entry.index
    }

    func store(_ index: EPUBTextIndex, book: URL, stamp: LibraryValidationStamp) {
        guard validDirectory(create: true) else { return }
        let file = cacheURL(book)
        do {
            let data = try PropertyListEncoder().encode(Entry(version: 1, stamp: stamp, index: index))
            guard data.count <= Self.maximumFileBytes else { return }
            // Never follow a symlink at a cache entry. If a valid file exists,
            // atomic replacement is safe and interrupted writes are rebuildable.
            if FileManager.default.fileExists(atPath: file.path), LibraryValidationStamp.read(file) == nil { return }
            try data.write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            trim()
        } catch { /* Disposable cache failure must not block local searching. */ }
    }

    private func isCacheEntryName(_ url: URL) -> Bool {
        let name = url.deletingPathExtension().lastPathComponent
        let prefix = "folio-text-v1-"
        let digest = name.dropFirst(prefix.count)
        return url.pathExtension == "plist" && name.hasPrefix(prefix) && digest.count == 64 &&
            digest.allSatisfy({ "0123456789abcdef".contains($0) })
    }

    private func entries() -> [(URL, Int64, Date)] {
        guard validDirectory(),
              let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else { return [] }
        return urls.compactMap { url in
            guard isCacheEntryName(url),
                  let stamp = LibraryValidationStamp.read(url) else { return nil }
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return (url, stamp.size, date)
        }
    }

    func trim() {
        let files = entries().sorted { $0.2 > $1.2 }
        var remaining = Int64(Self.maximumTotalBytes)
        for (i, file) in files.enumerated() {
            if i >= Self.maximumFiles || file.1 > remaining || file.1 > Int64(Self.maximumFileBytes) {
                try? FileManager.default.removeItem(at: file.0)
            } else { remaining -= file.1 }
        }
    }

    func clear() throws {
        var value = stat()
        if directory.path.withCString({ lstat($0, &value) }) != 0 {
            if errno == ENOENT { return }
            throw CocoaError(.fileReadNoPermission)
        }
        guard validDirectory() else { throw CocoaError(.fileReadNoPermission) }
        let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        for url in urls where isCacheEntryName(url) {
            guard LibraryValidationStamp.read(url) != nil else { throw CocoaError(.fileWriteNoPermission) }
            try FileManager.default.removeItem(at: url)
        }
    }
}

/// One serial worker across all library tabs: a user cannot accidentally
/// decompress several large books in parallel by opening search windows.
actor LibraryTextSearchEngine {
    static let shared = LibraryTextSearchEngine()
    private let cache: LibraryTextCache
    static let resultLimit = 500

    init(cache: LibraryTextCache = LibraryTextCache()) { self.cache = cache }

    static func normalizeQuery(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func isQueryTooLong(_ text: String) -> Bool {
        text.utf8.count > 4096 || normalizeQuery(text).utf8.count > 1024
    }

    static func canSearch(_ text: String) -> Bool {
        !isQueryTooLong(text) && !normalizeQuery(text).isEmpty
    }

    func search(books: [LibraryTextSearchBook], query rawQuery: String,
                progress: @Sendable (Int) -> Void = { _ in }) throws -> LibraryTextSearchReport {
        guard Self.canSearch(rawQuery) else { return LibraryTextSearchReport() }
        let query = Self.normalizeQuery(rawQuery)
        var report = LibraryTextSearchReport()
        cache.trim()
        for (number, book) in books.enumerated() {
            try Task.checkCancellation()
            do {
                guard let stamp = LibraryValidationStamp.read(book.url) else {
                    report.record(.init(book: book, reason: .missing))
                    progress(number + 1)
                    continue
                }
                // Scope extracted bytes and XML parser objects to one book.
                let (snapshot, wasCached) = try autoreleasepool { () throws -> (EPUBTextIndex, Bool) in
                    if let existing = cache.read(book: book.url, stamp: stamp) { return (existing, true) }
                    return (try EPUBDocument.makeTextIndex(url: book.url), false)
                }
                try Task.checkCancellation()
                guard LibraryValidationStamp.read(book.url) == stamp else {
                    report.record(.init(book: book, reason: .changed))
                    progress(number + 1)
                    continue
                }
                // One context per matching reading-order document; count all
                // matching chapters even when the visible result list is capped.
                var localHits: [LibraryTextSearchHit] = []
                var count = 0
                for chapter in snapshot.chapters {
                    try Task.checkCancellation()
                    guard let range = chapter.text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else { continue }
                    count += 1
                    if report.hits.count + localHits.count < Self.resultLimit {
                        let prefix = String(chapter.text[..<range.lowerBound].suffix(75))
                        let suffix = String(chapter.text[range.upperBound...].prefix(105))
                        let lead = range.lowerBound != chapter.text.startIndex ? "…" : ""
                        let tail = chapter.text[range.upperBound...].dropFirst(105).isEmpty ? "" : "…"
                        let snippet = lead + prefix + String(chapter.text[range]) + suffix + tail
                        localHits.append(.init(book: book, chapter: chapter.path, snippet: snippet, stamp: stamp))
                    }
                }
                guard LibraryValidationStamp.read(book.url) == stamp else {
                    report.record(.init(book: book, reason: .changed))
                    progress(number + 1)
                    continue
                }
                // Only write if not already cached, so a warm search scans
                // plain text instead of decompressing or rewriting EPUBs.
                if !wasCached { cache.store(snapshot, book: book.url, stamp: stamp) }
                else { report.cachedBooks += 1 }
                if snapshot.skippedChapters > 0 { report.record(.init(book: book, reason: .incomplete(snapshot.skippedChapters))) }
                report.searched += 1
                report.matchCount += count
                report.hits += localHits
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                report.record(.init(book: book, reason: .unreadable))
            }
            progress(number + 1)
        }
        try Task.checkCancellation()
        return report
    }

    func clearCache() throws { try cache.clear() }
}

@MainActor
final class LibraryTextSearchModel: ObservableObject {
    @Published private(set) var progress = 0
    @Published private(set) var isSearching = false
    @Published private(set) var report: LibraryTextSearchReport?
    @Published private(set) var cacheClearFailed = false
    @Published private(set) var isClearing = false
    private var generation = UUID()
    private var task: Task<Void, Never>?

    func start(books: [LibraryTextSearchBook], query: String) {
        cancel()
        report = nil
        progress = 0
        guard LibraryTextSearchEngine.canSearch(query) else { return }
        isSearching = true
        let id = generation
        task = Task { [weak self] in
            do {
                let report = try await LibraryTextSearchEngine.shared.search(books: books, query: query) { [weak self] count in
                    if count == books.count || count % 8 == 0 {
                        Task { @MainActor [weak self] in
                            guard let self, self.generation == id, self.isSearching else { return }
                            self.progress = max(self.progress, count)
                        }
                    }
                }
                guard !Task.isCancelled, let self, self.generation == id else { return }
                self.progress = books.count
                self.report = report
                self.isSearching = false
                self.task = nil
            } catch {
                guard let self, self.generation == id else { return }
                self.isSearching = false
                self.task = nil
            }
        }
    }

    func resetResults() {
        guard !isSearching, !isClearing else { return }
        report = nil
        progress = 0
    }

    func cancel() {
        generation = UUID()
        task?.cancel()
        task = nil
        isSearching = false
    }

    func clearCache() {
        guard !isSearching, !isClearing else { return }
        cacheClearFailed = false
        isClearing = true
        task = Task { [weak self] in
            do { try await LibraryTextSearchEngine.shared.clearCache() }
            catch { self?.cacheClearFailed = true }
            self?.isClearing = false
            self?.report = nil
            self?.task = nil
        }
    }

    deinit { task?.cancel() }
}
