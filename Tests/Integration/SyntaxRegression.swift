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
    print("PASS: \(checks) syntax-highlighting checks (HTML, CSS, JS, UTF16, comments, strings, themes and limits)")
}

#if FOLIO_SYNTAX_TESTS
@main struct SyntaxRegressionRunner {
    static func main() { runSyntaxRegressions() }
}
#endif
