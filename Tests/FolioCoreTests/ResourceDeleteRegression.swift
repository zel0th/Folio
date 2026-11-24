import Foundation
#if !FOLIO_DELETE_STANDALONE_TESTS && !FOLIO_STANDALONE_TESTS
@testable import FolioCore
#endif

private func deletionRequire(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !condition() { throw NSError(domain: "FolioDeletionRegression", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}

private func deletionFixture(version: String = "3.0") -> [String: Data] {
    let navProperty = version == "3.0" ? " properties=\"nav\"" : ""
    let opf = """
    <package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/" version="\(version)" unique-identifier="identity">
    <metadata><dc:identifier id="identity">urn:folio:deletion</dc:identifier><dc:title>Deletion</dc:title><dc:creator>Test</dc:creator><dc:language>en</dc:language><meta name="cover" content="image"/><meta property="custom" refines="#title-ref" id="refinement">Value</meta><meta property="custom" refines="#refinement">Nested</meta></metadata>
    <manifest>
      <item id="title" href="Text/titlepage.xhtml" media-type="application/xhtml+xml"/>
      <item id="cover" href="Text/cover.xhtml" media-type="application/xhtml+xml"/>
      <item id="chapter" href="Text/chapter.xhtml" media-type="application/xhtml+xml"/>
      <item id="image" href="Images/cover.jpg" media-type="image/jpeg" properties="cover-image"/>
      <item id="other" href="Images/other.jpg" media-type="image/jpeg"/>
      <item id="css" href="Styles/main.css" media-type="text/css"/>
      <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml"\(navProperty)/>
      <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
      <item id="font" href="Fonts/body.ttf" media-type="font/ttf"/>
    </manifest>
    <spine toc="ncx"><itemref id="title-ref" idref="title"/><itemref idref="cover"/><itemref idref="chapter"/></spine>
    <guide><reference type="cover" href="Text/titlepage.xhtml#cover"/></guide>
    </package>
    """
    let cover = #"<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Cover</title></head><body><img src="../Images/cover.jpg" alt="Cover image"/></body></html>"#
    let chapter = #"""
    <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Chapter</title><link rel="stylesheet" href="../Styles/main.css"/></head><body>
    <p><a href="t%69tlepage.xhtml?display=1#cover">See <em>title page</em></a>; preserve these words.</p>
    <a href="https://example.com/Text/titlepage.xhtml">External</a>
    <div xml:base="../Text/"><a href="titlepage.xhtml">Based link</a></div>
    <img src="../Images/cover.jpg" alt="Alternative description"/>
    <img src="../Images/other.jpg" srcset="../Images/cover.jpg 1x, ../Images/other.jpg 2x, data:image/png;base64,AA== 3x"/>
    <div style="background: url('../Images/cover.jpg')">Retained text</div>
    <a href="chapter.xhtml#self">Self</a>
    </body></html>
    """#
    let nav = #"""
    <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Contents</title></head><body>
    <nav epub:type="toc"><ol><li><a href="Text/titlepage.xhtml#cover">Title</a><ol><li><a href="Text/chapter.xhtml">Chapter</a></li></ol></li><li><a href="Text/cover.xhtml">Cover</a></li></ol></nav>
    <nav epub:type="landmarks"><ol><li><a href="Text/titlepage.xhtml">Front</a></li></ol></nav>
    </body></html>
    """#
    let ncx = #"""
    <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/"><head><meta name="dtb:uid" content="urn:folio:deletion"/><meta name="dtb:depth" content="2"/><meta name="dtb:totalPageCount" content="1"/><meta name="dtb:maxPageNumber" content="1"/></head><docTitle><text>Book</text></docTitle><navMap>
    <navPoint id="n1" playOrder="1"><navLabel><text>Title</text></navLabel><content src="Text/titlepage.xhtml#cover"/><navPoint id="n2" playOrder="2"><navLabel><text>Chapter</text></navLabel><content src="Text/chapter.xhtml"/></navPoint></navPoint>
    <navPoint id="n3" playOrder="3"><navLabel><text>Cover</text></navLabel><content src="Text/cover.xhtml"/></navPoint></navMap>
    <pageList><navLabel><text>Pages</text></navLabel><pageTarget id="p1" value="1" type="normal" playOrder="4"><navLabel><text>1</text></navLabel><content src="Text/titlepage.xhtml"/></pageTarget></pageList></ncx>
    """#
    let css = #"""
    /* url('../Images/cover.jpg') is a comment */
    .cover { background: u\72l('../Images/co\76 er.jpg#large'); content: "cover.jpg"; }
    .set { background: image-set('../Images/cover.jpg' 1x, '../Images/other.jpg' 2x); }
    @font-face {font-family: Body; src: url('../Fonts/body.ttf');}
    """#
    var entries = [
        "mimetype": "application/epub+zip",
        "META-INF/container.xml": #"<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#,
        "META-INF/encryption.xml": #"<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><EncryptedData xmlns="http://www.w3.org/2001/04/xmlenc#"><EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/><CipherData><CipherReference URI="OPS/Fonts/body.ttf"/></CipherData></EncryptedData></encryption>"#,
        "OPS/content.opf": opf, "OPS/Text/titlepage.xhtml": cover, "OPS/Text/cover.xhtml": cover,
        "OPS/Text/chapter.xhtml": chapter, "OPS/nav.xhtml": nav, "OPS/toc.ncx": ncx, "OPS/Styles/main.css": css
    ].mapValues { Data($0.utf8) }
    entries["OPS/Images/cover.jpg"] = Data([1, 2, 3])
    entries["OPS/Images/other.jpg"] = Data([4, 5, 6])
    entries["OPS/Fonts/body.ttf"] = Data([7, 8, 9])
    return entries
}

func runResourceDeletionRegressions() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("folio-deletion-\(UUID().uuidString)")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let url = root.appendingPathComponent("book.epub")
    func load(_ entries: [String: Data]) throws -> EPUBDocument {
        try ZIPArchive(entries: entries).encoded().write(to: url)
        return try EPUBDocument(url: url)
    }
    for version in ["2.0", "3.0"] {
        let entries = deletionFixture(version: version)
        let book = try load(entries)
        let originalOrder = book.readingOrder
        let preview = try book.resourceDeletionChanges(for: "OPS/Text/titlepage.xhtml")
        try deletionRequire(book.readingOrder == originalOrder, "Dry-run preserves spine")
        try deletionRequire(try book.data(for: "OPS/Text/titlepage.xhtml") == entries["OPS/Text/titlepage.xhtml"], "Dry-run retains deleted bytes")
        try deletionRequire(try book.data(for: "OPS/Text/chapter.xhtml") == entries["OPS/Text/chapter.xhtml"], "Dry-run preserves incoming links")
        let changes = try book.deleteResource(path: "OPS/Text/titlepage.xhtml")
        try deletionRequire(changes == preview, "Dry-run exactly reports committed transaction")
        try deletionRequire(changes.contains("OPS/content.opf") && changes.contains("OPS/toc.ncx") && changes.contains("OPS/nav.xhtml"), "Structural resources reported")
        try deletionRequire(book.readingOrder.map(\.id) == ["OPS/Text/cover.xhtml", "OPS/Text/chapter.xhtml"], "Spine retains remaining pages")
        try deletionRequire(book.coverData == entries["OPS/Images/cover.jpg"], "Deleting duplicate page retains shared cover image")
        let body = try book.text(for: "OPS/Text/chapter.xhtml")
        try deletionRequire(body.contains("See <em>title page</em>") && body.contains("preserve these words."), "Deleted hyperlink retains mixed prose")
        try deletionRequire(body.contains("https://example.com/Text/titlepage.xhtml"), "External links untouched")
        try deletionRequire(!body.contains("t%69tlepage.xhtml") && !body.contains("href=\"titlepage.xhtml\""), "Query, percent encoding and xml:base links removed")
        let nav = try book.text(for: "OPS/nav.xhtml")
        try deletionRequire(!nav.contains("titlepage.xhtml") && nav.contains("Text/chapter.xhtml") && nav.contains("<span>Title</span>"), "EPUB 3 hierarchy keeps surviving chapter")
        let ncx = try book.text(for: "OPS/toc.ncx")
        try deletionRequire(!ncx.contains("titlepage.xhtml") && ncx.contains("Text/chapter.xhtml") && !ncx.contains("id=\"n1\""), "NCX child chapter promoted instead of deleted")
        try book.save(to: url)
        let archive = try ZIPArchive(data: Data(contentsOf: url))
        let opf = String(decoding: archive.entries["OPS/content.opf"]!, as: UTF8.self)
        try deletionRequire(!opf.contains("titlepage.xhtml") && !opf.contains("title-ref") && !opf.contains("refinement"), "OPF manifest, guide and recursive refinements removed")
        try deletionRequire(archive.entries["OPS/Text/titlepage.xhtml"] == nil, "Deleted archive member absent")
        let reloaded = try EPUBDocument(url: url)
        try deletionRequire(reloaded.readingOrder == book.readingOrder && reloaded.validate().isEmpty, "EPUB 2/3 save-reload validates")
        _ = try book.deleteResource(path: "OPS/Text/cover.xhtml")
        let afterTwo = book.readingOrder
        do { try book.deleteResource(path: "OPS/Text/chapter.xhtml"); throw NSError(domain: "last chapter accepted", code: 1) } catch is EPUBError { }
        try deletionRequire(book.readingOrder == afterTwo, "Last-chapter refusal is transactional")
        do { try book.deleteResource(path: "OPS/toc.ncx"); throw NSError(domain: "NCX accepted", code: 1) } catch is EPUBError { }
        if version == "3.0" {
            do { try book.deleteResource(path: "OPS/nav.xhtml"); throw NSError(domain: "nav accepted", code: 1) } catch is EPUBError { }
        }
    }
    let assets = try load(deletionFixture())
    _ = try assets.deleteResource(path: "OPS/Images/cover.jpg")
    try deletionRequire(assets.coverData == nil, "Removed image clears cover metadata")
    let imageBody = try assets.text(for: "OPS/Text/chapter.xhtml")
    try deletionRequire(imageBody.contains("Alternative description") && !imageBody.contains("../Images/cover.jpg"), "Image references removed and alt text retained")
    try deletionRequire(imageBody.contains("../Images/other.jpg 2x, data:image/png;base64,AA== 3x"), "srcset surviving image and embedded data retained")
    let css = try assets.text(for: "OPS/Styles/main.css")
    try deletionRequire(css.contains("data:,") && css.contains("content: \"cover.jpg\"") && css.contains("url('../Images/cover.jpg') is a comment"), "CSS URL tokens cleared, comments and ordinary strings preserved")
    _ = try assets.deleteResource(path: "OPS/Fonts/body.ttf")
    _ = try assets.deleteResource(path: "OPS/Styles/main.css")
    try deletionRequire(try !assets.text(for: "OPS/Text/chapter.xhtml").contains("rel=\"stylesheet\""), "Stylesheet link removed")
    try assets.save(to: url)
    let cleaned = try ZIPArchive(data: Data(contentsOf: url))
    try deletionRequire(cleaned.entries["META-INF/encryption.xml"] == nil, "Last font encryption record removed")
    _ = try EPUBDocument(url: url)

    // A failure after OPF changes must restore both the bytes and in-memory XML state.
    for mode in ["script", "malformed", "signature", "fallback", "base"] {
        var entries = deletionFixture()
        let chapter = String(decoding: entries["OPS/Text/chapter.xhtml"]!, as: UTF8.self)
        switch mode {
        case "script": entries["OPS/Text/chapter.xhtml"] = Data(chapter.replacingOccurrences(of: "</body>", with: "<script>const page = 'title' + 'page.xhtml';</script></body>").utf8)
        case "malformed": entries["OPS/Text/chapter.xhtml"] = Data("<html><unclosed>".utf8)
        case "signature": entries["META-INF/signatures.xml"] = Data("<signatures/>".utf8)
        case "fallback": entries["OPS/content.opf"] = Data(String(decoding: entries["OPS/content.opf"]!, as: UTF8.self).replacingOccurrences(of: "id=\"chapter\"", with: "id=\"chapter\" fallback=\"title\"").utf8)
        default: entries["OPS/Text/chapter.xhtml"] = Data(chapter.replacingOccurrences(of: "<title>Chapter</title>", with: "<title>Chapter</title><base href=\"titlepage.xhtml\"/>").utf8)
        }
        let book = try load(entries)
        try book.save(to: url)
        let before = try Data(contentsOf: url)
        do { try book.deleteResource(path: "OPS/Text/titlepage.xhtml"); throw NSError(domain: "Unsafe deletion accepted: " + mode, code: 1) } catch is EPUBError { }
        try book.save(to: url)
        try deletionRequire(try Data(contentsOf: url) == before, "Failure restores every archive byte: " + mode)
    }
    print("PASS EPUB resource deletion: EPUB2/3, shared covers, spine/nav/NCX/guide/refinements, assets/CSS/fonts, dry-run, rollback, protected resources and scripts")
}

#if FOLIO_DELETE_STANDALONE_TESTS
@main private struct ResourceDeletionRunner {
    static func main() throws { try runResourceDeletionRegressions() }
}
#endif
