import Foundation
import CryptoKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import FolioCore

private func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !condition() { fatalError(message) }
}

private final class ScanProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Int] = []
    func append(_ value: Int) { lock.lock(); defer { lock.unlock() }; values.append(value) }
    var counts: [Int] { lock.lock(); defer { lock.unlock() }; return values }
}

@main
struct LibraryCacheRegression {
    @MainActor private static func checkDecodedThumbnails(root: URL) throws {
        let color = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data:nil,width:960,height:720,bitsPerComponent:8,bytesPerRow:960*4,space:color,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else {fatalError("Synthetic cover context")}
        context.setFillColor(red:0.4,green:0.1,blue:0.8,alpha:1)
        context.fill(CGRect(x:0,y:0,width:960,height:720))
        guard let original=context.makeImage() else {fatalError("Synthetic cover image")}
        let encoded=NSMutableData()
        guard let dest=CGImageDestinationCreateWithData(encoded,UTType.jpeg.identifier as CFString,1,nil) else {fatalError("Synthetic JPEG destination")}
        CGImageDestinationAddImage(dest,original,nil)
        try require(CGImageDestinationFinalize(dest),"Synthetic JPEG encoded")
        let data=encoded as Data
        let digest=SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
        let url=root.appendingPathComponent(digest).appendingPathExtension("jpg")
        try data.write(to:url)

        let cache=LibraryThumbnailRenderCache(maximumBytes:1024*1024,maximumEntries:2)
        try require(LibraryThumbnailRenderCache.bucket(for:Double(49*2))==128 && LibraryThumbnailRenderCache.bucket(for:130)==256 && LibraryThumbnailRenderCache.bucket(for:2000)==960,"Stable display-size buckets")
        guard let first=cache.image(at:url,maxPixel:80),let second=cache.image(at:url,maxPixel:100) else {fatalError("Synthetic thumbnail decode")}
        try require(max(first.width,first.height)<=128 && first === second,"Small catalog row reuses same decoded size bucket")
        try require(cache.count==1 && cache.totalBytes==first.bytesPerRow*first.height,"Decoded bytes counted only once")
        guard let aspect=cache.aspect(at:url) else {fatalError("Synthetic aspect")}
        try require(abs(aspect-CGFloat(4.0/3.0))<0.01,"Aspect reads encoded dimensions")
        guard let medium=cache.image(at:url,maxPixel:430) else {fatalError("Medium decode")}
        try require(max(medium.width,medium.height)<=512,"Detail preview decodes only its required size")
        _=cache.image(at:url,maxPixel:240)
        try require(cache.count<=2 && cache.totalBytes<=1024*1024,"Deterministic byte and entry budget")
        let previousCount=cache.count,previousBytes=cache.totalBytes
        guard let huge=cache.image(at:url,maxPixel:960) else {fatalError("Large decode")}
        try require(max(huge.width,huge.height)<=960 && cache.count==previousCount && cache.totalBytes==previousBytes,"Oversize decoded image returned but not retained")
        // A cover edit generates a different content-addressed URL, not an
        // in-place overwrite; the previous decoded view cannot be returned.
        context.setFillColor(red:0.8,green:0.2,blue:0.1,alpha:1)
        context.fill(CGRect(x:0,y:0,width:960,height:720))
        guard let replacement=context.makeImage() else {fatalError("Replacement synthetic cover")}
        let replacementBytes=NSMutableData()
        guard let replacementDest=CGImageDestinationCreateWithData(replacementBytes,UTType.jpeg.identifier as CFString,1,nil) else {fatalError("Replacement JPEG destination")}
        CGImageDestinationAddImage(replacementDest,replacement,nil)
        try require(CGImageDestinationFinalize(replacementDest),"Replacement JPEG encoded")
        let changed=replacementBytes as Data
        let changedDigest=SHA256.hash(data:changed).map { String(format:"%02x",$0) }.joined()
        try require(changedDigest != digest,"Different cover changes its content identity")
        let changedURL=root.appendingPathComponent(changedDigest).appendingPathExtension("jpg")
        try changed.write(to:changedURL)
        guard let changedImage=cache.image(at:changedURL,maxPixel:100) else {fatalError("Replacement decode")}
        try require(changedImage !== first,"Replacement cover never returns the previously decoded image")
        print("Decoded thumbnail reuse, pixel bounds, content identity and LRU budget verified.")
    }
    static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("folio-cache-test-\(UUID().uuidString)")
        let library = root.appendingPathComponent("Books")
        let cacheDirectory = root.appendingPathComponent("Cache")
        try fm.createDirectory(at: library, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try await checkDecodedThumbnails(root: root)
        let fixtureFolder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let fixtures = try fm.contentsOfDirectory(at: fixtureFolder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "epub" }
        guard let fixture = fixtures.first else { fatalError("No fixture EPUB") }
        // A repeated, real EPUB exercises archive parsing and image processing.
        let count = 30
        for index in 0..<count {
            try fm.copyItem(at: fixture, to: library.appendingPathComponent("book-\(index).epub"))
        }
        let cache = LibraryCatalogCache(cacheDirectory: cacheDirectory)
        let empty = await cache.cachedSnapshot(in: library)
        try require(empty.isEmpty, "Absent cache has no snapshot")
        let coldStart = Date()
        let cold = await cache.scan(library)
        let coldTime = Date().timeIntervalSince(coldStart)
        try require(cold.books.count == count && cold.parsedFiles == count && cold.cacheHits == 0 && cold.failures.isEmpty, "Cold scan parses every EPUB")
        let warmStart = Date()
        let warm = await cache.scan(library)
        let warmTime = Date().timeIntervalSince(warmStart)
        try require(warm.books.count == count && warm.parsedFiles == 0 && warm.cacheHits == count, "Warm scan never parses unchanged EPUBs")
        try require(warm.books.map(\.metadata) == cold.books.map(\.metadata), "Cached metadata matches EPUB")
        try require(warm.books.map(\.coverData) == cold.books.map(\.coverData), "Cached covers match parsed covers")
        let persisted = LibraryCatalogCache(cacheDirectory: cacheDirectory)
        let snapshot = await persisted.cachedSnapshot(in: library)
        try require(snapshot.count == count, "New process cache instance restores snapshot from disk")
        let persistedScan = await persisted.scan(library)
        try require(persistedScan.parsedFiles == 0 && persistedScan.cacheHits == count, "Persistent cache avoids archive parsing")

        let changedURL = library.appendingPathComponent("book-0.epub")
        let originalModification = try fm.attributesOfItem(atPath: changedURL.path)[.modificationDate] as! Date
        let document = try EPUBDocument(url: changedURL)
        var metadata = document.metadata
        metadata.title = "Cache invalidation replacement"
        try document.updateMetadata(metadata)
        try document.save(to: changedURL)
        // Even restoring mtime must not make the replaced file look unchanged:
        // ctime/inode and size are also part of the cache identity.
        try fm.setAttributes([.modificationDate: originalModification], ofItemAtPath: changedURL.path)
        let partial = await persisted.cachedSnapshot(in: library)
        try require(partial.count == count - 1, "Snapshot never exposes stale metadata from changed EPUB")
        let modified = await persisted.scan(library)
        try require(modified.parsedFiles == 1 && modified.cacheHits == count - 1, "Exactly one changed EPUB is reparsed")
        try require(modified.books.first(where: { $0.id.lastPathComponent == "book-0.epub" })?.metadata.title == metadata.title, "Modified metadata refreshes")

        let removedURL = library.appendingPathComponent("book-1.epub")
        try fm.removeItem(at: removedURL)
        try fm.createSymbolicLink(at: library.appendingPathComponent("linked.epub"), withDestinationURL: changedURL)
        let nested = library.appendingPathComponent("Nested")
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        try fm.copyItem(at: fixture, to: nested.appendingPathComponent("hidden.epub"))
        let removal = await persisted.scan(library)
        try require(removal.books.count == count - 1 && removal.parsedFiles == 0, "Deleted book removed; symlink and nested EPUB ignored")
        let removalFromDisk = LibraryCatalogCache(cacheDirectory: cacheDirectory)
        let restored = await removalFromDisk.cachedSnapshot(in: library)
        try require(restored.count == count - 1, "Removal persisted")
        let renamedURL = library.appendingPathComponent("renamed.epub")
        try fm.moveItem(at: changedURL, to: renamedURL)
        let renamed = await persisted.scan(library)
        try require(renamed.parsedFiles == 1 && renamed.books.contains(where: { $0.id.resolvingSymlinksInPath().standardizedFileURL == renamedURL.resolvingSymlinksInPath().standardizedFileURL }), "Renamed EPUB replaces old catalog path")

        let freshFile = library.appendingPathComponent("new.epub")
        try fm.copyItem(at: fixture, to: freshFile)
        let concurrent = await withTaskGroup(of: LibraryScan.self, returning: [LibraryScan].self) { group in
            group.addTask { await persisted.scan(library) }
            group.addTask { await persisted.scan(library) }
            var results: [LibraryScan] = []
            for await result in group { results.append(result) }
            return results
        }
        try require(concurrent.reduce(0, { $0 + $1.parsedFiles }) == 1, "Concurrent refreshes share parsed result")
        try require(concurrent.allSatisfy { $0.books.count == count }, "Concurrent refreshes return complete catalogs")
        let cacheFiles = try fm.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil).filter { $0.pathExtension == "plist" }
        try require(cacheFiles.count == 1, "One metadata index per library")
        let coverFolder = cacheFiles[0].deletingPathExtension().appendingPathExtension("covers")
        let imageFiles = try fm.contentsOfDirectory(atPath: coverFolder.path)
        try require(imageFiles.count == 1, "Identical covers are stored only once")
        var index = try PropertyListSerialization.propertyList(from: Data(contentsOf: cacheFiles[0]), format: nil) as! [String: Any]
        let entries = index["entries"] as! [String: [String: Any]]
        try require((index["version"] as? Int) == 2 && entries.values.allSatisfy { $0["coverData"] == nil && $0["coverName"] != nil }, "Index contains only thumbnail references, not image payloads")

