import Foundation
import CryptoKit
import Darwin
import ImageIO
import CoreGraphics
import FolioCore

struct BookItem: Identifiable, Equatable, Sendable {
    let id: URL
    let metadata: BookMetadata
    let fileSize: Int64
    private let inlineCoverData: Data?
    private let thumbnailURL: URL?

    init(id: URL, metadata: BookMetadata, coverData: Data?, fileSize: Int64) {
        self.id = id; self.metadata = metadata; self.fileSize = fileSize
        inlineCoverData = coverData; thumbnailURL = nil
    }

    fileprivate init(id: URL, metadata: BookMetadata, thumbnailURL: URL?, fileSize: Int64) {
        self.id = id; self.metadata = metadata; self.fileSize = fileSize
        inlineCoverData = nil; self.thumbnailURL = thumbnailURL
    }

    // Restoring a catalog reads metadata only. Lazy book views request the
    // small, separate thumbnail files for the books actually on screen.
    var coverData: Data? {
        inlineCoverData ?? thumbnailURL.flatMap { LibraryCoverDataCache.shared.data(at: $0) }
    }
    // A catalog thumbnail is already content-addressed. Let the renderer check
    // its decoded cache before loading or hashing compressed bytes again.
    var coverThumbnailURL: URL? { thumbnailURL }
    var inlineCoverForRendering: Data? { inlineCoverData }
}

private final class LibraryCoverDataCache: @unchecked Sendable {
    static let shared = LibraryCoverDataCache()
    private let cache = NSCache<NSURL, NSData>()
    private init() {
        cache.totalCostLimit = 32 * 1024 * 1024
        cache.countLimit = 256
    }
    func data(at url: URL) -> Data? {
        if let data = cache.object(forKey: url as NSURL) { return data as Data }
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
        guard size <= 8 * 1024 * 1024 else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == url.deletingPathExtension().lastPathComponent,
              CGImageSourceCreateWithData(data as CFData, nil) != nil else {
            // Only generated, content-addressed cache files are passed here.
            // The next scan regenerates a corrupt/missing thumbnail.
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        retainTemporarily(data, at: url)
        return data
    }
    func retainTemporarily(_ data: Data, at url: URL) {
        cache.setObject(data as NSData, forKey: url as NSURL, cost: data.count)
    }
}


// Keep downsampled decoded thumbnails at their actual display size. The
// compressed bytes remain in the existing data cache only when they are read.
// Content-addressed URLs invalidate naturally when an EPUB gets a new cover.
@MainActor final class LibraryThumbnailRenderCache {
    static let shared = LibraryThumbnailRenderCache()
    private struct Key: Hashable {
        let url: URL
        let pixelBucket: Int
    }
    private struct Entry {
        let image: CGImage
        let bytes: Int
        var lastUse: UInt64
    }
    private let maximumBytes: Int
    private let maximumEntries: Int
    private var entries: [Key: Entry] = [:]
    private var clock: UInt64 = 0
    private(set) var totalBytes: Int = 0
    var count: Int { entries.count }

    init(maximumBytes: Int = 12 * 1024 * 1024, maximumEntries: Int = 96) {
        self.maximumBytes = max(0, maximumBytes)
        self.maximumEntries = max(0, maximumEntries)
    }

    static func bucket(for maxPixel: Double) -> Int {
        let requested = maxPixel.isFinite ? max(1, min(960, maxPixel)) : 128
        return [128, 256, 512, 768, 960].first { Double($0) >= requested } ?? 960
    }

    func image(at url: URL, maxPixel: Double) -> CGImage? {
        let key = Key(url: url, pixelBucket: Self.bucket(for: maxPixel))
        clock &+= 1
        if var cached = entries[key] {
            cached.lastUse = clock
            entries[key] = cached
            return cached.image
        }
        guard let data = LibraryCoverDataCache.shared.data(at: url),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: key.pixelBucket,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        let (bytes, overflow) = image.bytesPerRow.multipliedReportingOverflow(by: image.height)
        guard !overflow, bytes > 0, bytes <= maximumBytes, maximumEntries > 0 else { return image }
        while (entries.count >= maximumEntries || totalBytes > maximumBytes - bytes),
              let oldest = entries.min(by: { $0.value.lastUse < $1.value.lastUse }) {
            entries.removeValue(forKey: oldest.key)
            totalBytes -= oldest.value.bytes
        }
        entries[key] = Entry(image: image, bytes: bytes, lastUse: clock)
        totalBytes += bytes
        return image
    }

    // Generated catalog JPEGs have their EXIF orientation transformed already.
    // Read dimensions without allocating another full-resolution NSImage.
    func aspect(at url: URL) -> CGFloat? {
        guard let data = LibraryCoverDataCache.shared.data(at: url),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let h = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              w.doubleValue > 0, h.doubleValue > 0 else { return nil }
        return CGFloat(w.doubleValue / h.doubleValue)
    }
}

struct LibraryScan: Sendable {
    var books: [BookItem] = []
    var failures: [String] = []
    var folderUnavailable = false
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
        let coverName: String?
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

