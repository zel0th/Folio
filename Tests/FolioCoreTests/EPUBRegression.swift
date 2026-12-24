import Foundation
import AppKit
#if !FOLIO_STANDALONE_TESTS
@testable import FolioCore
#endif

private enum RegressionError: Error { case failed(String) }
private func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !condition() { throw RegressionError.failed(message) }
}

private func fixtureEntries(version: String = "3.0") -> [String: Data] {
    let opf = """
    <?xml version="1.0" encoding="UTF-8"?>
    <package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf" version="\(version)" unique-identifier="book-id">
      <metadata>
        <dc:identifier id="book-id">urn:uuid:example</dc:identifier>
        <dc:title>Старое название</dc:title>
        <dc:creator id="author" opf:role="aut" opf:file-as="Original, Author">Автор книги</dc:creator>
        <dc:creator id="translator" opf:role="trl">Переводчик</dc:creator>
        <dc:language>ru</dc:language>
        <dc:date>2000-05-17</dc:date>
        <meta name="custom:preserve" content="Do not remove"/>
        <meta property="belongs-to-collection" id="imprint">Издательская коллекция</meta>
        <meta refines="#imprint" property="collection-type">set</meta>
        <meta name="cover" content="cover"/>
      </metadata>
      <manifest>
        <item id="chapter" href="Text/chapter.xhtml" media-type="application/xhtml+xml"/>
        <item id="css" href="Styles/book.css" media-type="text/css"/>
        <item id="cover" href="Images/cover.png" media-type="image/png" properties="cover-image"/>
      </manifest>
      <spine><itemref idref="chapter"/></spine>
    </package>
    """
    let chapter = """
    <?xml version="1.0" encoding="UTF-8"?>
    <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Глава</title><link rel="stylesheet" type="text/css" href="../Styles/book.css"/></head><body><img src="../Images/cover.png" alt="Обложка"/><p>Первый <em>текст</em> книги.</p><pre>  пробелы\n    сохранить</pre></body></html>
    """
    return [
        "mimetype": Data("application/epub+zip".utf8),
        "META-INF/container.xml": Data("<container xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\" version=\"1.0\"><rootfiles><rootfile full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles></container>".utf8),
        "OEBPS/content.opf": Data(opf.utf8), "OEBPS/Text/chapter.xhtml": Data(chapter.utf8),
        "OEBPS/Styles/book.css": Data("p { font-size: 1em; }\npre { white-space: pre-wrap; }".utf8),
        "OEBPS/Images/cover.png": pngData(),
        "META-INF/extra.xml": Data("<extra>preserved</extra>".utf8)
    ]
}

private func pngData() -> Data {
    // A valid 1 x 1 PNG.
    Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
}