        // Construct the previous on-disk format and prove migration does not
        // reopen every EPUB or discard covers after an application update.
        index["version"] = 1
        index["entries"] = try entries.mapValues { entry -> [String: Any] in
            var legacy = entry
            if let name = legacy.removeValue(forKey: "coverName") as? String {
                legacy["coverData"] = try Data(contentsOf: coverFolder.appendingPathComponent(name))
            }
            return legacy
        }
        try PropertyListSerialization.data(fromPropertyList: index, format: .binary, options: 0).write(to: cacheFiles[0])
        try fm.removeItem(at: coverFolder)
        let migrated = LibraryCatalogCache(cacheDirectory: cacheDirectory)
        let migratedBooks = await migrated.startupSnapshot(in: library)
        let migratedScan = await migrated.scan(library)
        try require(migratedBooks.count == count && migratedBooks.first?.coverData != nil, "Legacy catalog migrates metadata and separate covers")
        try require(migratedScan.parsedFiles == 0 && migratedScan.cacheHits == count, "Migration never reparses unchanged EPUBs")

        // A provisional startup snapshot remains useful even while the volume
        // is unavailable. The verified API continues to reject missing files.
        let offlineLibrary = root.appendingPathComponent("Books-offline")
        let offlineDirectory = root.appendingPathComponent("OfflineCache")
        try fm.copyItem(at: cacheDirectory, to: offlineDirectory)
        try fm.moveItem(at: library, to: offlineLibrary)
        let offlineCache = LibraryCatalogCache(cacheDirectory: offlineDirectory)
        let provisional = await offlineCache.startupSnapshot(in: library)
        let verified = await offlineCache.cachedSnapshot(in: library)
        try require(provisional.count == count && verified.isEmpty, "Startup reads the saved index without enumerating the library volume")
        let offline = await offlineCache.scan(library)
        try require(offline.folderUnavailable && !offline.failures.isEmpty && offline.books == provisional && offline.parsedFiles == 0,
                    "An unavailable volume retains the last catalog even after validation finishes")
        let reloaded = LibraryCatalogCache(cacheDirectory: offlineDirectory)
        let retained = await reloaded.startupSnapshot(in: library)
        try require(retained == provisional && retained.first?.coverData != nil, "An unavailable scan preserves the disk index and its covers")
        let other = await reloaded.scan(root.appendingPathComponent("Other/Books"))
        try require(other.folderUnavailable && other.books.isEmpty, "A different unavailable folder with the same name never inherits this catalog")
        try fm.createDirectory(at: library, withIntermediateDirectories: false)
        let available = await reloaded.scan(library)
        try require(!available.folderUnavailable && available.books.isEmpty && available.failures.isEmpty, "An accessible empty folder clears the previous catalog")
        let afterEmpty = await LibraryCatalogCache(cacheDirectory: offlineDirectory).startupSnapshot(in: library)
        try require(afterEmpty.isEmpty, "Confirmed removals survive a restart")
        try fm.removeItem(at: library)
        try fm.moveItem(at: offlineLibrary, to: library)
        let backOnline = await reloaded.scan(library)
        try require(!backOnline.folderUnavailable && backOnline.books.count == count, "A reconnected library is scanned again")