    private struct LegacyCatalog: Decodable {
        struct Entry: Decodable {
            let stamp: FileStamp
            let metadata: BookMetadata
            let coverData: Data?
        }
        let version: Int
        let folderPath: String
        let entries: [String: Entry]
    }

    private let directory: URL
    private var catalogs: [String: Catalog] = [:]
    private var recentPaths: [String] = []
    private static let version = 2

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

    /// Provisional last-known catalog, without enumerating/stat-ing the book
    /// volume. The app always follows this with a background validation scan.
    func startupSnapshot(in folder: URL) -> [BookItem] {
        snapshot(of: catalog(for: Self.path(folder)))
    }

    private func snapshot(of catalog: Catalog) -> [BookItem] {
        Self.sorted(catalog.entries.map {
            book(name: $0.key, entry: $0.value, folderPath: catalog.folderPath)
        })
    }

    /// Verified snapshot for callers that cannot display provisional entries.
    /// Normal startup uses startupSnapshot plus one background scan instead.
    func cachedSnapshot(in folder: URL) -> [BookItem] {
        let path = Self.path(folder)
        let catalog = catalog(for: path)
        guard let files = try? Self.files(in: folder) else { return [] }
        return Self.sorted(files.compactMap { file in
            guard let entry = catalog.entries[file.url.lastPathComponent], entry.stamp == file.stamp else { return nil }
            return book(name: file.url.lastPathComponent, entry: entry, folderPath: path)
        })
    }

    /// Serialized by the actor so library tabs share both the decoded index
    /// and refresh work. Only new or changed files are parsed.
    func scan(_ folder: URL, onProgress: (@Sendable ([BookItem]) -> Void)? = nil) -> LibraryScan {
        let folderPath = Self.path(folder)
        let previous = catalog(for: folderPath)
        // Only a successful enumeration can confirm deletions. Never replace
        // the index or prune covers when a volume cannot be read.
        func unavailable(_ error: Error) -> LibraryScan {
            LibraryScan(books: snapshot(of: previous), failures: [error.localizedDescription], folderUnavailable: true)
        }
        var result = LibraryScan()
        let files: [File]
        do { files = try Self.files(in: folder) }
        catch { return unavailable(error) }

        // One directory listing avoids a second per-book image-file stat.
        let availableCovers = Set((try? FileManager.default.contentsOfDirectory(atPath: coverDirectory(for: folderPath).path)) ?? [])
        var entries: [String: Entry] = [:]
        entries.reserveCapacity(files.count)
        result.books.reserveCapacity(files.count)
        var changed = false
        var lastProgressCount = 0
        for file in files {
            let name = file.url.lastPathComponent
            if let entry = previous.entries[name], entry.stamp == file.stamp,
               entry.coverName.map({ availableCovers.contains($0) }) ?? true {
                entries[name] = entry
                result.books.append(book(name: name, entry: entry, folderPath: folderPath))
                result.cacheHits += 1
            } else {
                changed = true
                do {
                    // Check again after parsing: never cache metadata obtained while
                    // another application was replacing or writing the EPUB.
                    result.parsedFiles += 1
                    let entry = try autoreleasepool {
                        let document = try EPUBDocument(url: file.url)
                        let cover = Self.thumbnail(document.coverData)
                        guard let after = try Self.stamp(file.url), after == file.stamp else {
                            throw CocoaError(.fileReadUnknown)
                        }
                        return Entry(stamp: after, metadata: document.metadata,
                                     coverName: storeCover(cover, folderPath: folderPath))
                    }
                    entries[name] = entry
                    result.books.append(book(name: name, entry: entry, folderPath: folderPath))
                } catch { result.failures.append("\(name): \(error.localizedDescription)") }
            }
            if let onProgress, result.books.count > lastProgressCount,
               result.books.count == 20 || result.books.count % 100 == 0 {
                lastProgressCount = result.books.count
                onProgress(Self.sorted(result.books))
            }
        }

        if !result.failures.isEmpty {
            // The volume may have disappeared while we were parsing EPUBs.
            do { _ = try FileManager.default.contentsOfDirectory(atPath: folder.path) }
            catch { return unavailable(error) }
        }
        let updated = Catalog(version: Self.version, folderPath: folderPath, entries: entries)
        remember(updated)
        if changed || previous.entries.count != entries.count {
            if persist(updated) { removeUnusedCovers(for: updated) }
        }
        result.books = Self.sorted(result.books)
        return result
    }

