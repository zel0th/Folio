import Foundation
import FolioCore

@MainActor
enum ReadingPositionRegression {
    static func run(fixtures: [URL], root: URL) async throws {
        let fm = FileManager.default
        let folder = root.appendingPathComponent("Editions")
        let state = root.appendingPathComponent("Data/Folio/ReadingPositions/v1")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        setenv("FOLIO_LIBRARY", folder.path, 1)
        let first = folder.appendingPathComponent("Редакция А.epub")
        let second = folder.appendingPathComponent("Редакция Б.epub")
        let original = try Data(contentsOf: fixtures[0])
        try original.write(to: first)
        let alternate = try EPUBDocument(url: first)
        let chapter = alternate.readingOrder[0].id
        let text = try alternate.text(for: chapter)
        try alternate.updateText(text.replacingOccurrences(of: "</body>", with: "<p>Обновлённая глава.</p></body>"), for: chapter)
        try alternate.save(to: second)
        let otherBytes = try Data(contentsOf: second)
        let a = ReaderTextAnchor(message: ["offset": 47, "prefix": "Снова 🌊 ", "suffix": "море"])!
        let b = ReaderTextAnchor(message: ["offset": 108, "prefix": "Вечер ", "suffix": "на берегу"])!
        let c = ReaderTextAnchor(message: ["offset": 132, "prefix": "Ещё ", "suffix": "дальше"])!

        let store = LibraryStore(loadLibrary: false)
        store.openDocument(BookOpenRequest(url: first, mode: "metadata"))
        let draft = try unwrapped(store.editor)
        let reader = try BookEditor(url: first)
        let peer = try BookEditor(url: second)
        try require(reader.metadata.title == peer.metadata.title && reader.originalFingerprint != peer.originalFingerprint,
                    "Fixture editions have identical titles and distinct bytes")
        let preview = reader.previewRootURL!.appendingPathComponent(chapter).resolvingSymlinksInPath()
        reader.readerPath = chapter
        reader.recordReadingPosition(preview, a)
        try require(reader.addAnnotation(kind: .bookmark), "Bookmark saved on original edition")
        peer.recordReadingPosition(peer.previewRootURL!.appendingPathComponent(chapter), b)
        reader.recordReadingPosition(peer.previewRootURL!.appendingPathComponent(chapter), b)
        ReadingPositionFile.flush()
        try require(try BookEditor(url: first).readerAnchor == a && BookEditor(url: second).readerAnchor == b,
                    "Edition anchors stay independent and another preview cannot change them")
        try require(try Data(contentsOf: first) == original && Data(contentsOf: second) == otherBytes,
                    "Reading does not modify EPUBs")

        let newCover = try EPUBDocument(url: fixtures[1]).coverData!
        let renamed = folder.appendingPathComponent(BookNaming.filename(for: draft.metadata))
        draft.setCover(newCover)
        try require(draft.errorMessage == nil && draft.coverData != reader.coverData, "Changed the cover")
        try otherBytes.write(to: renamed)
        try require(!store.saveEditor(), "A preexisting target prevents the rename")
        try require(try BookEditor(url: renamed).readingPosition == nil && BookEditor(url: first).readerAnchor == a,
                    "An unconfirmed move cannot transfer history")
        try fm.removeItem(at: renamed)
        store.errorMessage = nil
        try require(store.saveEditor(), "Cover save and rename")
        while store.isBusy { try await Task.sleep(nanoseconds: 10_000_000) }
        try require(try BookEditor(url: renamed).readerAnchor == a && BookEditor(url: renamed).positionFile.annotations.count == 1 && EPUBDocument(url: renamed).coverData == newCover,
                    "Cover-only save follows a successful rename")
        try original.write(to: first)
        try require(try BookEditor(url: first).readingPosition == nil, "No orphan record at the old path")
        try fm.removeItem(at: first)

        // The still-open reader must write to the new destination.
        reader.recordReadingPosition(preview, c)
        let editor = try unwrapped(store.editor)
        editor.metadata.title = "Другое название"
        let final = folder.appendingPathComponent(BookNaming.filename(for: editor.metadata))
        try require(store.saveEditor(), "Save metadata and rename again")
        while store.isBusy { try await Task.sleep(nanoseconds: 10_000_000) }
        store.editor?.metadata.publisher = "Издательство"
        try require(store.saveEditor(), "Save in place")
        while store.isBusy { try await Task.sleep(nanoseconds: 10_000_000) }
        ReadingPositionFile.flush()
        try require(try BookEditor(url: final).readerAnchor == c && BookEditor(url: second).readerAnchor == b,
                    "Latest position follows metadata changes without crossing editions")
        let records = try fm.contentsOfDirectory(at: state, includingPropertiesForKeys: nil).map {
            try PropertyListDecoder().decode(ReaderPosition.self, from: Data(contentsOf: $0))
        }
        try require(records.count == 2 && records.contains(ReaderPosition(chapter: chapter, anchor: c)) &&
                    records.contains(ReaderPosition(chapter: chapter, anchor: b)), "Only the latest local positions remain on disk")
        try require(try fm.contentsOfDirectory(atPath: folder.path).sorted() == [second.lastPathComponent, final.lastPathComponent].sorted(),
                    "No sidecar files")
        let internalEdit = try unwrapped(store.editor)
        internalEdit.renameResource(chapter, to: "passage.xhtml")
        let changedChapter = internalEdit.document.readingOrder[0].id
        try require(try changedChapter != chapter && BookEditor(url: final).readerPath == chapter,
                    "Pending resource rename does not change the saved location")
        try require(store.saveEditor(), "Save internal resource rename")
        while store.isBusy { try await Task.sleep(nanoseconds: 10_000_000) }
        try require(try BookEditor(url: final).readingPosition == ReaderPosition(chapter: changedChapter, anchor: c),
                    "Confirmed chapter rename updates the stored EPUB path")
        try require(try BookEditor(url: final).positionFile.annotations.first?.position.chapter == changedChapter,
                    "Confirmed chapter rename also updates annotation paths")
        try otherBytes.write(to: final)
        try require(try BookEditor(url: final).readingPosition == nil, "Unrelated replacement at same path does not inherit history")
        print("PASS reading positions across editions, cover and metadata renames, conflicts, replacement and in-place saves")
    }

    private static func unwrapped(_ editor: BookEditor?) throws -> BookEditor {
        guard let editor else { throw CocoaError(.fileReadUnknown) }
        return editor
    }
}
