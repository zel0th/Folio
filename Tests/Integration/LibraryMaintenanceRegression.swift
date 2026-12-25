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
        try await duplicateResponsiveness(root: root, books: books)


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

    private static func duplicateResponsiveness(root: URL, books: [BookItem]) async throws {
        let fm = FileManager.default
        let folder = root.appendingPathComponent("DuplicateStress", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let count = 640
        var fixtures: [BookItem] = []
        // Scanner-level files with controlled size, hash and catalog metadata.
        // The earlier test exercises real EPUBs; this one exercises the group
        // algorithm under many simultaneous exact and probable components.
        for index in 0..<count {
            let data = Data(String(format: "%08d", index).utf8)
            let metadata = BookMetadata(title: "Synthetic title \(index)", authors: ["Fixture author"])
            for suffix in ["a", "b"] {
                let url = folder.appendingPathComponent("\(index)-\(suffix).epub")
                try data.write(to: url)
                fixtures.append(BookItem(id: url, metadata: metadata, coverData: nil, fileSize: Int64(data.count)))
            }
        }
        let alternate = folder.appendingPathComponent("alternate.epub")
        let alternateBytes = Data("alternate".utf8)
        try alternateBytes.write(to: alternate)
        fixtures.append(BookItem(id: alternate,
            metadata: BookMetadata(title: "  SYNTHETIC   TITLE 0 ", authors: ["FIXTURE AUTHOR"]),
            coverData: nil, fileSize: Int64(alternateBytes.count)))
        var progressEvents: [DuplicateScanProgress] = []
        let start = DispatchTime.now()
        let groups = try LibraryMaintenance.duplicateGroups(fixtures, onProgress: { progressEvents.append($0) })
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000_000
        try require(groups.filter { $0.kind == .exact }.count == count,
                    "All exact pairs discovered; different equal-size hashes never match")
        let probable = groups.filter { $0.kind == .probable }
        try require(probable.count == 1 && probable[0].books.count == 3 && probable[0].books.contains { $0.id == alternate },
                    "Exact-subgroup suppression keeps the mixed-edition metadata group and excludes exact-only groups")
        for phase in [DuplicateScanProgress.Phase.validating, .hashing, .metadata, .grouping] {
            let events = progressEvents.filter { $0.phase == phase }
            try require(events.first?.completed == 0 && events.last?.completed == events.last?.total,
                        "Every scan stage reports start and total")
            try require(zip(events, events.dropFirst()).allSatisfy { $0.0.completed <= $0.1.completed },
                        "Stage progress cannot run backward")
        }
        try require(try Data(contentsOf: alternate) == alternateBytes, "Stress scan must not modify files")

        // Cancellation is checked in each streaming chunk, not only between
        // books. The closure throws on its fourth checkpoint in a 3 MiB file.
        let huge = folder.appendingPathComponent("huge.epub")
        try Data(repeating: 0x5A, count: 3 * 1_048_576).write(to: huge)
        var checkpoints = 0
        do {
            _ = try BookEditor.fingerprint(huge, checkCancellation: {
                checkpoints += 1
                if checkpoints == 4 { throw CancellationError() }
            })
            fatalError("A cancelled streaming hash must not publish a digest")
        } catch is CancellationError {}
        try require(checkpoints == 4, "Streaming cancellation checked inside a file")

        let hugeGroup = DuplicateGroup(kind: .probable, books: (0..<12_347).map { index in
            BookItem(id: folder.appendingPathComponent("catalog-only-\(index).epub"),
                     metadata: BookMetadata(title: "Large group", authors: ["Test"]),
                     coverData: nil, fileSize: Int64(index))
        })
        let review = DuplicateReviewIndex(groups: [hugeGroup] + groups)
        var orderedIDs: [DuplicateReviewIndex.Row.ID] = []
        for index in 0..<review.pageCount {
            let page = review.page(index)
            try require(page.index == index && !page.rows.isEmpty &&
                        page.rows.count <= DuplicateReviewIndex.pageSize * 2 &&
                        Set(page.rows.map(\.id)).count == page.rows.count,
                        "Only a bounded flat page with stable row identities reaches SwiftUI")
            guard case .heading = page.rows[0].content else {
                fatalError("Every continued group requires a heading")
            }
            for row in page.rows {
                if case .book = row.content { orderedIDs.append(row.id) }
            }
        }
        try require(orderedIDs.count == review.totalRows && Set(orderedIDs).count == review.totalRows,
                    "Every book occurrence is reachable once, including huge groups split across pages")
        try require(review.page(-100).index == 0 && review.page(Int.max).index == review.pageCount - 1,
                    "Page bounds are clamped")
        try require(DuplicateReviewIndex(groups: []).page(0).rows.isEmpty, "Empty results remain empty")

        // The same model used by the maintenance sheet must reject any late
        // progress or result after cancel/restart; retain previous completion
        // on an error, but explicitly mark it non-current.
        let model = DuplicateReviewModel()
        model.start(books: fixtures)
        model.cancel()
        try require(!model.isScanning && model.report != nil, "Cancel stops the UI immediately")
        model.start(books: books)
        for _ in 0..<2000 where model.isScanning { try await Task.sleep(nanoseconds: 5_000_000) }
        let foundExpected = model.result?.groups.contains(where: { $0.kind == .probable && $0.books.count == 3 }) == true
        try require(!model.isScanning && model.isCurrent && foundExpected,
                    "New current request wins after immediate cancellation")
        let previous = model.result?.groups.map(\.id)
        model.invalidateCatalog()
        try require(!model.isCurrent && !model.isScanning && model.report != nil &&
                    model.result?.groups.map(\.id) == previous,
                    "Catalog change invalidates previous actions while retaining review context")
        let missing = BookItem(id: folder.appendingPathComponent("nonexistent.epub"),
                               metadata: BookMetadata(title: "Missing", authors: ["Test"]),
                               coverData: nil, fileSize: 0)
        model.start(books: [missing])
        for _ in 0..<2000 where model.isScanning { try await Task.sleep(nanoseconds: 5_000_000) }
        let retained = model.result?.groups.map(\.id) == previous
        try require(!model.isScanning && !model.isCurrent && model.report != nil && retained,
                    "A failed repeat preserves the last completed report only as previous data")
        model.start(books: fixtures)
        model.stop()
        try await Task.sleep(nanoseconds: 100_000_000)
        try require(!model.isScanning && model.result?.groups.map(\.id) == previous,
                    "Closing a running sheet prevents late progress or result publication")
        print(String(format: "PASS duplicate stress: %d files / %d exact groups in %.3fs; %d accessible result pages, cancellation, latest-generation and retained-error checks",
                     fixtures.count, count, elapsed, review.pageCount))
    }

}
