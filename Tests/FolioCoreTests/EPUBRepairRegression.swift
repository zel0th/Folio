import Foundation
#if !FOLIO_REPAIR_STANDALONE_TESTS
@testable import FolioCore
import XCTest
#endif

private enum RepairRegressionError: Error { case failed(String) }

func runEPUBRepairRegressions() throws -> Data {
    var count = 0
    func expect(_ test: Bool, _ message: String) throws {
        count += 1
        if !test { throw RepairRegressionError.failed(message) }
    }
    let heading = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>Fixture</title></head>\n<body>\n"
    let tail = "\n</body></html>"
    let path = "OPS/chapter.xhtml"
    func make(_ body: String, other: [String:Data] = [:]) throws -> Data {
        var entries = other
        entries["mimetype"] = Data("application/epub+zip".utf8)
        entries[path] = Data((heading + body + tail).utf8)
        return try ZIPArchive(entries: entries).encoded()
    }
    func candidate(_ body: String, code: String = "RSC-005", line: Int = 4,
                   other: [String:Data] = [:]) throws -> EPUBRepair.Candidate? {
        try EPUBRepair.candidate(in: make(body, other: other), code: code, path: path, line: line)
    }
    let quote = "<blockquote class=\"q\" id=\"quote\"><i xml:lang=\"ru\">Текст &amp; text.</i> <em>More words.</em></blockquote>"
    let fixed = try candidate(quote)!
    try expect(fixed.before == "<i xml:lang=\"ru\">Текст &amp; text.</i> <em>More words.</em>", "exact original quote")
    try expect(fixed.after == "<p>" + fixed.before + "</p>", "only paragraph tags inserted")
    for body in [
        "<blockquote><p>Already correct.</p></blockquote>",
        "<blockquote><p>Block</p><i>Inline</i></blockquote>",
        "<blockquote><blockquote><i>Nested</i></blockquote></blockquote>",
        "<blockquote xmlns=\"urn:foreign\"><i>Foreign</i></blockquote>",
        "<blockquote><span xmlns=\"urn:foreign\">Foreign</span></blockquote>",
        "<blockquote> </blockquote>",
        "<blockquote><!--comment--><i>Inline</i></blockquote>",
        "<blockquote><i>Broken</blockquote>",
        "<blockquote><i>first</i></blockquote><blockquote><i>second</i></blockquote>",
        "<blockquote><i>" + String(repeating:"x",count:9_000) + "</i></blockquote>"
    ] {
        try expect(try candidate(body) == nil, "ambiguous/invalid quote refused")
    }
    try expect(try candidate(quote,line:2) == nil,"stale location refused")
    try expect(try candidate(quote,code:"RSC-006") == nil,"unsupported diagnostic refused")
    try expect(try candidate(quote,other:["META-INF/signatures.xml":Data()]) == nil,"signed package refused")
    try expect(try candidate(quote,other:["META-INF/encryption.xml":Data()]) == nil,"encrypted package refused")
    try expect(try candidate(quote,other:["META-INF/rights.xml":Data()]) == nil,"rights package refused")

    let link = "<p><a href=\"#old\">Jump</a></p>\n<p><a name=\"old\" id=\"new\">Target</a></p>"
    let anchor = try candidate(link,code:"RSC-012")!
    try expect(anchor.before == "#old" && anchor.after == "#new","unique legacy anchor")
    for body in [
        "<p><a href=\"#old\">Jump</a></p><p id=\"new\">Unrelated</p>",
        "<p><a href=\"#old\">Jump</a></p><a name=\"old\" id=\"new\">One</a><a name=\"old\" id=\"other\">Two</a>",
        "<p><a href=\"#old\">Jump</a></p><a name=\"old\" id=\"new\">One</a><p id=\"new\">Duplicate</p>",
        "<p><a href=\"#old\">Jump</a></p><a name=\"old\">No current id</a>",
        "<p><a href=\"#old\">Jump</a></p><p id=\"old\">Already valid</p><a name=\"old\" id=\"new\">Legacy</a>",
        "<p xml:base=\"different.xhtml\"><a href=\"#old\">Jump</a></p><a name=\"old\" id=\"new\">Target</a>",
        "<p><a href=\"https://example.com/#old\">Remote</a></p><a name=\"old\" id=\"new\">Target</a>",
        "<p><a href=\"../../outside.xhtml#old\">Traversal</a></p><a name=\"old\" id=\"new\">Target</a>",
        "<p><a href=\"#old\">Jump</a><a href=\"#old\">Second</a></p><a name=\"old\" id=\"new\">Target</a>",
        "<p><a href=\"#OLD\">Case only</a></p><a name=\"old\" id=\"new\">Target</a>"
    ] {
        try expect(try candidate(body,code:"RSC-012") == nil,"ambiguous/unsafe anchor refused")
    }
    let externalTarget = Data((heading + "<a name=\"old\" id=\"new\">Target</a>" + tail).utf8)
    let external = try candidate("<p><a href=\"other.xhtml#old\">Jump</a></p>",code:"RSC-012",other:["OPS/other.xhtml":externalTarget])!
    try expect(external.after == "other.xhtml#new","unique legacy anchor in another archive resource")
    let extras = ["META-INF/container.xml": Data("""
    <?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OPS/book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
    """.utf8), "OPS/book.opf": Data("""
    <?xml version="1.0" encoding="UTF-8"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="uid"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="uid">urn:uuid:ad3499b9-b04a-4f13-88f2-f90b31083b50</dc:identifier><dc:title>Fixture</dc:title><dc:language>en</dc:language></metadata><manifest><item id="c" href="chapter.xhtml" media-type="application/xhtml+xml"/><item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/></manifest><spine toc="ncx"><itemref idref="c"/></spine></package>
    """.utf8), "OPS/toc.ncx": Data("""
    <?xml version="1.0" encoding="UTF-8"?><ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><head><meta name="dtb:uid" content="urn:uuid:ad3499b9-b04a-4f13-88f2-f90b31083b50"/><meta name="dtb:depth" content="1"/><meta name="dtb:totalPageCount" content="0"/><meta name="dtb:maxPageNumber" content="0"/></head><docTitle><text>Fixture</text></docTitle><navMap><navPoint id="navpoint" playOrder="1"><navLabel><text>Chapter</text></navLabel><content src="chapter.xhtml"/></navPoint></navMap></ncx>
    """.utf8)]
    let fixture = try make("<blockquote><i>Some quoted text.</i></blockquote>\n" + link, other: extras)
    let repaired = try EPUBRepair.candidate(in: fixture, code:"RSC-005",path:path,line:4)!
    let original = try ZIPArchive(data:fixture).entries, after = try ZIPArchive(data:repaired.archive).entries
    try expect(original.keys.sorted() == after.keys.sorted(),"all members retained")
    try expect(original.filter{$0.key != path} == after.filter{$0.key != path},"all unrelated bytes retained")
    try expect(String(data: after[path]!,encoding:.utf8) == String(data: original[path]!,encoding:.utf8)!.replacingOccurrences(of: repaired.before, with: repaired.after),"exact XHTML preservation")
    try expect(fixture.prefix(38) == repaired.archive.prefix(38),"stored first mimetype header unchanged")
    print("PASS EPUB repair core: \(count) assertions (exact changes, ambiguity/DRM refusal, archive preservation)")
    return fixture
}

#if FOLIO_REPAIR_STANDALONE_TESTS
@main private struct EPUBRepairRegression {
    static func main() throws {
        let fixture = try runEPUBRepairRegressions()
        if CommandLine.arguments.count > 1 { try fixture.write(to: URL(fileURLWithPath:CommandLine.arguments[1])) }
    }
}
#else
final class EPUBRepairTests: XCTestCase {
    func testConservativeRepairs() throws { _ = try runEPUBRepairRegressions() }
}
#endif
