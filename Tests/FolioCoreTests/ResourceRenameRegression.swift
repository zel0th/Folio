import Foundation
#if !FOLIO_RENAME_STANDALONE_TESTS && !FOLIO_STANDALONE_TESTS
@testable import FolioCore
#endif

private func renameRequire(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !condition() { throw NSError(domain: "FolioRenameRegression", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}

private func renameFixture() -> [String: Data] {
    let opf = #"""
    <package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/" version="3.0" unique-identifier="identity">
      <metadata><dc:identifier id="identity">urn:uuid:rename-fixture</dc:identifier><dc:title>Rename fixture</dc:title><dc:language>en</dc:language><meta name="cover" content="cover"/></metadata>
      <manifest>
        <item id="cover" href="Images/cover.jpg" media-type="image/jpeg" properties="cover-image"/>
        <item id="other" href="Images/other.jpg" media-type="image/jpeg"/>
        <item id="chapter" href="Text/chapter.xhtml" media-type="application/xhtml+xml" media-overlay="smil"/>
        <item id="base" href="Text/base.xhtml" media-type="application/xhtml+xml"/>
        <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
        <item id="svg" href="Images/diagram.svg" media-type="image/svg+xml"/>
        <item id="css" href="Styles/main.css" media-type="text/css"/>
        <item id="theme" href="Styles/theme.css" media-type="text/css"/>
        <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
        <item id="smil" href="overlay.smil" media-type="application/smil+xml"/>
        <item id="font" href="Fonts/body.ttf" media-type="font/ttf"/>
      </manifest>
      <spine toc="ncx"><itemref idref="chapter"/></spine>
      <guide><reference type="cover" title="Cover" href="Text/chapter.xhtml#cover"/></guide>
    </package>
    """#
    let chapter = #"""
    <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Chapter</title><link rel="stylesheet" href="../Styles/main.css"/></head><body>
      <img id="cover" src="../Images/cover.jpg?quality=1#cover" srcset="../Images/cover.jpg 1x, ../Images/other.jpg 2x"/>
      <img src="/OPS/Images/cover.jpg"/>
      <img src="https://example.org/OPS/Images/cover.jpg"/>
      <div style="background-image:url('../Images/cover.jpg')">Text remains cover.jpg.</div>
      <div xml:base="../Images/"><img src="cover.jpg"/></div>
      <a href="chapter.xhtml#cover">Self</a><a href="#cover">Fragment</a>
    </body></html>
    """#
    let baseHTML = #"<html xmlns="http://www.w3.org/1999/xhtml"><head><base href="../Images/"/><title>Base</title></head><body><img src="cover.jpg"/></body></html>"#
    let css = #"""
    @import "theme.css" screen;
    /* url('../Images/cover.jpg') must remain a comment */
    .page { background: url('../Images/co\76 er.jpg#background'); content: "cover.jpg"; }
    .other { background: URL( ../Images/cover.jpg?size=2 ); }
    .escaped { background: u\72l('../Images/cover.jpg#escaped'); }
    .set { background: image-set('../Images/cover.jpg' 1x, '../Images/other.jpg' 2x); }
    .external { background: url('https://example.org/OPS/Images/cover.jpg'); }
    @font-face { font-family: Body; src: url('../Fonts/body.ttf'); }
    """#
    let strings = [
        "mimetype": "application/epub+zip",
        "META-INF/container.xml": #"<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#,
        "META-INF/encryption.xml": #"<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><EncryptedData xmlns="http://www.w3.org/2001/04/xmlenc#"><EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/><CipherData><CipherReference URI="OPS/Fonts/body.ttf"/></CipherData></EncryptedData></encryption>"#,
        "OPS/content.opf": opf,
        "OPS/Text/chapter.xhtml": chapter,
        "OPS/Text/base.xhtml": baseHTML,
        "OPS/nav.xhtml": #"<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Contents</title></head><body><nav><ol><li><a href="Text/chapter.xhtml#cover">Chapter</a></li></ol></nav></body></html>"#,
        "OPS/Images/diagram.svg": #"<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink"><image xlink:href="cover.jpg#svg"/><style>.a {fill: url('cover.jpg#style');}</style></svg>"#,
        "OPS/Styles/main.css": css,
        "OPS/Styles/theme.css": "body { color: black; }",
        "OPS/toc.ncx": #"<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/"><navMap><navPoint><content src="Text/chapter.xhtml#cover"/></navPoint></navMap></ncx>"#,
        "OPS/overlay.smil": #"<smil xmlns="http://www.w3.org/ns/SMIL"><body><seq><par><text src="Text/chapter.xhtml#cover"/></par></seq></body></smil>"#
    ]
    var entries = strings.mapValues { Data($0.utf8) }
    entries["OPS/Images/cover.jpg"] = Data([1, 2, 3, 4])
    entries["OPS/Images/other.jpg"] = Data([5, 6, 7, 8])
    entries["OPS/Fonts/body.ttf"] = Data([9, 10, 11, 12])
    return entries
}

func runResourceRenameRegressions() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("folio-rename-\(UUID().uuidString)")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let url = root.appendingPathComponent("rename.epub")
    try ZIPArchive(entries: renameFixture()).encoded().write(to: url)
    let book = try EPUBDocument(url: url)
    let originalBytes = try book.data(for: "OPS/Images/cover.jpg")
    let newImage = "OPS/Images/Обложка книги.jpg"
    let changes = try book.renameResource(from: "OPS/Images/cover.jpg", to: newImage)
    try renameRequire(changes.contains("OPS/content.opf") && changes.contains("OPS/Text/chapter.xhtml") && changes.contains("OPS/Styles/main.css"), "Changed resource paths reported")
    try renameRequire(try book.data(for: newImage) == originalBytes && book.coverData == originalBytes, "Image and cover identity preserved")
    try renameRequire(!book.resources.contains(where: { $0.id == "OPS/Images/cover.jpg" }), "Old resource removed from manifest")
    let encodedName = "Обложка книги.jpg".addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!
    let chapter = try book.text(for: "OPS/Text/chapter.xhtml")
    try renameRequire(chapter.contains("../Images/" + encodedName + "?quality=1#cover"), "Query and fragment preserved")
    try renameRequire(chapter.contains("/OPS/Images/" + encodedName), "Archive-root URL preserved")
    try renameRequire(chapter.contains("https://example.org/OPS/Images/cover.jpg"), "External URL unchanged")
    try renameRequire(chapter.contains("Text remains cover.jpg."), "Prose unchanged")
    try renameRequire(chapter.contains(encodedName + " 1x, ../Images/other.jpg 2x"), "srcset candidates updated")
    let css = try book.text(for: "OPS/Styles/main.css")
    try renameRequire(css.contains("../Images/" + encodedName + "#background"), "CSS escaped URL decoded and rewritten")
    try renameRequire(css.contains("../Images/" + encodedName + "#escaped"), "Escaped CSS function name rewritten")
    try renameRequire(css.contains("image-set('../Images/" + encodedName + "' 1x"), "CSS image-set strings updated")
    try renameRequire(css.contains("url('../Images/cover.jpg') must remain a comment") && css.contains("content: \"cover.jpg\""), "CSS comments and ordinary strings retained")
    let svg = try book.text(for: "OPS/Images/diagram.svg")
    try renameRequire(svg.contains(encodedName + "#svg") && svg.contains(encodedName + "#style"), "SVG xlink and embedded CSS updated")
    try renameRequire(try book.text(for: "OPS/Text/base.xhtml").contains("src=\"" + encodedName + "\""), "HTML base respected")
    try book.renameResource(from: "OPS/Text/chapter.xhtml", to: "OPS/Text/renamed.xhtml")
    try renameRequire(book.readingOrder.first?.id == "OPS/Text/renamed.xhtml", "Reading order follows renamed chapter")
    try renameRequire(try book.text(for: "OPS/Text/renamed.xhtml").contains("renamed.xhtml#cover"), "Self URL updated")
    try renameRequire(try book.text(for: "OPS/Text/renamed.xhtml").contains("href=\"#cover\""), "Fragment-only links unchanged")
    try renameRequire(try book.text(for: "OPS/nav.xhtml").contains("Text/renamed.xhtml#cover"), "EPUB 3 navigation updated")
    try renameRequire(try book.text(for: "OPS/toc.ncx").contains("Text/renamed.xhtml#cover"), "NCX navigation updated")
    try book.renameResource(from: "OPS/Fonts/body.ttf", to: "OPS/Fonts/renamed.ttf")
    try book.renameResource(from: "OPS/Styles/theme.css", to: "OPS/Styles/new-theme.css")
    try renameRequire(try book.text(for: "OPS/Styles/main.css").contains("@import \"new-theme.css\""), "CSS import updated")
    try book.save(to: url)
    let archive = try ZIPArchive(data: Data(contentsOf: url))
    let encryption = String(data: archive.entries["META-INF/encryption.xml"]!, encoding: .utf8)!
    try renameRequire(encryption.contains("OPS/Fonts/renamed.ttf"), "Root-relative font encryption URI updated")
    try renameRequire(String(data: archive.entries["OPS/overlay.smil"]!, encoding: .utf8)!.contains("Text/renamed.xhtml#cover"), "SMIL references updated")
    try renameRequire(String(data: archive.entries["OPS/content.opf"]!, encoding: .utf8)!.contains("Text/renamed.xhtml#cover"), "OPF guide updated")
    _ = try EPUBDocument(url: url)
    let beforeCollision = try Data(contentsOf: url)
    do { try book.renameResource(from: newImage, to: "OPS/Images/other.jpg"); throw NSError(domain: "collision accepted", code: 1) } catch is EPUBError { }
    try book.save(to: url)
    try renameRequire(try Data(contentsOf: url) == beforeCollision, "Collision leaves archive intact")
    for invalid in ["OPS/Images/../evil.jpg", "OPS/Images/cover.png", "OPS/Images/unsafe?.jpg"] {
        do { try book.renameResource(from: newImage, to: invalid); throw NSError(domain: "unsafe name accepted", code: 1) } catch is EPUBError { }
    }

    // Dynamic script paths cannot be safely inferred; refusal is transactional.
    var scripted = renameFixture()
    let originalChapter = String(data: scripted["OPS/Text/chapter.xhtml"]!, encoding: .utf8)!
    scripted["OPS/Text/chapter.xhtml"] = Data(originalChapter.replacingOccurrences(of: "</body>", with: "<script>let name = 'cover' + '.jpg';</script></body>").utf8)
    try ZIPArchive(entries: scripted).encoded().write(to: url)
    let scriptBook = try EPUBDocument(url: url)
    do { try scriptBook.renameResource(from: "OPS/Images/cover.jpg", to: "OPS/Images/new.jpg"); throw NSError(domain: "dynamic rename accepted", code: 1) } catch is EPUBError { }
    try renameRequire(try scriptBook.data(for: "OPS/Images/cover.jpg") == originalBytes, "Script refusal preserves old resource")
    try renameRequire(!scriptBook.resources.contains(where: { $0.id == "OPS/Images/new.jpg" }), "Script refusal preserves manifest")

    var js = renameFixture()
    let opf = String(data: js["OPS/content.opf"]!, encoding: .utf8)!
    js["OPS/content.opf"] = Data(opf.replacingOccurrences(of: "</manifest>", with: "<item id=\"script\" href=\"Scripts/book.js\" media-type=\"application/javascript\"/></manifest>").utf8)
    js["OPS/Scripts/book.js"] = Data("let original = 1;".utf8)
    try ZIPArchive(entries: js).encoded().write(to: url)
    let jsBook = try EPUBDocument(url: url)
    let code = #"const literal = 'encoding="UTF-16"';"#
    try jsBook.updateText(code, for: "OPS/Scripts/book.js")
    try renameRequire(try jsBook.text(for: "OPS/Scripts/book.js") == code, "JavaScript is editable without modifying string literals or parsing as XML")
    try jsBook.save(to: url)
    try renameRequire(try EPUBDocument(url: url).text(for: "OPS/Scripts/book.js") == code, "JavaScript edit roundtrip")
    print("PASS resource rename: XML/CSS/nav/SMIL/cover/font links, Unicode/query/fragments, data, rollback and dynamic-script refusal")
}

#if FOLIO_RENAME_STANDALONE_TESTS
@main private struct ResourceRenameRunner {
    static func main() throws { try runResourceRenameRegressions() }
}
#endif
