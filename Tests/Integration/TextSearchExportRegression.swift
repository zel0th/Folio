import Foundation
import FolioCore
import Darwin

@MainActor
enum TextSearchExportRegression {
    static func run(fixtures: [URL], root: URL) async throws {
        let fm = FileManager.default
        let folder = root.appendingPathComponent("SearchBooks", isDirectory: true)
        let cacheDir = root.appendingPathComponent("SearchCache", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let first = folder.appendingPathComponent("search-a.epub")
        let second = folder.appendingPathComponent("search-b.epub")
        let bad = folder.appendingPathComponent("bad.epub")
        try fm.copyItem(at: fixtures[0], to: first)
        try fm.copyItem(at: fixtures[1], to: second)
        try Data("not an EPUB".utf8).write(to: bad)
        let doc = try EPUBDocument(url: first)
        let chapter = doc.readingOrder[0].id
        let originalText = try doc.text(for: chapter)
        // Regression: empty self-closing title must not conceal the subsequent body.
        let emptyTitleChapter = originalText.replacingOccurrences(of: "(?s)<head>.*?</head>",
                                                                  with: "<head><title/></head>", options: .regularExpression)
        try require(emptyTitleChapter.contains("<head><title/></head>"), "Empty-title-head fixture is active")
        let text = emptyTitleChapter.replacingOccurrences(of: "</body>", with: """
            <p>Жёлтый <em>маяк</em> 🌊</p><p><span>пере</span>ход</p>
            <script>secret-script-needle</script><style>secret-style-needle</style>
            <p hidden="hidden">secret-hidden-needle</p><img src="absent-image.png" alt="missing"/>
            <a href="https://example.invalid/never-fetch">external</a>
            </body>
            """)
        try doc.updateText(text, for: chapter)
        try doc.save(to: first)
        let source = try Data(contentsOf: first)
        let secondDoc = try EPUBDocument(url: second)
        var sameTitle = secondDoc.metadata
        sameTitle.title = doc.metadata.title
        try secondDoc.updateMetadata(sameTitle, fields: [.title])
        try secondDoc.save(to: second)
        try require(try EPUBDocument(url: second).metadata.title == doc.metadata.title, "Two distinct EPUBs share the same metadata title")
        let secondSource = try Data(contentsOf: second)
        let direct = try EPUBDocument.makeTextIndex(url: first)
        try require(direct.skippedChapters == 0 && direct.chapters.count == 1, "Reading-order text extracted")
        try require(direct.chapters[0].text.contains("Жёлтый маяк 🌊") && direct.chapters[0].text.contains("переход"), "Body text preserves inline word/phrase boundaries")
        try require(!direct.chapters[0].text.contains("secret-") && !direct.chapters[0].text.contains("</p>"), "Scripts, styles, hidden content and markup omitted")

        let books = [
            LibraryTextSearchBook(url: first, title: doc.metadata.title, author: "Test"),
            LibraryTextSearchBook(url: second, title: doc.metadata.title, author: "Test"),
            LibraryTextSearchBook(url: bad, title: "Bad", author: "")
        ]
        let cache = LibraryTextCache(directory: cacheDir)
        let engine = LibraryTextSearchEngine(cache: cache)
        let report = try await engine.search(books: books, query: "желтый  МАЯК")
        try require(report.matchCount == 1 && report.hits.count == 1 && report.hits[0].chapter == chapter && report.hits[0].book.url == first, "Empty-title XHTML body is searchable; lowercase е matches fixture ё, and duplicate titles remain edition-scoped")
        try require(report.searched == 2 && report.omissionCount == 1 && report.cachedBooks == 0, "Unreadable book is reported instead of silently omitted")
        let hit = report.hits[0]
        let yo = try await engine.search(books: books, query: "ЖЁЛТЫЙ МАЯК")
        try require(yo.matchCount == 1 && yo.hits[0].id == hit.id, "Explicit uppercase ё query finds the same fixture chapter")
        let common = try await engine.search(books: books, query: "тишины")
        try require(Set(common.hits.map(\.book.url)) == Set([first, second]), "Same-title editions have separate result identities")
        let warm = try await engine.search(books: books, query: "переход")
        try require(warm.cachedBooks == 2 && warm.matchCount == 1, "Unchanged ebooks use cached reading-order text")
        let entries = try fm.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: nil)
        try require(entries.count == 2, "One cache entry per searchable edition")
        try require((try fm.attributesOfItem(atPath: cacheDir.path)[.posixPermissions] as? NSNumber)?.intValue == 0o700, "Private cache directory")
        for entry in entries {
            try require((try fm.attributesOfItem(atPath: entry.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600, "Private cache file")
            try Data("broken cache".utf8).write(to: entry)
        }
        let rebuilt = try await engine.search(books: books, query: "Жёлтый маяк")
        try require(rebuilt.cachedBooks == 0 && rebuilt.matchCount == 1, "Damaged cache is disposable and rebuilt")
        let hidden = try await engine.search(books: books, query: "secret-script-needle")
        try require(hidden.matchCount == 0, "No script content hit")
        let stylesheet = try await engine.search(books: books, query: "secret-style-needle")
        try require(stylesheet.matchCount == 0, "No CSS content hit")
        let invisible = try await engine.search(books: books, query: "secret-hidden-needle")
        try require(invisible.matchCount == 0, "No hidden paragraph hit")
        let cancelled = Task { try await engine.search(books: books, query: "маяк") }
        cancelled.cancel()
        do { _ = try await cancelled.value; fatalError("Cancelled search should not return a report") }
        catch is CancellationError {}
        try require(try Data(contentsOf: first) == source && Data(contentsOf: second) == secondSource, "Search and cancellation do not edit EPUBs")
        setenv("FOLIO_LIBRARY", folder.path, 1)
        let store = LibraryStore(loadLibrary: false)
        store.openDocument(BookOpenRequest(url: hit.book.url, mode: "reader", searchChapter: hit.chapter, searchStamp: hit.stamp))
        try require(store.editor?.readerPath == chapter && store.editor?.workspaceTab == "reader", "Search opens the matching chapter via normal book-open request")
        store.editor = nil
        let externalCopy = root.appendingPathComponent("external-replacement.epub")
        try fm.copyItem(at: first, to: externalCopy)
        let changed = try EPUBDocument(url: externalCopy)
        try changed.updateText(text.replacingOccurrences(of: "Жёлтый", with: "Синий"), for: chapter)
        try changed.save(to: externalCopy)
        try Data(contentsOf: externalCopy).write(to: first, options: .atomic)
        let replacement = try Data(contentsOf: first)
        let after = try await engine.search(books: books, query: "жёлтый маяк")
        try require(after.matchCount == 0 && after.cachedBooks == 1, "Replacing a book invalidates only its cache")
        store.openDocument(BookOpenRequest(url: hit.book.url, mode: "reader", searchChapter: hit.chapter, searchStamp: hit.stamp))
        try require(store.editor == nil && store.errorMessage != nil, "A stale result cannot open a replacement edition")
        let unrelated = cacheDir.appendingPathComponent("unrelated.plist")
        try Data("keep".utf8).write(to: unrelated)
        try await engine.clearCache()
        try require(try fm.contentsOfDirectory(atPath: cacheDir.path) == ["unrelated.plist"], "Clear cache removes only search snapshots")

        let diagnostics = try EPUBDocument(url: first).detailedValidation()
        try require(diagnostics.issues.contains(where: {
            $0.code == .missingLinkedResource && $0.resource == chapter && $0.reference == "absent-image.png"
        }), "Missing relative resource has exact chapter and link")
        try require(!diagnostics.issues.contains(where: { $0.reference == "https://example.invalid/never-fetch" }), "External link is not fetched or diagnosed as a missing local file")
        try require(diagnostics.issues.count <= EPUBDiagnosticReport.rowLimit, "Diagnostic rows are bounded")

        let anchor = ReaderTextAnchor(message: ["offset": 3, "prefix": "А", "suffix": "🌊"])!
        let pos = ReaderPosition(chapter: chapter, anchor: anchor)
        let notes = [
            ReaderAnnotation(kind: .bookmark, position: pos, quote: "", note: ""),
            ReaderAnnotation(kind: .highlight, position: pos, quote: "Текст <b> 🌊", note: ""),
            ReaderAnnotation(kind: .note, position: pos, quote: "Выбранный текст", note: "Строка 1\nСтрока 2\n**жёлтый** [ссылка](url) & <тег>")
        ]
        var metadata = doc.metadata
        metadata.title = "../Поиск: текст"
        let markdown = AnnotationMarkdownExport.render(metadata: metadata, annotations: notes, chapterTitles: [chapter: "Глава теста"], language: "en")
        let filename = AnnotationMarkdownExport.suggestedFilename(metadata: metadata)
        try require(filename.hasSuffix(".md") && !filename.contains("/") && !filename.contains(":"), "Suggested plain Markdown filename is safe")
        try require(markdown.contains("Bookmark") && markdown.contains("Highlight") && markdown.contains("Note") && markdown.contains("Глава теста"), "Every annotation kind and chapter context is exported")
        try require(markdown.contains("> Текст &lt;b&gt; 🌊") && markdown.contains("Строка 1\nСтрока 2"), "Quote, Unicode and multiline user notes preserved as literal text")
        try require(markdown.contains(#"\*\*жёлтый\*\* \[ссылка\]\(url\) &amp; &lt;тег&gt;"#), "Markdown punctuation and Cyrillic are exported as literal text")
        let exported = root.appendingPathComponent(filename)
        try AnnotationMarkdownExport.write(markdown, to: exported)
        try require(try Data(contentsOf: exported) == Data(markdown.utf8), "Plain UTF-8 Markdown")
        do { try AnnotationMarkdownExport.write("replacement", to: exported); fatalError("Export cannot overwrite") } catch {}
        try require(try Data(contentsOf: exported) == Data(markdown.utf8), "Existing export remains unchanged")
        let symlink = root.appendingPathComponent("linked.md")
        try fm.createSymbolicLink(at: symlink, withDestinationURL: exported)
        do { try AnnotationMarkdownExport.write("replacement", to: symlink); fatalError("Export cannot follow an existing symlink") } catch {}
        try require(try Data(contentsOf: exported) == Data(markdown.utf8), "Symlink destination remains unchanged")
        try require(!LibraryTextSearchEngine.canSearch(String(repeating: "a", count: 4100)), "Query input has a fixed limit")
        try require(try Data(contentsOf: first) == replacement && Data(contentsOf: second) == secondSource, "Diagnostic and export commands do not change books")
        print("PASS text search, private cache reuse/corruption/clear, cancellation, chapter opening, changed file rejection, structured EPUB diagnostics and Markdown no-overwrite export")
    }
}