func runEPUBRegressions() throws {
    let fm = FileManager.default
    let temp = fm.temporaryDirectory.appendingPathComponent("folio-core-tests-" + UUID().uuidString)
    try fm.createDirectory(at: temp, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: temp) }
    let source = temp.appendingPathComponent("source.epub")
    let initial = fixtureEntries()
    try ZIPArchive(entries: initial).encoded().write(to: source)
    let textSnapshot = try EPUBDocument.makeTextIndex(url: source)
    try require(textSnapshot.chapters.first?.text.contains("Первый текст книги.") == true &&
                textSnapshot.skippedChapters == 0, "Text index reads actual body text")
    var badChapter = initial
    badChapter["OEBPS/Text/chapter.xhtml"] = Data("<html><body>broken".utf8)
    let invalidText = temp.appendingPathComponent("invalid-text.epub")
    try ZIPArchive(entries: badChapter).encoded().write(to: invalidText)
    let partial = try EPUBDocument.makeTextIndex(url: invalidText)
    try require(partial.chapters.isEmpty && partial.skippedChapters == 1, "Malformed chapter is explicitly omitted")
    let invalidDiagnostics = try EPUBDocument(url: invalidText).detailedValidation()
    try require(invalidDiagnostics.issues.contains(where: { $0.code == .invalidXML && $0.resource == "OEBPS/Text/chapter.xhtml" }), "Malformed XHTML identified by archive path")
    try fm.removeItem(at: invalidText)
    let tooLarge = Data(("<html><body><p>" + String(repeating: "x", count: EPUBTextIndex.maximumChapterSourceBytes) + "</p></body></html>").utf8)
    badChapter["OEBPS/Text/chapter.xhtml"] = tooLarge
    try ZIPArchive(entries: badChapter).encoded().write(to: invalidText)
    let bounded = try EPUBDocument.makeTextIndex(url: invalidText)
    try require(bounded.chapters.isEmpty && bounded.skippedChapters == 1, "Oversized text document is omitted rather than cached partially")
    try fm.removeItem(at: invalidText)
    var entitiesChapter = initial
    entitiesChapter["OEBPS/Text/chapter.xhtml"] = Data("<!DOCTYPE html [<!ENTITY x SYSTEM 'https://example.invalid/never-fetch'>]><html><body>&x;</body></html>".utf8)
    try ZIPArchive(entries: entitiesChapter).encoded().write(to: invalidText)
    let unsafeText = try EPUBDocument.makeTextIndex(url: invalidText)
    try require(unsafeText.chapters.isEmpty && unsafeText.skippedChapters == 1, "Custom entities never enter the text index")
    try fm.removeItem(at: invalidText)
    let book = try EPUBDocument(url: source)
    try require(book.metadata.authors == ["Автор книги"], "Translator must not be interpreted as author")
    try require(book.metadata.series.isEmpty, "Publisher collection must not be interpreted as series")
    try require(book.metadata.publicationYear == "2000", "Publication year parsing")
    try require(book.readingOrder.map(\.id) == ["OEBPS/Text/chapter.xhtml"], "Spine resolution")
    let originalText = try book.text(for: "OEBPS/Text/chapter.xhtml")
    var metadata = book.metadata
    metadata.title = "Новое название & <символы>"
    metadata.authors = ["Аластер Рейнольдс"]
    metadata.series = "Пространство откровения"
    metadata.seriesIndex = "2"
    metadata.description = "Аннотация <с тегами> & кавычками"
    try book.updateMetadata(metadata)
    try book.setCover(data: pngData())
    let updated = originalText.replacingOccurrences(of: "Первый", with: "Новый")
    try book.updateText(updated, for: "OEBPS/Text/chapter.xhtml")
    try book.save(to: source)
    let after = try EPUBDocument(url: source)
    try require(after.metadata == metadata, "Metadata roundtrip")
    try require(try after.text(for: "OEBPS/Text/chapter.xhtml") == updated, "XHTML changes survive save")
    try require(after.coverData == pngData(), "Cover embedded in EPUB")
    let archive = try ZIPArchive(data: Data(contentsOf: source))
    let opf = String(data: archive.entries["OEBPS/content.opf"]!, encoding: .utf8)!
    try require(opf.contains("Переводчик"), "Translator metadata preserved")
    try require(opf.contains("custom:preserve"), "Unknown metadata preserved")
    try require(opf.contains("Издательская коллекция"), "Other collection preserved")
    try require(opf.contains("2000-05-17"), "Full publication date preserved")
    try require(archive.entries["META-INF/extra.xml"] == initial["META-INF/extra.xml"], "Unknown resource preserved")
    let files = try fm.contentsOfDirectory(atPath: temp.path)
    try require(files == ["source.epub"], "No metadata sidecars or backup files")
    let preview = temp.appendingPathComponent("preview")
    try after.extractPreview(to: preview)
    try require(fm.fileExists(atPath: preview.appendingPathComponent("OEBPS/Text/chapter.xhtml").path), "Safe preview extraction")
    do { try after.extractPreview(to: preview); throw RegressionError.failed("Existing preview directory should be rejected") } catch is EPUBError { }
    let beforeInvalid = try Data(contentsOf: source)
    do { try after.updateText("<html><body>broken", for: "OEBPS/Text/chapter.xhtml"); throw RegressionError.failed("Malformed XHTML must fail") } catch is EPUBError { }
    try require(try Data(contentsOf: source) == beforeInvalid, "Bad edits cannot mutate original")

    metadata.series = ""; metadata.seriesIndex = ""; try after.updateMetadata(metadata); try after.save(to: source)
    try require(try EPUBDocument(url: source).metadata.series.isEmpty, "Clearing series works")

    var standalone = BookMetadata(title: "Книга", authors: ["Автор"], publicationYear: "2020")
    try require(BookNaming.filename(for: standalone) == "Автор_Книга.epub", "Standalone naming has no year")
    standalone.series = "Цикл"
    try require(BookNaming.filename(for: standalone) == "2020_Автор_Цикл_Книга.epub", "Series naming")
    standalone.title = "../../путь\\книга: ?*"
    let safeName = BookNaming.filename(for: standalone)
    try require(!safeName.contains("/") && !safeName.contains("\\") && !safeName.contains(":"), "Filename safety")

    var drm = initial
    drm["META-INF/encryption.xml"] = Data("<encryption><EncryptedData><EncryptionMethod Algorithm=\"http://www.w3.org/2001/04/xmlenc#aes128-cbc\"/></EncryptedData></encryption>".utf8)
    try ZIPArchive(entries: drm).encoded().write(to: source)
    do { _ = try EPUBDocument(url: source); throw RegressionError.failed("DRM must fail") } catch is EPUBError { }
    var traversal = initial
    traversal["META-INF/container.xml"] = Data("<container><rootfiles><rootfile full-path=\"../../outside.opf\"/></rootfiles></container>".utf8)
    try ZIPArchive(entries: traversal).encoded().write(to: source)
    do { _ = try EPUBDocument(url: source); throw RegressionError.failed("Escaping OPF path must fail") } catch is EPUBError { }
    var entities = initial
    entities["META-INF/container.xml"] = Data("<!DOCTYPE container [<!ENTITY x SYSTEM 'file:///etc/passwd'>]><container>&x;</container>".utf8)
    try ZIPArchive(entries: entities).encoded().write(to: source)
    do { _ = try EPUBDocument(url: source); throw RegressionError.failed("Custom XML entity must fail") } catch is EPUBError { }

    // EPUB 2 keeps calibre series while EPUB 3 also writes standard collection metadata.
    try ZIPArchive(entries: fixtureEntries(version: "2.0")).encoded().write(to: source)
    let legacy = try EPUBDocument(url: source)
    var legacyMeta = legacy.metadata; legacyMeta.series = "Цикл"; legacyMeta.seriesIndex = "1"
    try legacy.updateMetadata(legacyMeta); try legacy.save(to: source)
    try require(try EPUBDocument(url: source).metadata.series == "Цикл", "EPUB 2 metadata save")

    // Changing an ISBN must never change the key for IDPF/Adobe obfuscated fonts.
    var obfuscated = initial
    obfuscated["META-INF/encryption.xml"] = Data("<encryption><EncryptedData><EncryptionMethod Algorithm=\"http://www.idpf.org/2008/embedding\"/></EncryptedData></encryption>".utf8)
    try ZIPArchive(entries: obfuscated).encoded().write(to: source)
    let fontBook = try EPUBDocument(url: source)
    var fontMetadata = fontBook.metadata; fontMetadata.identifier = "9781234567890"
    try fontBook.updateMetadata(fontMetadata); try fontBook.save(to: source)
    let fontArchive = try ZIPArchive(data: Data(contentsOf: source))
    let fontOPF = String(data: fontArchive.entries["OEBPS/content.opf"]!, encoding: .utf8)!
    try require(fontOPF.contains("id=\"book-id\">urn:uuid:example"), "Obfuscated font key must remain unchanged")
    try require(fontOPF.contains("unique-identifier=\"book-id\""), "Primary identifier reference must remain unchanged")
    try require(try EPUBDocument(url: source).metadata.identifier == "9781234567890", "Edited secondary identifier roundtrip")
    fontMetadata.identifier = "9780987654321"
    try fontBook.updateMetadata(fontMetadata); try fontBook.save(to: source)
    try require(try EPUBDocument(url: source).metadata.identifier == "9780987654321", "Secondary identifier remains editable")

    // Cover format changes must not unmanifest an image still referenced from CSS.
    var jpegFixture = initial
    jpegFixture["OEBPS/content.opf"] = Data(String(data: initial["OEBPS/content.opf"]!, encoding: .utf8)!.replacingOccurrences(of: "cover.png", with: "cover.jpg").replacingOccurrences(of: "image/png", with: "image/jpeg").utf8)
    jpegFixture["OEBPS/Text/chapter.xhtml"] = Data(originalText.replacingOccurrences(of: "cover.png", with: "cover.jpg").utf8)
    jpegFixture["OEBPS/Styles/book.css"] = Data("body { background-image: url('../Images/cover.jpg'); }".utf8)
    let jpeg = NSBitmapImageRep(data: pngData())!.representation(using: .jpeg, properties: [:])!
    jpegFixture.removeValue(forKey: "OEBPS/Images/cover.png")
    jpegFixture["OEBPS/Images/cover.jpg"] = jpeg
    try ZIPArchive(entries: jpegFixture).encoded().write(to: source)
    let coverBook = try EPUBDocument(url: source)
    try coverBook.setCover(data: pngData()); try coverBook.save(to: source)
    let newCoverBook = try EPUBDocument(url: source)
    try require(newCoverBook.coverData == pngData(), "New PNG cover selected")
    try require(newCoverBook.resources.contains { $0.id == "OEBPS/Images/cover.jpg" && $0.mediaType == "image/jpeg" }, "Shared old image remains manifested")
    try require(try newCoverBook.text(for: "OEBPS/Styles/book.css").contains("cover.jpg"), "Original CSS reference preserved")
    try require(try newCoverBook.text(for: "OEBPS/Text/chapter.xhtml").contains("../folio-cover.png"), "Cover page image follows replacement")
    let changedCoverArchive = try ZIPArchive(data: Data(contentsOf: source))
    try require(changedCoverArchive.entries["OEBPS/Images/cover.jpg"] == jpeg, "Shared original image preserved")

    // OPF/DC prefixes can differ from the familiar default/`dc` spellings.
    var prefixed = initial
    var prefixedOPF = String(data: initial["OEBPS/content.opf"]!, encoding: .utf8)!
    for element in ["package", "metadata", "manifest", "spine", "itemref", "item", "meta"] {
        prefixedOPF = prefixedOPF.replacingOccurrences(of: "<" + element + " ", with: "<opf:" + element + " ")
            .replacingOccurrences(of: "<" + element + ">", with: "<opf:" + element + ">")
            .replacingOccurrences(of: "</" + element + ">", with: "</opf:" + element + ">")
    }
    prefixedOPF = prefixedOPF.replacingOccurrences(of: "xmlns:dc=", with: "xmlns:d=").replacingOccurrences(of: "dc:", with: "d:")
    prefixed["OEBPS/content.opf"] = Data(prefixedOPF.utf8)
    try ZIPArchive(entries: prefixed).encoded().write(to: source)
    let prefixedBook = try EPUBDocument(url: source)
    var prefixedMetadata = prefixedBook.metadata; prefixedMetadata.title = "Префиксы"; prefixedMetadata.series = "Цикл"
    try prefixedBook.updateMetadata(prefixedMetadata); try prefixedBook.save(to: source)
    try require(try EPUBDocument(url: source).metadata == prefixedMetadata, "Prefixed namespaces roundtrip")
}

#if FOLIO_STANDALONE_TESTS
@main struct CoreRegressionRunner {
    static func main() throws {
        #if !EPUB_ONLY_TESTS
        try runZIPRegressions()
        print("PASS ZIP archive regressions")
        try runOptimizerRegressions()
        print("PASS HTML/CSS optimizer regressions")
        #endif
        try runEPUBRegressions()
        print("PASS EPUB metadata, cover, content, naming, safety and EPUB 2/3 regressions")
    }
}
#endif
