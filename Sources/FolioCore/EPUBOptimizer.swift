import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Readable, conservative source formatting. EPUB prose and literal token streams are
/// preserved; the formatter never rewrites selectors, identifiers, URLs or expressions.
public enum EPUBOptimizer {
    public static func optimize(_ text: String, mediaType: String) -> String {
        // Bound synchronous formatting work; oversized or unfamiliar resources stay untouched.
        guard text.utf8.count <= 2 * 1024 * 1024 else { return text }
        switch mediaType {
        case "text/css": return formatCSS(text)
        case "application/javascript", "text/javascript", "application/ecmascript", "text/ecmascript":
            return formatJavaScript(text)
        case "application/xhtml+xml", "text/html", "application/xml", "text/xml", "application/x-dtbncx+xml":
            return formatMarkup(text, htmlFamily: mediaType.contains("html"), looseHTML: mediaType == "text/html")
        default: return text
        }
    }

    private enum Kind { case whitespace, comment, string, text, punctuation }
    private struct Token { var text: String; var kind: Kind }
    private struct Writer {
        var output = ""
        var depth = 0
        var atLineStart = true
        var cssMode = false
        private func isLineBreak(_ ch: Character) -> Bool {
            cssMode ? ch.unicodeScalars.allSatisfy { [0x0A, 0x0D, 0x0C].contains(Int($0.value)) } : EPUBOptimizer.jsLineTerminator(ch)
        }
        private func isSeparator(_ ch: Character) -> Bool { cssMode ? EPUBOptimizer.cssWhitespace(ch) : EPUBOptimizer.jsWhitespace(ch) }
        mutating func append(_ text: String, indent: Bool = true) {
            guard !text.isEmpty else { return }
            if atLineStart && indent { output += String(repeating: "  ", count: max(0, depth)) }
            output += text
            atLineStart = text.last.map(isLineBreak) == true
        }
        mutating func space() {
            if !atLineStart, let last = output.last, !isSeparator(last) { output += " " }
        }
        mutating func newline() {
            while output.last == " " || output.last == "\t" { output.removeLast() }
            if !output.isEmpty && output.last.map(isLineBreak) != true { output += "\n" }
            atLineStart = true
        }
        mutating func finish() -> String { newline(); return output }
    }

    private static func formatCSS(_ source: String) -> String {
        guard let tokens = cssTokens(source) else { return source }
        var protected = Set<Int>()
        var customColons = Set<Int>()
        var customClosers = Set<Int>()
        // The *entire* custom-property value is a token stream. Even whitespace can
        // be meaningful when substituted, so keep it byte-for-byte, including braces.
        for i in tokens.indices where tokens[i].text == ":" {
            guard let name = previousSignificant(tokens, before: i), tokens[name].kind == .text,
                  tokens[name].text.hasPrefix("--") else { continue }
            let boundary = previousSignificant(tokens, before: name)
            guard boundary == nil || ["{", ";"].contains(tokens[boundary!].text) else { continue }
            customColons.insert(i)
            var nested = 0
            var cursor = i + 1
            while cursor < tokens.count {
                let token = tokens[cursor]
                if token.kind == .punctuation {
                    if nested == 0 && [";", "}"].contains(token.text) { break }
                    if ["(", "[", "{"].contains(token.text) { nested += 1 }
                    if [")", "]", "}"].contains(token.text) { nested -= 1 }
                }
                protected.insert(cursor)
                cursor += 1
            }
            if cursor < tokens.count && tokens[cursor].text == "}" { customClosers.insert(cursor) }
        }
        var writer = Writer(cssMode: true)
        var parentheses = 0
        var brackets = 0
        let declarationColons = Set(tokens.indices.filter { tokens[$0].text == ":" && !customColons.contains($0) && isDeclarationColon(tokens, at: $0) })
        for i in tokens.indices {
            let token = tokens[i]
            if protected.contains(i) { writer.append(token.text, indent: false); continue }
            if parentheses > 0 || brackets > 0 {
                // Preserve the complete function or selector token stream, not just its strings.
                if token.kind == .punctuation {
                    switch token.text {
                    case "(": parentheses += 1
                    case ")": parentheses -= 1
                    case "[": brackets += 1
                    case "]": brackets -= 1
                    default: break
                    }
                }
                writer.append(token.text, indent: false); continue
            }
            switch token.kind {
            case .whitespace:
                if i > 0 && declarationColons.contains(i - 1) { continue }
                writer.space()
            case .punctuation:
                switch token.text {
                case "(": parentheses += 1; writer.append(token.text)
                case ")": parentheses -= 1; writer.append(token.text)
                case "[": brackets += 1; writer.append(token.text)
                case "]": brackets -= 1; writer.append(token.text)
                case "{" where parentheses == 0 && brackets == 0:
                    writer.space(); writer.append("{"); writer.depth += 1; writer.newline()
                case "}" where parentheses == 0 && brackets == 0:
                    writer.depth = max(0, writer.depth - 1)
                    // A final custom property may omit its semicolon. A newline before
                    // its closing brace would become part of the custom token stream.
                    if !customClosers.contains(i) { writer.newline() }
                    writer.append("}", indent: !customClosers.contains(i)); writer.newline()
                case ";" where parentheses == 0 && brackets == 0:
                    writer.append(";"); writer.newline()
                case ":":
                    // Canonicalize declaration separators, never a selector pseudo-class.
                    if declarationColons.contains(i) || customColons.contains(i) {
                        while writer.output.last == " " || writer.output.last == "\t" { writer.output.removeLast() }
                    }
                    writer.append(":")
                    if parentheses == 0, brackets == 0, declarationColons.contains(i) { writer.space() }
                case ",":
                    // CSS commas delimit selector/value lists outside protected functions
                    // and custom properties. Escaped identifiers were rejected by the lexer.
                    while writer.output.last == " " || writer.output.last == "\t" { writer.output.removeLast() }
                    writer.append(","); writer.space()
                default: writer.append(token.text)
                }
            default: writer.append(token.text)
            }
        }
        return writer.finish()
    }

