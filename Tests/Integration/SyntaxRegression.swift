import Foundation
import AppKit

private func syntaxRequire(_ value: @autoclosure () -> Bool, _ message: String) {
    precondition(value(), message)
}

func runSyntaxRegressions() {
    var checks = 0
    func check(_ value: @autoclosure () -> Bool, _ message: String) {
        checks += 1
        syntaxRequire(value(), message)
    }
    func covers(_ tokens: [SyntaxToken], source: String, substring: String, kind: SyntaxTokenKind) -> Bool {
        let range = (source as NSString).range(of: substring)
        return range.location != NSNotFound && tokens.contains { $0.kind == kind && $0.range.location <= range.location && NSMaxRange($0.range) >= NSMaxRange(range) }
    }
    let html = "<p class=\"lead\">Привет 👋 &amp; мир</p><!-- <p x='2'> comment -->"
    let original = Data(html.utf8)
    let htmlTokens = SyntaxHighlighter.tokens(in: html, language: "application/xhtml+xml")
    check(covers(htmlTokens, source: html, substring: "<p", kind: .tag), "HTML tags")
    check(covers(htmlTokens, source: html, substring: "class", kind: .attribute), "HTML attributes")
    check(covers(htmlTokens, source: html, substring: "\"lead\"", kind: .string), "HTML quoted attribute")
    check(covers(htmlTokens, source: html, substring: "&amp;", kind: .entity), "HTML entities")
    check(covers(htmlTokens, source: html, substring: "<!-- <p x='2'> comment -->", kind: .comment), "Comments protect contained tags and strings")
    check(Data(html.utf8) == original, "Highlighting cannot mutate source")
    for token in htmlTokens {
        check(token.range.location >= 0 && NSMaxRange(token.range) <= (html as NSString).length, "UTF16 range bounded")
        check(Range(token.range, in: html) != nil, "UTF16 range maps to a valid String range")
    }
    for pair in zip(htmlTokens, htmlTokens.dropFirst()) { check(NSMaxRange(pair.0.range) <= pair.1.range.location, "Markup spans do not overlap") }

    let css = "/* .fake { color: red; } */\np::before { content: '/* keep */'; color: #123abc; font-size: 1.5em; }"
    let cssTokens = SyntaxHighlighter.tokens(in: css, language: "text/css")
    check(covers(cssTokens, source: css, substring: "/* .fake { color: red; } */", kind: .comment), "CSS comments")
    check(covers(cssTokens, source: css, substring: "'/* keep */'", kind: .string), "CSS comment marker inside string")
    check(covers(cssTokens, source: css, substring: "#123abc", kind: .number), "CSS color literal")
    check(covers(cssTokens, source: css, substring: "font-size", kind: .attribute), "CSS property names")
    check(covers(cssTokens, source: css, substring: "1.5em", kind: .number), "CSS values")

    let js = "const имя = \"https://example.com/*safe*/\";\n// const hidden = 42\nlet value = 1.2; const pattern = /a[\\/]b/g; const greeting = `Привет ${имя}`;"
    let jsTokens = SyntaxHighlighter.tokens(in: js, language: "application/javascript")
    check(covers(jsTokens, source: js, substring: "const", kind: .keyword), "JS keywords")
    check(covers(jsTokens, source: js, substring: "\"https://example.com/*safe*/\"", kind: .string), "JS strings protect comment markers")
    check(covers(jsTokens, source: js, substring: "// const hidden = 42", kind: .comment), "JS line comments")
    check(covers(jsTokens, source: js, substring: "/a[\\/]b/g", kind: .string), "JS regex literal")
    check(covers(jsTokens, source: js, substring: "`Привет ${имя}`", kind: .string), "JS template literal")
    check(covers(jsTokens, source: js, substring: "1.2", kind: .number), "JS number")
    for pair in zip(jsTokens, jsTokens.dropFirst()) { check(NSMaxRange(pair.0.range) <= pair.1.range.location, "JS spans do not overlap") }

    let embedded = "<style>body { color: red; }</style><script>const value = 3;</script>"
    let embeddedTokens = SyntaxHighlighter.tokens(in: embedded, language: "application/xhtml+xml")
    check(covers(embeddedTokens, source: embedded, substring: "color", kind: .attribute), "Embedded CSS")
    check(covers(embeddedTokens, source: embedded, substring: "const", kind: .keyword), "Embedded JavaScript")

    let huge = String(repeating: " ", count: SyntaxHighlighter.maximumHighlightedLength - 1) + "👋<p>tail</p>"
    check(SyntaxHighlighter.tokens(in: huge, language: "text/html").isEmpty, "Bounded scan does not split a UTF16 surrogate")
    let empty = SyntaxHighlighter.tokens(in: "", language: "text/css")
    check(empty.isEmpty, "Empty document")
    for theme in ["auto", "xcodeLight", "xcodeDark", "solarizedLight", "solarizedDark"] {
        for dark in [false, true] {
            let palette = SyntaxPalette.resolved(theme, dark: dark)
            check(palette.foreground != palette.background, "Distinct foreground in \(theme)")
            check(palette.selectionText != palette.selection, "Distinct selection text in \(theme)")
            check(palette.colors.count == 9, "All token types styled in \(theme)")
        }
    }

    let source = "alpha\r\n" + "e\u{301}👩‍🚀z" + "\n\n"
    let ns = source as NSString
    let index = SourceLineIndex(ns)
    check(index.lineCount == 4, "CRLF, blank line and final empty line")
    check(index.start(of: 2) == 7, "CRLF is a single logical newline")
    let secondLine = index.start(of: 2)!
    let thirdColumn = secondLine + ("e\u{301}👩‍🚀" as NSString).length
    check(index.cursor(at: thirdColumn, text: ns) == SourceCursor(line: 2, column: 3), "Grapheme rather than UTF16 column")
    check(index.offset(line: 2, column: 3, text: ns) == thirdColumn, "Exact Unicode go-to offset")
    check(index.offset(line: 2, column: 1, text: ns) == secondLine, "First column")
    check(index.offset(line: 2, column: 5, text: ns) == nil, "Out-of-range column")
    check(index.offset(line: 4, column: 1, text: ns) == ns.length, "Go to final empty line")
    check(index.diagnosticOffset(line: 2, column: 2, text: ns) == secondLine, "Diagnostic interior grapheme clamps safely")
    check(index.diagnosticOffset(line: 2, column: 100, text: ns) == thirdColumn + 1, "Diagnostic column never crosses newline")
    check(SourceLineIndex("" as NSString).lineCount == 1, "Empty file has one logical line")

    // Compare each incremental index against a fresh rebuild, including CRLF
    // boundary formation and deletion of the last newline.
    let edited = NSMutableString(string: "ab\r\ncd\nef\n")
    let incremental = SourceLineIndex(edited)
    let edits: [(Int, Int, String)] = [(3, 0, "x"), (2, 2, "\r\n"), (0, 0, "\n"), (4, 3, ""), (0, 1, "👋"), (2, 0, "\r")]
    for (location, count, replacement) in edits {
        let range = NSRange(location: location, length: count)
        edited.replaceCharacters(in: range, with: replacement)
        let replacementCount = (replacement as NSString).length
        incremental.edited(edited, range: NSRange(location: location, length: replacementCount), delta: replacementCount - count)
        check(incremental.starts == SourceLineIndex(edited).starts, "Incremental starts match rebuild after edit")
    }
    let finalCount = edited.length
    edited.deleteCharacters(in: NSRange(location: 0, length: finalCount))
    incremental.edited(edited, range: NSRange(location: 0, length: 0), delta: -finalCount)
    check(incremental.starts == [0], "Deletion of entire source indexes empty file")

    let markup = "<root><x attr='>'>Hi</x><!-- <x></x> --><empty/></root>"
    let markupNS = markup as NSString
    let markupPairs = SyntaxHighlighter.analyze(in: markup, language: "application/xhtml+xml").pairs
    let x = markupNS.range(of: "<x attr")
    let xEnd = markupNS.range(of: "</x>")
    let xPair = markupPairs.match(at: x.location + 5)
    check(xPair?.first.location == x.location && xPair?.second.location == xEnd.location, "XHTML nested pair despite quoted >")
    check(markupPairs.match(at: markupNS.range(of: "<empty/>").location + 3) == nil, "Self-closing tag has no partner")
    check(markupPairs.match(at: markupNS.range(of: "<!--").location + 10) == nil, "Comment markup not paired")
    let broken = "<a><b></a></b>"
    check(SyntaxHighlighter.analyze(in: broken, language: "application/xhtml+xml").pairs.match(at: 1) == nil, "Mismatched tag not paired")
    let script = "function f() { let q = '[ignored]'; return [1, (2)]; /* [x] */ }"
    let scriptNS = script as NSString
    let scriptPairs = SyntaxHighlighter.analyze(in: script, language: "application/javascript").pairs
    let bracket = scriptNS.range(of: "[1")
    let bracketEnd = scriptNS.range(of: "];")
    check(scriptPairs.match(at: bracket.location)?.second.location == bracketEnd.location, "JS nested bracket pair")
    check(scriptPairs.match(at: scriptNS.range(of: "[ignored]").location) == nil, "JS string brackets ignored")
    check(scriptPairs.match(at: scriptNS.range(of: "[x]").location) == nil, "JS comment brackets ignored")
    let cssBrackets = "p[data-x] { color: rgb(1,2,3); content: '(ignored)'; }"
    let cssNS = cssBrackets as NSString
    let cssPairs = SyntaxHighlighter.analyze(in: cssBrackets, language: "text/css").pairs
    check(cssPairs.match(at: cssNS.range(of: "[data").location)?.second.location == cssNS.range(of: "]").location, "CSS attribute bracket pair")
    check(cssPairs.match(at: cssNS.range(of: "(ignored)").location) == nil, "CSS string punctuation ignored")
    print("PASS: \(checks) syntax-highlighting checks (HTML, CSS, JS, UTF16, comments, strings, themes and limits)")
}

#if FOLIO_SYNTAX_TESTS
@main struct SyntaxRegressionRunner {
    static func main() { runSyntaxRegressions() }
}
#endif
