import Foundation
import CryptoKit
import Darwin
import ImageIO
import FolioCore

struct BookItem: Identifiable, Sendable {
    let id: URL
    let metadata: BookMetadata
    let coverData: Data?
    let fileSize: Int64
}

struct LibraryScan: Sendable {
    var books: [BookItem] = []
    var failures: [String] = []
    var cacheHits = 0
    var parsedFiles = 0
}

/// Catalog data is disposable. The EPUB remains the source of truth and is
/// opened directly by BookEditor, independently of this cache.
actor LibraryCatalogCache {
    static let shared = LibraryCatalogCache()

    private struct FileStamp: Codable, Equatable, Sendable {
        let size: Int64
        let modificationSeconds: Int64
        let modificationNanoseconds: Int64
        let changeSeconds: Int64
        let changeNanoseconds: Int64
        let inode: UInt64
        let device: UInt64
    }

    private struct Entry: Codable, Sendable {
        let stamp: FileStamp
        let metadata: BookMetadata
        let coverData: Data?

        func book(at url: URL) -> BookItem {
            BookItem(id: url, metadata: metadata, coverData: coverData, fileSize: stamp.size)
        }
    }

    private struct Catalog: Codable, Sendable {
        let version: Int
        let folderPath: String
        var entries: [String: Entry]
    }

    private struct File: Sendable {
        let url: URL
        let stamp: FileStamp
    }

    private let directory: URL
    private var catalogs: [String: Catalog] = [:]
    private static let version = 1

    init(cacheDirectory: URL? = nil) {
        if let cacheDirectory {
            directory = cacheDirectory
        } else if let root = ProcessInfo.processInfo.environment["FOLIO_DATA_DIRECTORY"] {
            directory = URL(fileURLWithPath: root, isDirectory: true)
                .appendingPathComponent("Folio/Cache/LibraryCatalog", isDirectory: true)
        } else {
            directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Folio/LibraryCatalog", isDirectory: true)
        }
    }

    /// Returns only entries whose current on-disk identity still matches.
    /// This initial pass never opens an EPUB or decompresses its cover.
    func cachedSnapshot(in folder: URL) -> [BookItem] {
        let path = Self.path(folder)
        let catalog = catalog(for: path)
        guard let files = try? Self.files(in: folder) else { return [] }
        return Self.sorted(files.compactMap { file in
            guard let entry = catalog.entries[file.url.lastPathComponent], entry.stamp == file.stamp else { return nil }
            return entry.book(at: file.url)
        })
    }

    /// Serialized by the actor so library tabs share both the decoded index
    /// and refresh work. Only new or changed files are parsed.
    func scan(_ folder: URL) -> LibraryScan {
        let folderPath = Self.path(folder)
        let previous = catalog(for: folderPath)
        var result = LibraryScan()
        let files: [File]
        do { files = try Self.files(in: folder) }
        catch { result.failures.append(error.localizedDescription); return result }

        var entries: [String: Entry] = [:]
        var changed = false
        for file in files {
            let name = file.url.lastPathComponent
            if let entry = previous.entries[name], entry.stamp == file.stamp {
                entries[name] = entry
                result.books.append(entry.book(at: file.url))
                result.cacheHits += 1
                continue
            }
            changed = true
            do {
                // Check again after parsing: never cache metadata obtained while
                // another application was replacing or writing the EPUB.
                result.parsedFiles += 1
                let document = try EPUBDocument(url: file.url)
                let cover = Self.thumbnail(document.coverData)
                guard let after = Self.stamp(file.url), after == file.stamp else {
                    throw CocoaError(.fileReadUnknown)
                }
                let entry = Entry(stamp: after, metadata: document.metadata, coverData: cover)
                entries[name] = entry
                result.books.append(entry.book(at: file.url))
            } catch { result.failures.append("\(name): \(error.localizedDescription)") }
        }

        let updated = Catalog(version: Self.version, folderPath: folderPath, entries: entries)
        catalogs[folderPath] = updated
        if changed || previous.entries.count != entries.count { persist(updated) }
        result.books = Self.sorted(result.books)
        return result
    }

    private func catalog(for path: String) -> Catalog {
        if let catalog = catalogs[path] { return catalog }
        let url = cacheURL(for: path)
        var catalog = Catalog(version: Self.version, folderPath: path, entries: [:])
        // A corrupt, outdated or absent cache is rebuilt automatically.
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           size <= 512 * 1024 * 1024,
           let data = try? Data(contentsOf: url, options: .mappedIfSafe),
           let saved = try? PropertyListDecoder().decode(Catalog.self, from: data),
           saved.version == Self.version, saved.folderPath == path {
            catalog = saved
        }
        catalogs[path] = catalog
        return catalog
    }

    private func persist(_ catalog: Catalog) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            let data = try encoder.encode(catalog)
            try data.write(to: cacheURL(for: catalog.folderPath), options: .atomic)
        } catch {
            // Cache failures must never prevent opening the library or saving books.
        }
    }

    private func cacheURL(for path: String) -> URL {
        let digest = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(digest + ".plist")
    }

    private static func path(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path.precomposedStringWithCanonicalMapping
    }

    private static func files(in folder: URL) throws -> [File] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .filter { $0.pathExtension.lowercased() == "epub" }
            .compactMap { url in stamp(url).map { File(url: url, stamp: $0) } }
    }

    private static func stamp(_ url: URL) -> FileStamp? {
        var value = stat()
        guard url.path.withCString({ lstat($0, &value) }) == 0,
              (value.st_mode & S_IFMT) == S_IFREG else { return nil }
        return FileStamp(size: Int64(value.st_size),
                         modificationSeconds: Int64(value.st_mtimespec.tv_sec),
                         modificationNanoseconds: Int64(value.st_mtimespec.tv_nsec),
                         changeSeconds: Int64(value.st_ctimespec.tv_sec),
                         changeNanoseconds: Int64(value.st_ctimespec.tv_nsec),
                         inode: UInt64(value.st_ino), device: UInt64(value.st_dev))
    }

    private static func sorted(_ books: [BookItem]) -> [BookItem] {
        books.sorted { $0.metadata.title.localizedStandardCompare($1.metadata.title) == .orderedAscending }
    }

    private static func thumbnail(_ data: Data?) -> Data? {
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 1200,
                kCGImageSourceCreateThumbnailWithTransform: true
              ] as CFDictionary) else { return nil }
        let result = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(result, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? result as Data : nil
    }
}
