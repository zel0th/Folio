import Foundation
import FolioCore

private func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !condition() { fatalError(message) }
}

@main
struct LibraryCacheRegression {
    static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("folio-cache-test-\(UUID().uuidString)")
        let library = root.appendingPathComponent("Books")
        let cacheDirectory = root.appendingPathComponent("Cache")
        try fm.createDirectory(at: library, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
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
        let cacheFiles = try fm.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil)
        try require(cacheFiles.count == 1 && cacheFiles[0].pathExtension == "plist", "One cache index per library")
        try Data("broken cache".utf8).write(to: cacheFiles[0])
        let corruptedCache = LibraryCatalogCache(cacheDirectory: cacheDirectory)
        let recovered = await corruptedCache.scan(library)
        try require(recovered.books.count == count && recovered.parsedFiles == count, "Corrupt cache rebuilds automatically")
        let topLevel = try fm.contentsOfDirectory(atPath: library.path)
        try require(topLevel.allSatisfy { $0.hasSuffix(".epub") || $0 == "Nested" }, "No cache or metadata sidecars beside books")
        print(String(format: "PASS persistent library cache: %d EPUBs, cold %.3fs (%d parsed), warm %.3fs (%d parsed); changed/deleted/renamed files, corruption, concurrent refresh and no sidecars", count, coldTime, cold.parsedFiles, warmTime, warm.parsedFiles))
    }
}
