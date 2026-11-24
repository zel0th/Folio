import Foundation

@main
enum ReaderRegression {
    static func expect(_ condition: @autoclosure () -> Bool, _ description: String) {
        guard condition() else { fatalError(description) }
    }

    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Folio-Reader-Regression-\(UUID().uuidString)")
        let nested = root.appendingPathComponent("Text & главы")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = nested.appendingPathComponent("Первая глава.xhtml")
        let second = root.appendingPathComponent("notes.xhtml")
        let source = #"<html><head><link rel="stylesheet" href="../Styles/book.css"/><style>p { color:red }</style></head><body><h1 id="shared">Глава</h1><img src="../Images/cover.jpg"/><a href="../notes.xhtml#shared">Примечание</a><script>window.bookCodeRan=true</script></body></html>"#
        try source.write(to: first, atomically: true, encoding: .utf8)
        let notes = #"<html><body><h1 id="shared">Заметки</h1><a href="Text%20%26%20%D0%B3%D0%BB%D0%B0%D0%B2%D1%8B/%D0%9F%D0%B5%D1%80%D0%B2%D0%B0%D1%8F%20%D0%B3%D0%BB%D0%B0%D0%B2%D0%B0.xhtml#shared">Назад</a></body></html>"#
        try notes.data(using: .utf16)!.write(to: second)
        let result = try ReaderDocumentBuilder.build(rootURL: root, chapters: [first, second, first],
                                                      style: EPUBReaderStyle(fontSize: 23, dark: true), token: "regression")
        expect(result.chapters.count == 3, "Repeated spine items must keep their reading-order positions")
        expect(result.chapters[0].sourceURL == first && result.chapters[1].sourceURL == second, "Spine order")
        expect(Set(result.chapters.map(\.wrapperURL)).count == 3, "Independent chapter contexts")
        expect(ReaderDocumentBuilder.canonicalPath(result.chapters[0].wrapperURL.deletingLastPathComponent()) == ReaderDocumentBuilder.canonicalPath(nested), "Relative resource paths retain their base")
        let firstWrapper = try String(contentsOf: result.chapters[0].wrapperURL, encoding: .utf8)
        expect(firstWrapper.contains(source), "Chapter markup and CSS stay intact")
        expect(firstWrapper.contains("script-src 'none'") && firstWrapper.contains("connect-src 'none'") && firstWrapper.contains("frame-src 'none'"), "Chapter CSP")
        expect(firstWrapper.range(of: "Content-Security-Policy")!.lowerBound < firstWrapper.range(of: "<script>")!.lowerBound, "Policy precedes book code")
        expect(firstWrapper.contains("font-size: 23.0px") && firstWrapper.contains("height: auto !important; min-height: 0 !important"), "Continuous style supports natural height")
        let secondWrapper = try String(contentsOf: result.chapters[1].wrapperURL, encoding: .utf8)
        expect(secondWrapper.contains("Заметки"), "UTF-16 chapters")
        let shell = try String(contentsOf: result.shellURL, encoding: .utf8)
        expect(shell.contains("frame-src file:") && shell.contains("script-src 'none'"), "Shell permits generated frames but not book scripts")
        expect(shell.components(separatedBy: "<iframe ").count - 1 == 3, "One iframe per spine item")
        expect(!shell.contains(" src="), "Chapters start lazily; they are not all loaded at launch")
        expect(shell.contains("data-folio-source=\"file:") && !shell.contains("<h1"), "Chapter HTML remains isolated")
        let originalAfter = try Data(contentsOf: first)
        expect(originalAfter == source.data(using: .utf8), "Original chapter never modified")
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("Folio-Outside-\(UUID().uuidString).html")
        try "outside".write(to: outside, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: outside) }
        do {
            _ = try ReaderDocumentBuilder.build(rootURL: root, chapters: [first, outside],
                                                  style: EPUBReaderStyle(fontSize: 19, dark: false), token: "rollback")
            fatalError("Escaping preview root should fail")
        } catch ReaderDocumentBuilder.BuildError.invalidChapter {}
        expect(!FileManager.default.fileExists(atPath: nested.appendingPathComponent(".folio-read-rollback-0.html").path), "Failed builds remove temporary files")
        let alias = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: nested)
        expect(ReaderDocumentBuilder.canonicalPath(alias.appendingPathComponent(first.lastPathComponent)) == ReaderDocumentBuilder.canonicalPath(first), "Symlink aliases share a canonical path")
        let escaped = nested.appendingPathComponent("escape.xhtml")
        try FileManager.default.createSymbolicLink(at: escaped, withDestinationURL: outside)
        do {
            _ = try ReaderDocumentBuilder.build(rootURL: root, chapters: [escaped], style: EPUBReaderStyle(fontSize: 19, dark: false), token: "escape")
            fatalError("Symlink escaping preview root should fail")
        } catch ReaderDocumentBuilder.BuildError.invalidChapter {}
        do {
            _ = try ReaderDocumentBuilder.build(rootURL: root, chapters: [first], style: EPUBReaderStyle(fontSize: 19, dark: false), token: "../invalid")
            fatalError("Invalid generated filename token should fail")
        } catch ReaderDocumentBuilder.BuildError.invalidToken {}
        result.removeGeneratedFiles()
        expect(result.generatedURLs.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) }, "Generated files removed")
        expect(FileManager.default.fileExists(atPath: first.path) && FileManager.default.fileExists(atPath: second.path), "Cleanup preserves original resources")
        print("PASS continuous reader: spine order, isolated chapter styles, lazy frames, relative links, Unicode/UTF-16, CSP, root boundary and cleanup")
    }
}