    private static func previousSignificant(_ tokens: [Token], before index: Int) -> Int? {
        guard index > 0 else { return nil }
        return stride(from: index - 1, through: 0, by: -1).first { tokens[$0].kind != .whitespace && tokens[$0].kind != .comment }
    }

    private static func isDeclarationColon(_ tokens: [Token], at index: Int) -> Bool {
        guard let name = previousSignificant(tokens, before: index), tokens[name].kind == .text,
              tokens[name].text.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) || $0 == "-" }),
              let boundary = previousSignificant(tokens, before: name), ["{", ";"].contains(tokens[boundary].text) else { return false }
        var depth = 0
        for token in tokens.dropFirst(index + 1) where token.kind == .punctuation {
            if ["(", "["].contains(token.text) { depth += 1 }
            if [")", "]"].contains(token.text) { depth -= 1 }
            if depth == 0 {
                if token.text == "{" { return false } // A nested selector, not a declaration.
                if [";", "}"].contains(token.text) { return true }
            }
        }
        return false
    }

    private static func cssWhitespace(_ ch: Character) -> Bool {
        ch.unicodeScalars.allSatisfy { [0x09, 0x0A, 0x0C, 0x0D, 0x20].contains(Int($0.value)) }
    }

    private static func cssTokens(_ source: String) -> [Token]? {
        let c = Array(source)
        var i = 0
        var result: [Token] = []
        var stack: [Character] = []
        let opens: [Character: Character] = ["(": ")", "[": "]", "{": "}"]
        let punctuation: Set<Character> = ["(", ")", "[", "]", "{", "}", ":", ";", ","]
        while i < c.count {
            let start = i
            let ch = c[i]
            if cssWhitespace(ch) {
                while i < c.count && cssWhitespace(c[i]) { i += 1 }
                result.append(Token(text: String(c[start..<i]), kind: .whitespace))
            } else if ch == "/", i + 1 < c.count, c[i + 1] == "*" {
                i += 2
                while i + 1 < c.count && !(c[i] == "*" && c[i + 1] == "/") { i += 1 }
                guard i + 1 < c.count else { return nil }
                i += 2; result.append(Token(text: String(c[start..<i]), kind: .comment))
            } else if ch == "\"" || ch == "'" {
                guard let end = quotedEnd(c, from: i, quote: ch, multiline: false) else { return nil }
                i = end; result.append(Token(text: String(c[start..<i]), kind: .string))
            } else if punctuation.contains(ch) {
                if let close = opens[ch] { guard stack.count < 256 else { return nil }; stack.append(close) }
                else if [")", "]", "}"].contains(ch), stack.popLast() != ch { return nil }
                i += 1; result.append(Token(text: String(ch), kind: .punctuation))
            } else {
                while i < c.count {
                    let ch = c[i]
                    if cssWhitespace(ch) || punctuation.contains(ch) || ch == "\"" || ch == "'" { break }
                    if ch == "/", i + 1 < c.count, c[i + 1] == "*" { break }
                    // CSS escaped identifiers and malformed byte streams stay untouched.
                    if ch == "\\" || ch == "\u{0}" { return nil }
                    i += 1
                }
                result.append(Token(text: String(c[start..<i]), kind: .text))
            }
        }
        return stack.isEmpty ? result : nil
    }

    // MARK: Markup

    private final class Element {
        var opening: String
        var closing = ""
        let name: String
        let qualifiedName: String
        let preserve: Bool
        var children: [Markup] = []
        init(opening: String, name: String, qualifiedName: String, preserve: Bool) {
            self.opening = opening; self.name = name; self.qualifiedName = qualifiedName; self.preserve = preserve
        }
    }
    private enum Markup { case element(Element), raw(String), text(String) }

    private static func xmlWhitespace(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { [0x09, 0x0A, 0x0D, 0x20].contains(Int($0.value)) }
    }

    private static func isWellFormedXML(_ text: String) -> Bool {
        // Do not process user-defined entity declarations; their expansion
        // and whitespace semantics are outside this source formatter.
        guard text.range(of: "<!ENTITY", options: .caseInsensitive) == nil else { return false }
        let parser = XMLParser(data: Data(text.utf8))
        parser.shouldResolveExternalEntities = false
        return parser.parse()
    }

    private static func formatMarkup(_ source: String, htmlFamily: Bool, looseHTML: Bool) -> String {
        var input = source
        let bom = input.first == "\u{feff}" ? String(input.removeFirst()) : ""
        // XML and XHTML have case-sensitive, qualified tag names. Refuse an
        // invalid XML input rather than making it superficially pretty. HTML's
        // balanced non-XML subset is handled by the token-preserving parser.
        guard (looseHTML || isWellFormedXML(input)),
              let nodes = parseMarkup(input, looseHTML: looseHTML) else { return source }
        let meaningful = nodes.filter { if case .text(let t) = $0 { return !xmlWhitespace(t) }; return true }
        guard !meaningful.isEmpty else { return source }
        let output = meaningful.map { render($0, depth: 0, isHTML: htmlFamily) }.joined(separator: "\n") + "\n"
        guard looseHTML || isWellFormedXML(output) else { return source }
        // Do not globally normalize line endings, BOMs, raw text, code or CDATA.
        return bom + output
    }

    // Only the syntax outside quoted attribute values is eligible for spacing.
    // Unknown forms (including HTML boolean/unquoted attributes) stay as supplied.
    private static func formatOpeningTag(_ raw: String, depth: Int? = nil) -> String {
        let c = Array(raw)
        guard c.first == "<", c.last == ">" else { return raw }
        var i = 1
        func white(_ ch: Character) -> Bool { xmlWhitespace(String(ch)) }
        func nameEnd(_ ch: Character) -> Bool { white(ch) || ["=", ">", "/", "<", "'", "\""].contains(ch) }
        while i < c.count && !nameEnd(c[i]) { i += 1 }
        guard i > 1 else { return raw }
        let namePrefix = String(c[0..<i])
        var attributes: [String] = []
        func finish(_ closing: String) -> String {
            let inline = namePrefix + attributes.map { " " + $0 }.joined() + (closing == "/>" ? " />" : closing)
            // Wrap long, quoted-attribute lists at safe attribute boundaries.
            // Attribute contents, entities, quoting and order are retained.
            guard let depth, inline.count + depth * 2 > 100, attributes.count > 1 else { return inline }
            let indent = String(repeating: "  ", count: depth)
            return namePrefix + "\n" + attributes.map { indent + "  " + $0 }.joined(separator: "\n") + "\n" + indent + closing
        }
        while i < c.count {
            let start = i
            while i < c.count && white(c[i]) { i += 1 }
            guard i < c.count else { return raw }
            if c[i] == ">", i == c.count - 1 { return finish(">") }
            if c[i] == "/", i == c.count - 2, c[i+1] == ">" { return finish("/>") }
            guard i > start else { return raw }
            let nameStart = i
            while i < c.count && !nameEnd(c[i]) { i += 1 }
            guard i > nameStart else { return raw }
            let name = String(c[nameStart..<i])
            while i < c.count && white(c[i]) { i += 1 }
            guard i < c.count, c[i] == "=" else { return raw }
            i += 1
            while i < c.count && white(c[i]) { i += 1 }
            guard i < c.count, c[i] == "'" || c[i] == "\"" else { return raw }
            let quote = c[i], valueStart = i
            i += 1
            while i < c.count && c[i] != quote { i += 1 }
            guard i < c.count else { return raw }
            i += 1
            attributes.append(name + "=" + String(c[valueStart..<i]))
        }
        return raw
    }

    private static func render(_ node: Markup, depth: Int, isHTML: Bool) -> String {
        switch node {
        case .raw(let text), .text(let text): return text
        case .element(let element):
            let opening = element.preserve ? element.opening : formatOpeningTag(element.opening, depth: depth)
            let compact = { opening + element.children.map { rawMarkup($0) }.joined() + element.closing }
            guard !element.preserve, !element.children.isEmpty else { return compact() }
            let children = element.children.filter { if case .text(let t) = $0 { return !xmlWhitespace(t) }; return true }
            guard !children.isEmpty, !children.contains(where: { if case .text = $0 { return true }; return false }) else { return compact() }
            guard !children.contains(where: { if case .raw(let text) = $0 { return text.hasPrefix("<![CDATA[") }; return false }) else { return compact() }
            // New line breaks inside inline/mixed prose change rendered text. Format only
            // containers with structural block children (or metadata in head).
            let structural: Set<String> = ["html", "head", "body", "div", "section", "article", "aside", "header", "footer", "main", "nav", "ul", "ol", "li", "dl", "dt", "dd", "table", "thead", "tbody", "tfoot", "tr", "td", "th", "blockquote", "figure", "figcaption", "form", "fieldset", "details", "summary"]
            let blockChildren = structural.union(["p", "h1", "h2", "h3", "h4", "h5", "h6", "hr", "pre", "address"])
            let canFormat = !isHTML || (structural.contains(element.name) && children.allSatisfy {
                if case .element(let child) = $0 { return element.name == "head" || blockChildren.contains(child.name) }
                return true
            })
            if !canFormat {
                // A structural parent may contain an inline image/foreign element
                // next to block siblings. Keep the parent-level adjacency exactly
                // and format only the independently structural blocks inside it.
                guard isHTML && structural.contains(element.name) else { return compact() }
                return opening + element.children.map { child in
                    if case .element(let nested) = child, blockChildren.contains(nested.name) {
                        return render(child, depth: depth + 1, isHTML: isHTML)
                    }
                    return rawMarkup(child)
                }.joined() + element.closing
            }
            let indent = String(repeating: "  ", count: depth)
            let childIndent = indent + "  "
            return opening + "\n" + children.map { childIndent + render($0, depth: depth + 1, isHTML: isHTML) }.joined(separator: "\n") + "\n" + indent + element.closing
        }
    }

    private static func rawMarkup(_ node: Markup) -> String {
        switch node {
        case .raw(let text), .text(let text): return text
        case .element(let e): return e.opening + e.children.map(rawMarkup).joined() + e.closing
        }
    }

    private static func parseMarkup(_ source: String, looseHTML: Bool) -> [Markup]? {
        let c = Array(source)
        var roots: [Markup] = []
        var stack: [Element] = []
        var i = 0
        func add(_ node: Markup) { if let parent = stack.last { parent.children.append(node) } else { roots.append(node) } }
        func prefix(_ text: String, _ at: Int) -> Bool { let p = Array(text); return at + p.count <= c.count && Array(c[at..<(at + p.count)]) == p }
        let preserveNames: Set<String> = ["pre", "code", "textarea", "script", "style", "svg", "math"]
        let voidHTML: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"]
        while i < c.count {
            let start = i
            guard c[i] == "<" else {
                while i < c.count && c[i] != "<" { i += 1 }
                add(.text(String(c[start..<i]))); continue
            }
            var terminator: String?
            if prefix("<!--", i) { terminator = "-->"; i += 4 }
            else if prefix("<![CDATA[", i) { terminator = "]]>"; i += 9 }
            else if prefix("<?", i) { terminator = "?>"; i += 2 }
            if let terminator {
                while i < c.count && !prefix(terminator, i) { i += 1 }
                guard i < c.count else { return nil }
                i += terminator.count; add(.raw(String(c[start..<i]))); continue
            }
            var quote: Character?
            var subsetDepth = 0
            i += 1
            while i < c.count {
                let ch = c[i]
                if let q = quote { if ch == q { quote = nil } }
                else if ch == "\"" || ch == "'" { quote = ch }
                else if ch == "[" { subsetDepth += 1 }
                else if ch == "]" { subsetDepth -= 1 }
                else if ch == ">" && subsetDepth == 0 { break }
                i += 1
            }
            guard i < c.count, quote == nil else { return nil }
            i += 1
            let raw = String(c[start..<i])
            if raw.hasPrefix("<!") { add(.raw(raw)); continue }
            let closing = raw.hasPrefix("</")
            let nameStart = closing ? 2 : 1
            let tagChars = Array(raw)
            let fullName = String(tagChars.dropFirst(nameStart).prefix { !$0.isWhitespace && $0 != ">" && $0 != "/" })
            let qualifiedName = looseHTML ? fullName.lowercased() : fullName
            let name = qualifiedName.split(separator: ":").last.map(String.init)?.lowercased() ?? ""
            guard !name.isEmpty else { return nil }
            if closing {
                guard let element = stack.popLast(), element.qualifiedName == qualifiedName else { return nil }
                element.closing = raw
            } else {
                // XML character references in an attribute value can spell "preserve".
                // Conservatively retain any explicit xml:space subtree (including "default")
                // without decoding or rewriting the original attribute bytes.
                let preserveSpace = raw.range(of: #"\bxml:space\s*="#, options: .regularExpression) != nil
                // Explicit CSS whitespace styles and foreign qualified names are
                // ambiguous; leave their entire subtree unchanged.
                let whitespaceStyle = raw.range(of: #"\bwhite-space\s*:"#, options: [.regularExpression, .caseInsensitive]) != nil
                let preserve = (stack.last?.preserve ?? false) || preserveNames.contains(name) || preserveSpace || whitespaceStyle || fullName.contains(":")
                let element = Element(opening: preserve ? raw : formatOpeningTag(raw), name: name, qualifiedName: qualifiedName, preserve: preserve)
                add(.element(element))
                if !raw.hasSuffix("/>") && !(looseHTML && voidHTML.contains(name)) {
                    guard stack.count < 256 else { return nil }
                    stack.append(element)
                }
            }
        }
        return stack.isEmpty ? roots : nil
    }

    // MARK: JavaScript

    private static func formatJavaScript(_ source: String) -> String {
        // Legacy HTML comments and hashbang syntax are context-sensitive.
        guard !source.contains("<!--"), !source.contains("-->"), !source.hasPrefix("#!"),
              let tokens = javascriptTokens(source) else { return source }
        var writer = Writer()
        var parentheses = 0
        for i in tokens.indices {
            let token = tokens[i]
            switch token.kind {
            case .whitespace:
                // Never remove an existing line terminator: return/throw/yield and
                // postfix operators rely on JavaScript's automatic semicolon insertion.
                if token.text.contains(where: jsLineTerminator) { writer.newline() } else { writer.space() }
            case .punctuation:
                switch token.text {
                case "(": parentheses += 1; writer.append("(")
                case ")": parentheses -= 1; writer.append(")")
                case "{":
                    writer.append("{"); writer.depth += 1
                    if nextSignificant(tokens, after: i).map({ tokens[$0].text != "}" }) ?? false { writer.newline() }
                case "}":
                    writer.depth = max(0, writer.depth - 1)
                    if previousSignificant(tokens, before: i).map({ tokens[$0].text != "{" }) ?? false { writer.newline() }
                    writer.append("}")
                case ";":
                    writer.append(";")
                    if parentheses == 0 { writer.newline() }
                default: writer.append(token.text)
                }
            default: writer.append(token.text)
            }
        }
        return writer.finish()
    }

    private static func nextSignificant(_ tokens: [Token], after index: Int) -> Int? {
        guard index + 1 < tokens.count else { return nil }
        return ((index + 1)..<tokens.count).first { tokens[$0].kind != .whitespace && tokens[$0].kind != .comment }
    }

    private static func quotedEnd(_ c: [Character], from start: Int, quote: Character, multiline: Bool) -> Int? {
        var i = start + 1
        while i < c.count {
            if c[i] == "\\" { guard i + 1 < c.count else { return nil }; i += 2 }
            else if c[i] == quote { return i + 1 }
            else { if !multiline && c[i].isNewline { return nil }; i += 1 }
        }
        return nil
    }

    // ECMAScript's lexical whitespace is not Swift Character.isNewline:
    // form feed and vertical tab are whitespace but not ASI boundaries.
    private static func jsLineTerminator(_ ch: Character) -> Bool {
        ch.unicodeScalars.allSatisfy { [0x0A, 0x0D, 0x2028, 0x2029].contains(Int($0.value)) }
    }

    private static func jsWhitespace(_ ch: Character) -> Bool {
        ch.unicodeScalars.allSatisfy { scalar in
            [0x09, 0x0B, 0x0C, 0x0A, 0x0D, 0x2028, 0x2029, 0xFEFF].contains(Int(scalar.value)) ||
                scalar.properties.generalCategory == .spaceSeparator
        }
    }

    private static func javascriptTokens(_ source: String) -> [Token]? {
        let c = Array(source)
        var result: [Token] = []
        var stack: [Character] = []
        var i = 0
        let opens: [Character: Character] = ["(": ")", "[": "]", "{": "}"]
        let punctuation: Set<Character> = ["(", ")", "[", "]", "{", "}", ";"]
        while i < c.count {
            let start = i
            let ch = c[i]
            if jsWhitespace(ch) {
                while i < c.count && jsWhitespace(c[i]) { i += 1 }
                result.append(Token(text: String(c[start..<i]), kind: .whitespace))
            } else if ch == "/", i + 1 < c.count, c[i + 1] == "/" {
                while i < c.count && !jsLineTerminator(c[i]) { i += 1 }
                result.append(Token(text: String(c[start..<i]), kind: .comment))
            } else if ch == "/", i + 1 < c.count, c[i + 1] == "*" {
                i += 2
                while i + 1 < c.count && !(c[i] == "*" && c[i + 1] == "/") { i += 1 }
                guard i + 1 < c.count else { return nil }
                i += 2; result.append(Token(text: String(c[start..<i]), kind: .comment))
            } else if ch == "\"" || ch == "'" || ch == "`" {
                // Template interpolation can contain arbitrary nested JS/templates.
                // Preserve the whole script rather than guess at its lexical boundaries.
                guard let end = quotedEnd(c, from: i, quote: ch, multiline: ch == "`") else { return nil }
                let literal = String(c[start..<end])
                if ch == "`", literal.contains("${") { return nil }
                i = end; result.append(Token(text: literal, kind: .string))
            } else if ch == "/" {
                // Distinguishing a regex from division requires parsing the JS grammar,
                // especially after `if (...)`. Keep such scripts unchanged, safely.
                return nil
            } else if punctuation.contains(ch) {
                if let close = opens[ch] { guard stack.count < 256 else { return nil }; stack.append(close) }
                else if [")", "]", "}"].contains(ch), stack.popLast() != ch { return nil }
                i += 1; result.append(Token(text: String(ch), kind: .punctuation))
            } else {
                while i < c.count && !jsWhitespace(c[i]) && !punctuation.contains(c[i]) && !["'", "\"", "`", "/"].contains(c[i]) {
                    if c[i] == "\u{0}" || c[i] == "\\" { return nil }
                    i += 1
                }
                result.append(Token(text: String(c[start..<i]), kind: .text))
            }
        }
        return stack.isEmpty ? result : nil
    }
}
