import Foundation

@main
enum PagedReaderRegression {
    private static var assertions = 0
    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        assertions += 1
        guard condition() else { fatalError("FAIL paged document: \(message)") }
    }
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("Folio-Paged-Document-\(UUID().uuidString)")
        let book = root.appendingPathComponent("Book/Text", isDirectory: true)
        try fm.createDirectory(at: book, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let source = book.appendingPathComponent("chapter.xhtml")
        let original = "<html dir='rtl'><body><h1 id='title'>Глава</h1><img src='../Images/cover.jpg'><a href='next.xhtml#title'>Next</a><script>window.hostile=true</script></body></html>"
        try original.write(to: source, atomically: true, encoding: .utf16)
        let originalBytes = try Data(contentsOf: source)
        let style = EPUBReaderStyle(fontSize: 100, dark: true)
        let output = try PagedReaderDocumentBuilder.build(rootURL: root.appendingPathComponent("Book"), sourceURL: source, style: style, token: "document-check")
        let wrapper = try String(contentsOf: output.wrapperURL, encoding: .utf8)
        expect(output.wrapperURL.deletingLastPathComponent() == source.deletingLastPathComponent(), "wrapper keeps relative asset base")
        expect(wrapper.contains(ReaderDocumentBuilder.escape(original)), "UTF-16 text, direction, links, anchors, and assets preserved in inert source payload")
        expect(wrapper.components(separatedBy: "<html").count == 2 && wrapper.components(separatedBy: "<body").count == 2,
            "book html and body cannot merge layout attributes into the reader shell")
        expect(!wrapper.contains("<script>window.hostile"), "original script markup stays inert before isolated-world parsing")
        expect(wrapper.contains("data-folio-font=\"36.0\"") && wrapper.contains("data-folio-dark=\"1\""), "font size is bounded and appearance recorded")
        expect(wrapper.contains("script-src 'none'") && wrapper.contains("connect-src 'none'") && wrapper.contains("frame-src 'none'") && wrapper.contains("base-uri 'none'"), "generated document blocks book scripts, network, frames, and base overrides")
        let afterBuild = try Data(contentsOf: source)
        expect(afterBuild == originalBytes, "source chapter is unchanged")

        let alias = root.appendingPathComponent("Alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: book)
        let aliasOutput = try PagedReaderDocumentBuilder.build(rootURL: root.appendingPathComponent("Book"), sourceURL: alias.appendingPathComponent("chapter.xhtml"), style: style, token: "alias-check")
        expect(fm.fileExists(atPath: aliasOutput.wrapperURL.path), "canonical in-root symlink source accepted")
        let outside = root.appendingPathComponent("Book-other.xhtml")
        try "<p>Outside</p>".write(to: outside, atomically: true, encoding: .utf8)
        let escape = book.appendingPathComponent("escape.xhtml")
        try fm.createSymbolicLink(at: escape, withDestinationURL: outside)
        for destination in [outside, escape, URL(string: "https://example.invalid/book.xhtml")!] {
            do {
                _ = try PagedReaderDocumentBuilder.build(rootURL: root.appendingPathComponent("Book"), sourceURL: destination, style: style, token: "escape-check")
                fatalError("FAIL paged document: outside source accepted")
            } catch ReaderDocumentBuilder.BuildError.invalidChapter { assertions += 1 }
        }
        for token in ["", "../escape", "token/file", "token.html"] {
            do {
                _ = try PagedReaderDocumentBuilder.build(rootURL: root, sourceURL: source, style: style, token: token)
                fatalError("FAIL paged document: invalid token accepted")
            } catch ReaderDocumentBuilder.BuildError.invalidToken { assertions += 1 }
        }
        output.removeGeneratedFiles()
        aliasOutput.removeGeneratedFiles()
        output.removeGeneratedFiles()
        expect(!fm.fileExists(atPath: output.wrapperURL.path) && !fm.fileExists(atPath: aliasOutput.wrapperURL.path), "cleanup removes wrappers and is idempotent")
        let afterCleanup = try Data(contentsOf: source)
        expect(afterCleanup == originalBytes, "cleanup preserves original bytes")
        print("PASS: \(assertions) paged document checks (UTF-16, resource paths, CSP, symlink containment, tokens, source preservation, cleanup)")
    }
}
