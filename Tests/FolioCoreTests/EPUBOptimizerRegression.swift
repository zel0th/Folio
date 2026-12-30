import Foundation
#if !FOLIO_STANDALONE_TESTS
@testable import FolioCore
#endif

private struct OptimizerRegressionError: Error { var message: String }

func runOptimizerRegressions() throws {
    func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw OptimizerRegressionError(message: message) }
    }
    func idempotent(_ source: String, _ type: String) throws {
        let once = EPUBOptimizer.optimize(source, mediaType: type)
        try check(EPUBOptimizer.optimize(once, mediaType: type) == once, "Formatting is not idempotent for \(type): \(once)")
    }
    let css = "p{color:red;/* readable annotation */margin:calc(100% - 2em);}@media screen{p:hover{color:blue;}}"
    let formatted = EPUBOptimizer.optimize(css, mediaType: "text/css")
    try check(formatted.contains("p {\n  color: red;\n"), "CSS declarations must be indented")
    try check(formatted.contains("@media screen {\n  p:hover {\n    color: blue;\n  }\n}"), "Nested CSS rules must be indented without changing pseudo selectors")
    try check(formatted.contains("calc(100% - 2em)"), "calc requires spaces around subtraction")
    try check(formatted.contains("/* readable annotation */"), "Formatting must preserve annotations")
    try idempotent(css, "text/css")
    let protected = #"/*! license */ .a/**/.b { --text:  one   two  ; content: "a   b /* text */"; background: url("https://example.org/a//b.png"); color: red/**/blue; }"#
    let protectedResult = EPUBOptimizer.optimize(protected, mediaType: "text/css")
    for exact in ["/*! license */", ".a/**/.b", "--text:  one   two  ;", #""a   b /* text */""#, #"url("https://example.org/a//b.png")"#, "red/**/blue"] {
        try check(protectedResult.contains(exact), "formatter changed protected CSS token stream: \(exact)")
    }
    try idempotent(protected, "text/css")
    let nestedCustom = "p { --value: { a:  b; c:  d; }; width:  5em; }"
    try check(EPUBOptimizer.optimize(nestedCustom, mediaType: "text/css").contains("--value: { a:  b; c:  d; };"), "custom nested token stream must be preserved")
    try idempotent(nestedCustom, "text/css")
    let multilineCustom = "p{--value: \n   a   b\n  ; width:calc(2em + 5px);}"
    try check(EPUBOptimizer.optimize(multilineCustom, mediaType: "text/css").contains("--value: \n   a   b\n  ;"), "multiline custom value must be byte-preserved")
    try idempotent(multilineCustom, "text/css")
    for malformed in ["p { color:red;", "p { content: 'bad; }", "/* missing", "p { width: calc(1 + 2]; }", #".\31  0 { color:   red; }"#] {
        try check(EPUBOptimizer.optimize(malformed, mediaType: "text/css") == malformed, "unknown or malformed CSS must stay unchanged")
    }
    let finalMultilineCustom = "p{--value: one\n}"
    let finalMultilineResult = EPUBOptimizer.optimize(finalMultilineCustom, mediaType: "text/css")
    try check(finalMultilineResult.contains("--value: one\n}"), "No indentation may enter a final multiline custom value")
    try idempotent(finalMultilineCustom, "text/css")
    let spacedCSS = #"@media screen{p,h1 ,h2:hover{margin : 0; font-family : Arial,sans-serif; width : calc(100% -  2em); background:url(https://example.org/a.png);}}"#
    let spacedResult = EPUBOptimizer.optimize(spacedCSS, mediaType: "text/css")
    try check(spacedResult.contains("p, h1, h2:hover {\n    margin: 0;\n    font-family: Arial, sans-serif;"), "Nested rules, selector lists and spaced declarations are formatted together")
    try check(spacedResult.contains("calc(100% -  2em)"), "Do not collapse whitespace within CSS functions")
    try check(spacedResult.contains("url(https://example.org/a.png)"), "Preserve URL tokens")
    try idempotent(spacedCSS, "text/css")
    let unicodeCSS = ".a\u{00a0} .b{color:red;}"
    try check(EPUBOptimizer.optimize(unicodeCSS, mediaType: "text/css").contains(".a\u{00a0} .b"), "NBSP in a CSS identifier is a token character, not CSS whitespace")
    try idempotent(unicodeCSS, "text/css")
    let noSemicolon = "p{--value: a   b  }"
    try check(EPUBOptimizer.optimize(noSemicolon, mediaType: "text/css").contains("--value: a   b  }"), "Final custom property without semicolon remains byte-exact")
    try idempotent(noSemicolon, "text/css")
    let cssFunctions = #"a[href="}"]{background:url(data:image/png;base64,aabb==);content:"quote \\";transform:translate(2px,3px);}"#
    try idempotent(cssFunctions, "text/css")
    let xhtml = "\u{feff}<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>Книга</title></head><body><p>one  <em>two</em> three</p><pre>  a\r\n    b</pre><!--keep--><div><p>Next</p></div></body></html>"
    let htmlResult = EPUBOptimizer.optimize(xhtml, mediaType: "application/xhtml+xml")
    try check(htmlResult.contains("<html xmlns=\"http://www.w3.org/1999/xhtml\">\n  <head>\n    <title>Книга</title>\n  </head>\n  <body>"), "XHTML structural indentation")
    try check(htmlResult.contains("    <p>one  <em>two</em> three</p>"), "Mixed inline prose must remain exact")
    try check(htmlResult.contains("<pre>  a\r\n    b</pre>"), "Pre text must remain byte-exact")
    try check(htmlResult.contains("<!--keep-->"), "Markup comments preserved")
    try check(htmlResult.hasPrefix("\u{feff}"), "Markup BOM preserved")
    try idempotent(xhtml, "application/xhtml+xml")
    let inline = "<div><span>a</span><span>b</span> text <b>c</b></div>"
    try check(EPUBOptimizer.optimize(inline, mediaType: "application/xhtml+xml") == inline + "\n", "Do not add whitespace between inline siblings")
    let cdata = "<body><![CDATA[visible text]]><p>paragraph</p></body>"
    try check(EPUBOptimizer.optimize(cdata, mediaType: "application/xhtml+xml") == cdata + "\n", "CDATA is visible text, not an ignorable structural node")
    let preserve = "<html><body><div xml:space='preserve'><p> a </p>   <p>b</p></div><svg><text> A  B </text></svg><script><![CDATA[let x={a:1};]]></script><style>p{color:red}</style></body></html>"
    let preserveResult = EPUBOptimizer.optimize(preserve, mediaType: "application/xhtml+xml")
    for exact in ["<div xml:space='preserve'><p> a </p>   <p>b</p></div>", "<svg><text> A  B </text></svg>", "<script><![CDATA[let x={a:1};]]></script>", "<style>p{color:red}</style>"] {
        try check(preserveResult.contains(exact), "Protected markup element modified")
    }
    try idempotent(preserve, "application/xhtml+xml")
    for spaceAttribute in [#"xml:space="preser&#118;e""#, "xml:space = 'preser&#x76;e'", #"xml:space="default""#] {
        let subtree = "<div " + spaceAttribute + "><p>a</p>   <p>b</p><div><p>c</p>  <p>d</p></div></div>"
        let input = "<html><body>" + subtree + "<section><p>outside</p><p>formatted</p></section></body></html>"
        let result = EPUBOptimizer.optimize(input, mediaType: "application/xhtml+xml")
        try check(result.contains(subtree), "Explicit xml:space subtree and attribute spelling must stay byte-exact")
        try check(result.contains("<section>\n"), "Unprotected sibling must still be formatted")
        try idempotent(input, "application/xhtml+xml")
    }
    for malformed in ["<html><body></html>", "<html><p title='broken></p></html>", "<!--missing", "<html><![CDATA[missing"] {
        try check(EPUBOptimizer.optimize(malformed, mediaType: "application/xhtml+xml") == malformed, "Malformed markup must stay unchanged")
    }
    let nested = #"<html xmlns="http://www.w3.org/1999/xhtml"><body><img src = 'cover.png'/><div id = "part"><p class = 'lead'>one <em>two</em> three</p><p>four</p></div></body></html>"#
    let nestedResult = EPUBOptimizer.optimize(nested, mediaType: "application/xhtml+xml")
    try check(nestedResult.contains("<img src='cover.png' /><div id=\"part\">\n"), "Compact adjacent blocks can format independently without inserting new whitespace after an inline image")
    try check(nestedResult.contains("<p class='lead'>one <em>two</em> three</p>\n"), "Spacing around attributes must not touch mixed text")
    try idempotent(nested, "application/xhtml+xml")
    let titleValue = String(repeating: "слово ", count: 18) + "&amp; конец"
    let longTag = "<div><p title = '" + titleValue + "' class = \"body\">текст</p></div>"
    let longResult = EPUBOptimizer.optimize(longTag, mediaType: "application/xhtml+xml")
    try check(longResult.contains("<p\n    title='" + titleValue + "'\n    class=\"body\"\n  >текст</p>"), "Long quoted attribute lists wrap safely at attribute boundaries")
    try idempotent(longTag, "application/xhtml+xml")
    let nonBreaking = "<div><p>A</p>\u{00a0}<p>B</p></div>"
    try check(EPUBOptimizer.optimize(nonBreaking, mediaType: "application/xhtml+xml").contains("</p>\u{00a0}<p>"), "NBSP in markup is rendered text, not indentation")
    let explicitSpace = #"<div style="white-space: pre-wrap"><p>A</p>    <p>B</p></div>"#
    try check(EPUBOptimizer.optimize(explicitSpace, mediaType: "application/xhtml+xml") == explicitSpace + "\n", "Explicit whitespace-sensitive CSS protects its subtree")
    for invalid in ["<P></p>", "<div><img></div>", "<root xmlns:a='x' xmlns:b='y'><a:item></b:item></root>", "<p title=unquoted>bad</p>", "<p x='1' x='2'/>"] {
        try check(EPUBOptimizer.optimize(invalid, mediaType: "application/xhtml+xml") == invalid, "Malformed XHTML must be left byte-exact: \(invalid)")
    }
    let ncx = "<?xml version='1.0'?><ncx><navMap><navPoint><navLabel><text>Chapter 1</text></navLabel></navPoint></navMap></ncx>"
    try check(EPUBOptimizer.optimize(ncx, mediaType: "application/x-dtbncx+xml").contains("\n  <navMap>\n    <navPoint>"), "XML navigation formatting")
    try idempotent(ncx, "application/x-dtbncx+xml")
    let js = "function f(){const a={x:1};if(a){return a.x;}return 0;}"
    let jsResult = EPUBOptimizer.optimize(js, mediaType: "text/javascript")
    try check(jsResult.contains("function f(){\n  const a={\n    x:1\n  };\n"), "JavaScript block indentation")
    try check(jsResult.contains("if(a){\n    return a.x;\n  }"), "Nested JavaScript indentation")
    try idempotent(js, "text/javascript")
    let returnObject = "function f(){return {value:1};}function g(){throw {error:true};}"
    let returnObjectResult = EPUBOptimizer.optimize(returnObject, mediaType: "text/javascript")
    try check(returnObjectResult.contains("return {\n    value:1\n  };"), "Never insert an ASI boundary between return and its object literal")
    try check(returnObjectResult.contains("throw {\n    error:true\n  };"), "Never insert a newline after throw")
    try idempotent(returnObject, "text/javascript")
    let asi = "function f(){return\n{x:1};}\na\n++b;\nasync\nfunction g(){}"
    let asiResult = EPUBOptimizer.optimize(asi, mediaType: "text/javascript")
    try check(asiResult.contains("return\n  {"), "return newline/ASI must survive")
    try check(asiResult.contains("a\n++b;"), "Postfix/prefix newline boundary must survive")
    try check(asiResult.contains("async\nfunction"), "async newline boundary must survive")
    try idempotent(asi, "text/javascript")
    let noASI = "function f(){return\u{000C}1;}function g(){return\u{000B}2;}"
    let noASIResult = EPUBOptimizer.optimize(noASI, mediaType: "text/javascript")
    try check(noASIResult.contains("return 1;") && noASIResult.contains("return 2;"), "JS form-feed and vertical-tab cannot become ASI line terminators")
    try idempotent(noASI, "text/javascript")
    let realASI = "function f(){return\u{2028}1;}function g(){return\u{2029}2;}"
    let realASIResult = EPUBOptimizer.optimize(realASI, mediaType: "text/javascript")
    try check(realASIResult.contains("return\n  1;") && realASIResult.contains("return\n  2;"), "ECMAScript LS/PS must preserve ASI boundaries")
    try idempotent(realASI, "text/javascript")
    let literal = "function f(){const s='a  {; b';const t=`two\n   lines`; // comment {\nreturn s;}"
    let literalResult = EPUBOptimizer.optimize(literal, mediaType: "text/javascript")
    try check(literalResult.contains("'a  {; b'"), "JS string bytes preserved")
    try check(literalResult.contains("`two\n   lines`"), "JS multiline literal bytes preserved")
    try check(literalResult.contains("// comment {\n"), "JS comment boundaries preserved")
    try idempotent(literal, "text/javascript")
    for unknown in [#"const re=/[{};]+/g;function f(){return re;}"#, "const t=`hi ${ {x: `nested`} }`;", "const x=a/b;", "function f(){", "const a='unterminated"] {
        try check(EPUBOptimizer.optimize(unknown, mediaType: "text/javascript") == unknown, "Ambiguous or malformed JS must stay unchanged")
    }
    let forLoop = "for(let i=0;i<3;i++){run(i);}"
    try check(EPUBOptimizer.optimize(forLoop, mediaType: "text/javascript").contains("for(let i=0;i<3;i++){\n  run(i);\n}"), "For-loop header semicolons must stay on one line")
    try idempotent(forLoop, "text/javascript")
    try check(EPUBOptimizer.optimize("a\r\nb", mediaType: "text/plain") == "a\r\nb", "unsupported resources remain untouched")
}