    private func catalog(for path: String) -> Catalog {
        if let catalog = catalogs[path] { remember(catalog); return catalog }
        let url = cacheURL(for: path)
        var catalog = Catalog(version: Self.version, folderPath: path, entries: [:])
        // Migrate version 1 once, without reopening any EPUBs. Subsequent
        // launches decode a small metadata-only index, not every cover image.
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           size <= 512 * 1024 * 1024,
           let data = try? Data(contentsOf: url, options: .mappedIfSafe) {
            if let saved = try? PropertyListDecoder().decode(Catalog.self, from: data),
               saved.version == Self.version, saved.folderPath == path,
               saved.entries.allSatisfy({ Self.validEntryName($0.key) && ($0.value.coverName.map(Self.validCoverName) ?? true) }) {
                catalog = saved
            } else if let old = try? PropertyListDecoder().decode(LegacyCatalog.self, from: data),
                      old.version == 1, old.folderPath == path, old.entries.keys.allSatisfy(Self.validEntryName) {
                catalog.entries = old.entries.mapValues {
                    Entry(stamp: $0.stamp, metadata: $0.metadata, coverName: storeCover($0.coverData, folderPath: path))
                }
                _ = persist(catalog)
            }
        }
        remember(catalog)
        return catalog
    }

    private func book(name: String, entry: Entry, folderPath: String) -> BookItem {
        BookItem(id: URL(fileURLWithPath: folderPath, isDirectory: true).appendingPathComponent(name),
                 metadata: entry.metadata,
                 thumbnailURL: entry.coverName.map { coverDirectory(for: folderPath).appendingPathComponent($0) },
                 fileSize: entry.stamp.size)
    }

    private func remember(_ catalog: Catalog) {
        catalogs[catalog.folderPath] = catalog
        recentPaths.removeAll { $0 == catalog.folderPath }
        recentPaths.append(catalog.folderPath)
        while recentPaths.count > 2 { catalogs.removeValue(forKey: recentPaths.removeFirst()) }
    }

    @discardableResult private func persist(_ catalog: Catalog) -> Bool {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            let data = try encoder.encode(catalog)
            try data.write(to: cacheURL(for: catalog.folderPath), options: .atomic)
            return true
        } catch {
            // Cache failures must never prevent opening the library or saving books.
            return false
        }
    }

    private func storeCover(_ data: Data?, folderPath: String) -> String? {
        guard let data else { return nil }
        let name = Self.digest(data) + ".jpg"
        let folder = coverDirectory(for: folderPath)
        let url = folder.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: url.path) {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
            } catch { LibraryCoverDataCache.shared.retainTemporarily(data, at: url) }
        }
        return name
    }

    private func removeUnusedCovers(for catalog: Catalog) {
        let folder = coverDirectory(for: catalog.folderPath)
        let used = Set(catalog.entries.values.compactMap(\.coverName))
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
            if Self.validCoverName(name), !used.contains(name) {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
        }
    }

    private func cacheURL(for path: String) -> URL {
        directory.appendingPathComponent(Self.digest(Data(path.utf8)) + ".plist")
    }

    private func coverDirectory(for path: String) -> URL {
        directory.appendingPathComponent(Self.digest(Data(path.utf8)) + ".covers", isDirectory: true)
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func validCoverName(_ name: String) -> Bool {
        name.count == 68 && name.hasSuffix(".jpg") && name.prefix(64).allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    private static func validEntryName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && !name.contains("\\") && !name.contains("\0") && name.lowercased().hasSuffix(".epub")
    }

    private static func path(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path.precomposedStringWithCanonicalMapping
    }

    private static func files(in folder: URL) throws -> [File] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .filter { $0.pathExtension.lowercased() == "epub" }
            .compactMap { url in try stamp(url).map { File(url: url, stamp: $0) } }
    }

    private static func stamp(_ url: URL) throws -> FileStamp? {
        var value = stat()
        guard url.path.withCString({ lstat($0, &value) }) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard (value.st_mode & S_IFMT) == S_IFREG else { return nil }
        return FileStamp(size: Int64(value.st_size),
                         modificationSeconds: Int64(value.st_mtimespec.tv_sec),
                         modificationNanoseconds: Int64(value.st_mtimespec.tv_nsec),
                         changeSeconds: Int64(value.st_ctimespec.tv_sec),
                         changeNanoseconds: Int64(value.st_ctimespec.tv_nsec),
                         inode: UInt64(value.st_ino), device: UInt64(value.st_dev))
    }

    private static func sorted(_ books: [BookItem]) -> [BookItem] {
        books.sorted {
            let order = $0.metadata.title.localizedStandardCompare($1.metadata.title)
            return order == .orderedSame ? $0.id.lastPathComponent < $1.id.lastPathComponent : order == .orderedAscending
        }
    }

    private static func thumbnail(_ data: Data?) -> Data? {
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 960,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: false
              ] as CFDictionary) else { return nil }
        let result = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(result, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.78] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? result as Data : nil
    }
}
