import Foundation
import FolioCore

@MainActor
enum LibraryMaintenanceRegression {
    static func run(fixtures: [URL], root: URL) async throws {
        let fm = FileManager.default
        let folder = root.appendingPathComponent("Batch")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        setenv("FOLIO_LIBRARY", folder.path, 1)
        let document = try EPUBDocument(url: fixtures[0])
        var metadata = document.metadata
        metadata.title = "Folio test edition"
        metadata.authors = ["Test author"]
        metadata.publisher = "Original publisher"
        try document.updateMetadata(metadata)
        metadata = document.metadata
        let original = folder.appendingPathComponent(BookNaming.filename(for: metadata))
        try document.save(to: original)
        let exactCopy = folder.appendingPathComponent("exact-copy.epub")
        try fm.copyItem(at: original, to: exactCopy)
        let alternate = folder.appendingPathComponent("other-edition.epub")
        let peer = try EPUBDocument(url: original)
        var different = peer.metadata
        different.publisher = "Another publisher"
        try peer.updateMetadata(different, fields: [.publisher])
        try peer.save(to: alternate)

        func item(_ url: URL) throws -> BookItem {
            let document = try EPUBDocument(url: url)
            return BookItem(id: url, metadata: document.metadata, coverData: nil,
                fileSize: Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize!))
        }
        let books = try [original, exactCopy, alternate].map(item)
        let bytes = try books.map { try Data(contentsOf: $0.id) }
        let duplicates = try LibraryMaintenance.duplicateGroups(books)
        try require(duplicates.contains { $0.kind == .exact && Set($0.books.map(\.id)) == Set([original, exactCopy]) },
                    "Hash and size detect exact copies without including a different edition")
        try require(duplicates.contains { $0.kind == .probable && $0.books.count == 3 },
                    "Matching author/title is reported separately as a possible duplicate")
        try require(try books.map { try Data(contentsOf: $0.id) } == bytes, "Duplicate discovery is read-only")

        do {
            _ = try LibraryMaintenance.preview([books[0],books[1]], changes: [.publisher: "Edited publisher"])
            fatalError("Collision between two planned names must be refused")
        } catch {}
        let plan = try LibraryMaintenance.preview([books[0]], changes: [.publisher: "Edited publisher"])
        try require(plan.items.count == 1 && plan.items[0].before == metadata &&
                    plan.items[0].after.publisher == "Edited publisher", "Exact metadata preview")
        try require(try Data(contentsOf: original) == bytes[0], "Preview must not write EPUBs")
        let editor = try BookEditor(url: original)
        let chapter = editor.document.readingOrder[0].id
        let anchor = ReaderTextAnchor(message: ["offset": 12, "prefix": "Before", "suffix": "Passage"])!
        let source = editor.previewRootURL!.appendingPathComponent(chapter)
        editor.readerPath = chapter
        editor.recordReadingPosition(source, anchor)
        try require(editor.addAnnotation(kind: .bookmark), "Add bookmark to committed edition")
        let selection = ReaderSelection(source: source, message: ["anchor": anchor.arguments, "quote": "Passage"])!
        try require(editor.addAnnotation(kind: .highlight, selection: selection) &&
                    editor.addAnnotation(kind: .note, selection: selection, note: "Review later"),
                    "Annotations have stable text anchors and a quote")
        let annotationID = editor.positionFile.annotations.last!.id
        try require(editor.editAnnotation(annotationID, note: "Review chapter") &&
                    editor.positionFile.annotations.last?.note == "Review chapter", "Edit local note")
        let foreign = try BookEditor(url: alternate)
        try require(foreign.positionFile.annotations.isEmpty, "Different editions cannot share annotations")
        ReadingPositionFile.flush()
        try require(ReadingPositionFile.recentBooks(in: books).map(\.id).contains(original),
                    "Continue reading is limited to library entries")
        try require(try Data(contentsOf: original) == bytes[0], "Notes, marks and bookmarks never modify EPUBs")

        let store = LibraryStore(loadLibrary: false)
        _ = await store.applyBatch(plan)
        while store.isBusy { try await Task.sleep(nanoseconds: 10_000_000) }
        var expected = metadata
        expected.publisher = "Edited publisher"
        let result = try EPUBDocument(url: original)
        try require(result.metadata == expected, "Batch applies only the opted-in field")
        try require(try result.data(for: chapter) == editor.document.data(for: chapter),
                    "Batch changes preserve chapter bytes")
        let backup = root.appendingPathComponent("Data/Folio/Backups").appendingPathComponent(plan.items[0].fingerprint + ".epub")
        try require(try Data(contentsOf: backup) == bytes[0], "Batch backup is byte-identical to the pre-edit EPUB")
        let reopened = try BookEditor(url: original)
        try require(reopened.positionFile.annotations.count == 3 && reopened.readerAnchor == anchor,
                    "Confirmed metadata save transfers annotations and reading position to the new fingerprint")
        reopened.removeAnnotation(annotationID)
        try require(reopened.positionFile.annotations.count == 2, "Removing a note does not remove other annotations")

        let changed = try LibraryMaintenance.preview([try item(original)], changes: [.publisher: "Should not be applied"])
        try bytes[0].write(to: original)
        let beforeRefusal = try Data(contentsOf: original)
        _ = await store.applyBatch(changed)
        while store.isBusy { try await Task.sleep(nanoseconds: 10_000_000) }
        try require(try Data(contentsOf: original) == beforeRefusal, "Changed source is refused after preview")
        try require(try Data(contentsOf: exactCopy) == bytes[1] && Data(contentsOf: alternate) == bytes[2], "Other editions were untouched")
        print("PASS annotations and recent reading, exact/probable duplicate groups, selective metadata preview/apply, backup path and stale-source refusal")
    }
}