        // A fresh cache path avoids an already loaded in-memory thumbnail.
        // Damaged images are rejected lazily and restored by the next scan.
        let damagedDirectory = root.appendingPathComponent("DamagedCovers")
        try fm.copyItem(at: cacheDirectory, to: damagedDirectory)
        let damagedCover = damagedDirectory.appendingPathComponent(coverFolder.lastPathComponent).appendingPathComponent(imageFiles[0])
        try Data("broken thumbnail".utf8).write(to: damagedCover)
        let damagedCache = LibraryCatalogCache(cacheDirectory: damagedDirectory)
        let damagedSnapshot = await damagedCache.startupSnapshot(in: library)
        try require(damagedSnapshot.count == count && damagedSnapshot.first?.coverData == nil, "Corrupt cover is rejected without discarding cached metadata")
        let repairedImages = await damagedCache.scan(library)
        try require(repairedImages.books.first?.coverData != nil && repairedImages.failures.isEmpty, "Missing/corrupt thumbnails regenerate from EPUBs")

        // Cached paths are untrusted: a damaged index must never read/delete
        // arbitrary files through its thumbnail or book names.
        var unsafeIndex = try PropertyListSerialization.propertyList(from: Data(contentsOf: cacheFiles[0]), format: nil) as! [String: Any]
        var unsafeEntries = unsafeIndex["entries"] as! [String: [String: Any]]
        let unsafeKey = unsafeEntries.keys.first!
        unsafeEntries[unsafeKey]!["coverName"] = "../outside.jpg"
        unsafeIndex["entries"] = unsafeEntries
        try PropertyListSerialization.data(fromPropertyList: unsafeIndex, format: .binary, options: 0).write(to: cacheFiles[0])
        let unsafeCache = LibraryCatalogCache(cacheDirectory: cacheDirectory)
        let unsafeSnapshot = await unsafeCache.startupSnapshot(in: library)
        try require(unsafeSnapshot.isEmpty, "Unsafe cache thumbnail paths invalidate the index")
        try Data("broken cache".utf8).write(to: cacheFiles[0])
        let corruptedCache = LibraryCatalogCache(cacheDirectory: cacheDirectory)
        let recovered = await corruptedCache.scan(library)
        try require(recovered.books.count == count && recovered.parsedFiles == count, "Corrupt cache rebuilds automatically")
        let topLevel = try fm.contentsOfDirectory(atPath: library.path)
        try require(topLevel.allSatisfy { $0.hasSuffix(".epub") || $0 == "Nested" }, "No cache or metadata sidecars beside books")
        print(String(format: "PASS persistent library cache: %d EPUBs, cold %.3fs (%d parsed), warm %.3fs (%d parsed); changed/deleted/renamed files, corruption, concurrent refresh and no sidecars", count, coldTime, cold.parsedFiles, warmTime, warm.parsedFiles))
        try await largeLibrary(root: root, fixture: fixture)
    }

    private static func largeLibrary(root: URL, fixture: URL) async throws {
        let fm = FileManager.default
        let folder = root.appendingPathComponent("LargeLibrary")
        let cacheFolder = root.appendingPathComponent("LargeCache")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let count = 1200
        let original = try Data(contentsOf: fixture)
        for index in 0..<count { try original.write(to: folder.appendingPathComponent("book-\(index).epub")) }
        let cache = LibraryCatalogCache(cacheDirectory: cacheFolder)
        let progress = ScanProgress()
        let coldStart = Date()
        let cold = await cache.scan(folder, onProgress: { progress.append($0.count) })
        let coldTime = Date().timeIntervalSince(coldStart)
        try require(cold.books.count == count && cold.parsedFiles == count && cold.failures.isEmpty, "Large cold catalog is complete")
        let progressCounts = progress.counts
        try require(progressCounts.count > 1 && progressCounts.first! < count && zip(progressCounts, progressCounts.dropFirst()).allSatisfy { $0 < $1 }, "Cold scans publish increasing partial catalogs before completing")

        let reload = LibraryCatalogCache(cacheDirectory: cacheFolder)
        let startupStart = Date()
        let snapshot = await reload.startupSnapshot(in: folder)
        let startupTime = Date().timeIntervalSince(startupStart)
        try require(snapshot.count == count, "Large saved catalog is available before validation")
        let warmStart = Date()
        let warm = await reload.scan(folder)
        let warmTime = Date().timeIntervalSince(warmStart)
        try require(warm.parsedFiles == 0 && warm.cacheHits == count, "Large warm scan performs no EPUB parsing")
        let indexFile = try fm.contentsOfDirectory(at: cacheFolder, includingPropertiesForKeys: nil).first { $0.pathExtension == "plist" }!
        let indexBytes = try Data(contentsOf: indexFile).count
        try require(indexBytes < count * 1024, "Metadata index stays small without embedded cover payloads")
        let contents = try fm.contentsOfDirectory(atPath: folder.path)
        try require(contents.count == count && contents.allSatisfy { $0.hasSuffix(".epub") }, "Large library has no cache sidecars")
        try require(try Data(contentsOf: folder.appendingPathComponent("book-0.epub")) == original && Data(contentsOf: folder.appendingPathComponent("book-1199.epub")) == original, "Cache generation preserves EPUB bytes")
        print(String(format: "PASS large library cache: %d EPUBs, cold %.3fs, disk snapshot %.3fs, warm validation %.3fs (0 parsed), metadata index %d bytes", count, coldTime, startupTime, warmTime, indexBytes))
    }
}
