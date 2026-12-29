import Foundation
import FolioCore
import FolioMetadata

func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !condition() { fatalError(message) }
}

@main
struct LibraryRegression {
    @MainActor static func main() async throws {
        setbuf(stdout, nil)
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("folio-integration-\(UUID().uuidString)")
        let library = temp.appendingPathComponent("Library")
        try fm.createDirectory(at: library, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        setenv("FOLIO_LIBRARY", library.path, 1)
        setenv("FOLIO_DATA_DIRECTORY", temp.appendingPathComponent("Data").path, 1)
        let fixtureRoot = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let fixtures = try fm.contentsOfDirectory(at: fixtureRoot, includingPropertiesForKeys: nil).filter { $0.pathExtension == "epub" }
        guard let fixture = fixtures.first else { fatalError("No EPUB fixtures") }
        let original = library.appendingPathComponent("original.epub")
        try fm.copyItem(at: fixture, to: original)
        let originalBytes = try Data(contentsOf: original)
        let store = LibraryStore()
        while store.isBusy { try await Task.sleep(nanoseconds: 10_000_000) }
        try require(store.books.count == 1, "Library scans flat directory")
        let firstBook = store.books[0].id
        // Selection requests originate in the SwiftUI sidebar's native
        // table delegate. They must never publish synchronously, and a newer
        // user or programmatic selection must win over an older queued callback.
        store.requestSidebarSelection(.book(firstBook))
        try require(store.filter == .all, "Native sidebar request must not publish on the delegate stack")
        store.requestSidebarSelection(.all)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { done.resume() }
        }
        try require(store.filter == .all, "Newer unchanged selection cancels older queued request")
        store.selection = nil
        store.requestSidebarSelection(.book(firstBook))
        try require(store.selection == nil && store.filter == .all, "Book selection stays deferred")
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { done.resume() }
        }
        try require(store.filter == .book(firstBook) && store.selection == firstBook,
                    "Deferred selection changes filter and selects the requested book")
        store.requestSidebarSelection(.author("A stale selection"))
        store.filter = .all
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { done.resume() }
        }
        try require(store.filter == .all && store.selection == firstBook,
                    "Programmatic selection supersedes the previous delegate event")
        print("PASS deferred native sidebar selection and stale-event cancellation")
        let lastKnown = store.books
        let lastSelection = store.selection
        let offlineFolder = temp.appendingPathComponent("Disconnected")
        try fm.moveItem(at: library, to: offlineFolder)
        store.refresh()
        while store.isBusy { try await Task.sleep(nanoseconds: 10_000_000) }
        try require(store.books == lastKnown && store.selection == lastSelection && store.errorMessage == nil,
                    "Refresh preserves the visible catalog and selection when the library disappears")
        try require(store.status == LFormat("Папка недоступна · Книг в кэше: %d", 1), "Offline status distinguishes a cached catalog from a live scan")
        let offlineTab = LibraryStore()
        while offlineTab.isBusy { try await Task.sleep(nanoseconds: 10_000_000) }
        try require(offlineTab.books == lastKnown && offlineTab.status == store.status, "A library window opened offline retains cached books after refresh")
        // Exercise the normal saved-folder startup path without touching the
        // user's defaults or relying on a mounted security-scoped bookmark.
        let defaults = UserDefaults.standard
        let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var offlineArguments = arguments
        offlineArguments["libraryFolderPath"] = canonicalBookPath(library)
        offlineArguments["libraryBookmark"] = Data("unresolvable".utf8)
        defaults.setVolatileDomain(offlineArguments, forName: UserDefaults.argumentDomain)
        unsetenv("FOLIO_LIBRARY")
        let restoredFolder = LibraryStore()
        setenv("FOLIO_LIBRARY", library.path, 1)
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        while restoredFolder.isBusy { try await Task.sleep(nanoseconds: 10_000_000) }
        try require(sameBookURL(restoredFolder.libraryURL, library) && restoredFolder.books == lastKnown,
                    "An unresolvable bookmark still finds the local catalog by the last selected path")
        offlineTab.libraryURL = temp.appendingPathComponent("Other/Library")
        offlineTab.refresh()
        while offlineTab.isBusy { try await Task.sleep(nanoseconds: 10_000_000) }
        try require(offlineTab.books.isEmpty && offlineTab.selection == nil, "Switching to a different unavailable location never reuses the displayed catalog")
        try fm.createDirectory(at: library, withIntermediateDirectories: false)
        store.refresh()
        while store.isBusy { try await Task.sleep(nanoseconds: 10_000_000) }
        try require(store.books.isEmpty && store.selection == nil && store.status == LFormat("Книг: %d", 0),
                    "A readable empty folder authoritatively clears the library and offline status")
        try fm.removeItem(at: library)
        try fm.moveItem(at: offlineFolder, to: library)
        store.refresh()
        while store.isBusy { try await Task.sleep(nanoseconds: 10_000_000) }
        try require(store.books == lastKnown && store.selection == lastSelection, "Reconnected library is available again")
        print("PASS library availability: offline refresh and startup, same-named folder isolation, accessible empty folder and reconnection")
        let otherTab = LibraryStore()
        while otherTab.isBusy { try await Task.sleep(nanoseconds: 10_000_000) }
        otherTab.query = "Independent query"
        otherTab.filter = .author("Independent author")
        otherTab.openDocument(BookOpenRequest(url: original, mode: "reader"))
        otherTab.editor?.readerFontSize = 24
        try require(store.query.isEmpty && store.filter == .all && store.editor == nil, "Native scenes own independent navigation")
        store.openEditor(store.books[0])
        guard let editor = store.editor else { fatalError("Editor did not open: \(store.errorMessage ?? "")") }
        try require(editor.errorMessage == nil, "Initial preview extraction")
        editor.metadata.title = "Independent editor"
        try require(otherTab.editor?.metadata.title != editor.metadata.title && otherTab.editor?.workspaceTab == "reader", "Book sessions own independent drafts and modes")
        editor.updatePreview()
        try require(editor.errorMessage == nil, "Repeated preview extraction")
        if let binary = editor.resources.first(where: { !$0.isEditable }) {
            editor.selectResource(binary.id)
            try require(editor.errorMessage == nil && editor.selectedResource == binary.id && editor.sourceText.isEmpty, "Binary resource selection")
            let bytes = try editor.document.data(for: binary.id)
            let wasDirty = editor.isDirty
            let beforeMarkers = editor.changedResourceIDs
            editor.optimizeAll()
            try require(editor.errorMessage == nil && editor.optimizationPreview != nil, "Formatting preview while binary selected")
            try require(editor.selectedResource == binary.id && editor.sourceText.isEmpty && editor.isDirty == wasDirty && editor.changedResourceIDs == beforeMarkers, "Book preview cannot change selection or draft flags")
            try require(try editor.document.data(for: binary.id) == bytes, "Formatting preview preserves binary resource")
            editor.cancelOptimizationPreview()
        }
        let chapter = editor.document.readingOrder[0]
        editor.selectResource(chapter.id)
        if let css = editor.resources.first(where: { $0.mediaType == "text/css" }) {
            editor.selectResource(css.id)
            let beforeBytes = try editor.document.data(for: css.id)
            let compact = "body{color :red;margin:0;}"
            editor.sourceText = compact
            let beforeMarkers = editor.changedResourceIDs
            editor.optimizeCurrent()
            try require(editor.optimizationPreview?.contains(where: { $0.path == css.id && $0.before == compact && $0.after.contains("color: red;") }) == true, "Preview exposes exact before/after")
            try require(editor.sourceText == compact && editor.changedResourceIDs == beforeMarkers && editor.optimizationChanges.isEmpty, "Preview cannot change live source, flags or Undo")
            try require(try editor.document.data(for: css.id) == beforeBytes, "Preview does not commit an unsaved draft")
            editor.cancelOptimizationPreview()
            try require(editor.optimizationPreview == nil && editor.sourceText == compact && (try editor.document.data(for: css.id)) == beforeBytes, "Cancel is lossless")
            editor.optimizeCurrent()
            editor.sourceText = compact + "p{color:blue}"
            try require(!editor.applyOptimizationPreview() && editor.errorMessage != nil, "Stale plan refused")
            try require(try editor.document.data(for: css.id) == beforeBytes, "Stale preview must not even commit the source draft")
            editor.errorMessage = nil
            editor.sourceText = compact
            editor.optimizeCurrent()
            try require(editor.applyOptimizationPreview(), "Apply reviewed formatting")
            try require(editor.optimizationChanges.contains(where: { $0.path == css.id && $0.before == compact && $0.after.contains("\n") }), "Applied change remains available for Undo")
            try require(editor.changedResourceIDs.contains(css.id) && editor.sourceText.contains("color: red;"), "Changed file marked")
            editor.optimizeCurrent()
            try require(editor.optimizationPreview?.isEmpty == true && !editor.optimizationChanges.isEmpty, "Idempotent preview must not lose prior Undo")
            editor.cancelOptimizationPreview()
            editor.undoOptimization()
            try require(editor.sourceText == compact && editor.isDirty, "Undo preserves prior unsaved manual draft")
            // Formatting a separate clean session then undoing it returns to clean;
            // this does not change the user's on-disk EPUB.
            let clean = try BookEditor(url: original)
            clean.optimizeAll()
            if clean.optimizationPreview?.isEmpty == false {
                try require(!clean.isDirty && clean.applyOptimizationPreview(), "Clean book batch preview/apply")
                try require(clean.isDirty, "Applying batch dirties draft")
                clean.undoOptimization()
                try require(!clean.isDirty, "Undo formatting-only batch restores clean status")
            }
            clean.cancelOptimizationPreview()
            let oldCSS = try editor.document.data(for: css.id)
            let oldChapter = try editor.document.data(for: chapter.id)
            do {
                try editor.document.replaceTextBatch([(path: css.id, text: "P{color:green}"), (path: chapter.id, text: "<broken>")])
                try require(false, "Invalid XML batch must fail")
            } catch {
                try require((try editor.document.data(for: css.id)) == oldCSS && (try editor.document.data(for: chapter.id)) == oldChapter, "Failed batch rolls back exact resource bytes")
            }
            try require(try Data(contentsOf: original) == originalBytes, "Preview, apply and Undo never write the EPUB before Save")
            editor.selectResource(chapter.id)
        }
        let changedText = editor.sourceText.replacingOccurrences(of: "</body>", with: "<p>Integration change.</p></body>")
        editor.sourceText = changedText
        editor.updatePreview()
        try require(editor.errorMessage == nil, "Edited preview")
        editor.metadata.title = "Проверка сохранения"
        editor.metadata.series = "Тестовый цикл"
        editor.metadata.publicationYear = "2026"
        editor.workspaceTab = "reader"
        editor.readerPath = chapter.id
        editor.readerFontSize = 23
        let language = editor.metadata.language
        let candidate = MetadataCandidate(id: "test", metadata: BookMetadata(title: "", language: "", publisher: "Проверочный издатель"), source: "Fixture")
        editor.apply(candidate)
        try require(editor.metadata.title == "Проверка сохранения" && editor.metadata.language == language, "Empty online fields preserve edits")
        let renamed = library.appendingPathComponent(BookNaming.filename(for: editor.metadata))
        try require(store.saveEditor(), "Save editor: \(store.errorMessage ?? "")")
        while store.isBusy { try await Task.sleep(nanoseconds: 10_000_000) }
        try require(!fm.fileExists(atPath: original.path) && fm.fileExists(atPath: renamed.path), "Rename succeeds")
        let saved = try EPUBDocument(url: renamed)
        try require(saved.metadata.title == "Проверка сохранения", "Metadata written inside EPUB")
        try require(store.editor?.workspaceTab == "reader" && store.editor?.readerPath == chapter.id && store.editor?.readerFontSize == 23, "Reading state survives save")
        try require(try saved.text(for: chapter.id) == changedText, "Edited XHTML written inside EPUB")
        try require(try fm.contentsOfDirectory(atPath: library.path).count == 1, "No files beside EPUB")
        let backupRoot = temp.appendingPathComponent("Data/Folio/Backups")
        let backups = try fm.contentsOfDirectory(at: backupRoot, includingPropertiesForKeys: nil)
        try require(backups.count == 1 && (try Data(contentsOf: backups[0])) == originalBytes, "Backup is exact original")
        guard let current = store.editor else { fatalError("Editor missing after save") }
        try require(store.confirmEditorCanClose() && store.editor === current, "Window-close confirmation preserves the scene until native teardown")
        let deletionEditor = try BookEditor(url: renamed)
        if let css = deletionEditor.resources.first(where: { $0.mediaType == "text/css" }) {
            let savedBytes = try Data(contentsOf: renamed)
            deletionEditor.selectResource(css.id)
            let plan = deletionEditor.resourceDeletionChanges(css.id)
            try require(plan?.contains(css.id) == true && deletionEditor.resources.contains(where: { $0.id == css.id }), "Deletion preview leaves document intact")
            try require(deletionEditor.deleteResource(css.id), "Editor deletion succeeds: \(deletionEditor.errorMessage ?? "")")
            try require(!deletionEditor.resources.contains(where: { $0.id == css.id }) && deletionEditor.selectedResource != css.id, "Deleted selection is replaced")
            try require(deletionEditor.issues.isEmpty && deletionEditor.isDirty, "Deleted draft remains valid and unsaved")
            try require(try Data(contentsOf: renamed) == savedBytes, "Resource deletion does not write original before Save")
        }
        let previousExclusions = UserDefaults.standard.object(forKey: "excludedBookPaths")
        defer {
            if let previousExclusions { UserDefaults.standard.set(previousExclusions, forKey: "excludedBookPaths") }
            else { UserDefaults.standard.removeObject(forKey: "excludedBookPaths") }
        }
        store.excludeBook(renamed)
        try require(store.books.isEmpty && fm.fileExists(atPath: renamed.path), "Remove from library preserves EPUB")
        store.refresh()
        while store.isBusy { try await Task.sleep(nanoseconds: 10_000_000) }
        try require(store.books.isEmpty && store.hasExcludedBooks, "Library exclusions survive refresh")
        store.restoreExcludedBooks()
        while store.isBusy { try await Task.sleep(nanoseconds: 10_000_000) }
        try require(store.books.count == 1 && !store.hasExcludedBooks, "Excluded book can be restored")
        let tree = LibraryTree.authors(store.books, includeCoauthors: false)
        try require(tree.count == 1 && tree[0].cycles.count == 1 && tree[0].cycles[0].books.count == 1, "Author cycle book hierarchy")
        current.metadata.title = "Unsaved change"
        let collision = library.appendingPathComponent(BookNaming.filename(for: current.metadata))
        try originalBytes.write(to: collision)
        let savedBytes = try Data(contentsOf: renamed)
        try require(!store.saveEditor(), "Filename collision must be refused")
        try require(try Data(contentsOf: renamed) == savedBytes, "Collision keeps current book intact")
        try fm.removeItem(at: collision)
        try originalBytes.write(to: renamed)
        try require(!store.saveEditor(), "Concurrent external change must be refused")
        try require(try Data(contentsOf: renamed) == originalBytes, "External changes preserved")
        store.editor = nil
        print("PASS library scan, editor, repeated preview, binary resource, optimization, metadata merge, save+rename, backup, collision and concurrent-change integration")
        try await ReadingPositionRegression.run(fixtures: fixtures, root: temp)
        try await LibraryMaintenanceRegression.run(fixtures: fixtures, root: temp)
        try await TextSearchExportRegression.run(fixtures: fixtures, root: temp)
    }
}
