import Foundation
import AppKit

enum SyntaxTokenKind: String, Equatable {
    case keyword, tag, attribute, string, comment, number, selector, punctuation, entity
}

struct SyntaxToken: Equatable {
    let range: NSRange
    let kind: SyntaxTokenKind
}

/// A bounded lexical pass over UTF-16 offsets, matching NSTextStorage's range model.
/// Tokens never alter the source. Strings/comments are consumed before punctuation.
struct SourcePair: Equatable {
    let first: NSRange
    let second: NSRange
    let firstTrigger: NSRange
    let secondTrigger: NSRange
}

/// Indexed, immutable results; cursor movement performs a binary lookup, never a scan.
struct SourcePairIndex {
    private struct Entry { let trigger: NSRange; let pair: SourcePair }
    private let entries: [Entry]
    init(_ pairs: [SourcePair] = []) {
        entries = pairs.flatMap { [Entry(trigger: $0.firstTrigger, pair: $0), Entry(trigger: $0.secondTrigger, pair: $0)] }
            .sorted { $0.trigger.location < $1.trigger.location }
    }
    func match(at offset: Int) -> SourcePair? {
        guard offset >= 0 else { return nil }
        var lo = 0, hi = entries.count
        while lo < hi { let mid = lo + (hi - lo) / 2; if entries[mid].trigger.location <= offset { lo = mid + 1 } else { hi = mid } }
        guard lo > 0 else { return nil }
        let entry = entries[lo - 1]
        return offset <= NSMaxRange(entry.trigger) ? entry.pair : nil
    }
}

enum SyntaxHighlighter {
    static let maximumHighlightedLength = 2_000_000

    static func tokens(in source: String, language: String) -> [SyntaxToken] {
        analyze(in: source, language: language).tokens
    }

    static func analyze(in source: String, language: String) -> (tokens: [SyntaxToken], pairs: SourcePairIndex) {
        let input = source as NSString
        var length = min(input.length, maximumHighlightedLength)
        if length < input.length && length > 0 && (0xD800...0xDBFF).contains(Int(input.character(at: length - 1))) { length -= 1 }
        let units = Array(input.substring(to: length).utf16)
        let lexer = Lexer(units)
        if language.lowercased().contains("css") {
            lexer.css(0, units.count)
        } else if language.lowercased().contains("javascript") || language.lowercased().contains("ecmascript") || language.lowercased() == "js" {
            lexer.javascript(0, units.count)
        } else {
            lexer.markup(0, units.count)
        }
        return (lexer.output, SourcePairIndex(lexer.pairs))
    }

    private final class Lexer {
        let u: [UInt16]
        var output: [SyntaxToken] = []
        var pairs: [SourcePair] = []
        func pair(_ first: NSRange, _ second: NSRange, firstTrigger: NSRange? = nil, secondTrigger: NSRange? = nil) {
            guard pairs.count < 150_000 else { return }
            pairs.append(SourcePair(first: first, second: second, firstTrigger: firstTrigger ?? first, secondTrigger: secondTrigger ?? second))
        }
        func bracket(_ c: UInt16, at i: Int, stack: inout [(UInt16, Int)]) {
            if [40, 91, 123].contains(c) { stack.append((c, i)); return }
            let expected: UInt16
            switch c { case 41: expected = 40; case 93: expected = 91; case 125: expected = 123; default: return }
            guard let last = stack.last, last.0 == expected else { stack.removeAll(keepingCapacity: true); return }
            _ = stack.popLast()
            pair(NSRange(location: last.1, length: 1), NSRange(location: i, length: 1))
        }
        init(_ units: [UInt16]) { u = units; output.reserveCapacity(min(units.count / 8, 20_000)) }
        func add(_ start: Int, _ end: Int, _ kind: SyntaxTokenKind) {
            guard end > start, output.count < 150_000 else { return }
            output.append(SyntaxToken(range: NSRange(location: start, length: end - start), kind: kind))
        }
        func matches(_ position: Int, _ literal: String, limit: Int) -> Bool {
            let units = Array(literal.utf16)
            return position + units.count <= limit && u[position..<position + units.count].elementsEqual(units)
        }
        func skipSpace(_ position: Int, _ end: Int) -> Int {
            var i = position
            while i < end && space(u[i]) { i += 1 }
            return i
        }
        func word(_ start: Int, _ end: Int) -> String { String(decoding: u[start..<end], as: UTF16.self) }
        func quoted(_ start: Int, _ end: Int, escape: Bool = true) -> Int {
            let quote = u[start]
            var i = start + 1
            while i < end {
                if escape && u[i] == 92 { i = min(i + 2, end); continue }
                if u[i] == quote { return i + 1 }
                i += 1
            }
            return end
        }
        func through(_ start: Int, _ literal: String, _ end: Int) -> Int {
            var i = start
            while i < end {
                if matches(i, literal, limit: end) { return i + literal.utf16.count }
                i += 1
            }
            return end
        }
        func blockComment(_ start: Int, _ end: Int) -> Int {
            let finish = through(start + 2, "*/", end)
            add(start, finish, .comment)
            return finish
        }

        func markup(_ begin: Int, _ end: Int) {
            var i = begin
            var tags: [(name: String, token: NSRange, trigger: NSRange)] = []
            while i < end {
                if matches(i, "<!--", limit: end) {
                    let next = through(i + 4, "-->", end); add(i, next, .comment); i = next; continue
                }
                if matches(i, "<![CDATA[", limit: end) {
                    let next = through(i + 9, "]]>", end); add(i, next, .string); i = next; continue
                }
                if u[i] == 60 {
                    let start = i
                    i += 1
                    var closing = false
                    if i < end && u[i] == 47 { closing = true; i += 1 }
                    let declaration = i < end && (u[i] == 33 || u[i] == 63)
                    if declaration { i += 1 }
                    let nameStart = i
                    while i < end && name(u[i]) { i += 1 }
                    let exactName = word(nameStart, i)
                    let tagName = exactName.lowercased()
                    let tagToken = NSRange(location: start, length: i - start)
                    add(start, i, .tag)
                    var selfClosing = false
                    while i < end && u[i] != 62 {
                        if space(u[i]) { i += 1; continue }
                        if u[i] == 34 || u[i] == 39 {
                            let next = quoted(i, end, escape: false); add(i, next, .string); i = next; continue
                        }
                        if u[i] == 47 && i + 1 < end && u[i + 1] == 62 { selfClosing = true }
                        if name(u[i]) {
                            let attributeStart = i
                            while i < end && name(u[i]) { i += 1 }
                            add(attributeStart, i, .attribute)
                        } else { add(i, i + 1, .punctuation); i += 1 }
                    }
                    let complete = i < end
                    if complete { add(i, i + 1, .tag); i += 1 }
                    if complete && !declaration && !selfClosing && !exactName.isEmpty {
                        let trigger = NSRange(location: start, length: i - start)
                        if closing {
                            if let previous = tags.last, previous.name == exactName {
                                _ = tags.popLast()
                                pair(previous.token, tagToken, firstTrigger: previous.trigger, secondTrigger: trigger)
                            } else { tags.removeAll(keepingCapacity: true) }
                        } else { tags.append((exactName, tagToken, trigger)) }
                    }
                    if !closing && !selfClosing && (tagName == "script" || tagName == "style") {
                        let contentStart = i
                        while i < end {
                            if u[i] == 60 && i + 2 < end && u[i + 1] == 47 {
                                let tagEnd = min(end, i + 2 + tagName.utf16.count)
                                if word(i + 2, tagEnd).lowercased() == tagName { break }
                            }
                            i += 1
                        }
                        if tagName == "script" { javascript(contentStart, i) } else { css(contentStart, i) }
                    }
                    continue
                }
                if u[i] == 38 {
                    let start = i
                    var next = i + 1
                    while next < end && next - start < 32 && (name(u[next]) || u[next] == 35) { next += 1 }
                    if next < end && u[next] == 59 { add(start, next + 1, .entity); i = next + 1; continue }
                }
                i += 1
            }
        }

        func css(_ begin: Int, _ end: Int) {
            var i = begin
            var depth = 0
            var brackets: [(UInt16, Int)] = []
            while i < end {
                let c = u[i]
                if matches(i, "/*", limit: end) { i = blockComment(i, end); continue }
                if c == 34 || c == 39 { let next = quoted(i, end); add(i, next, .string); i = next; continue }
                bracket(c, at: i, stack: &brackets)
                if c == 123 { depth += 1; add(i, i + 1, .punctuation); i += 1; continue }
                if c == 125 { depth = max(0, depth - 1); add(i, i + 1, .punctuation); i += 1; continue }
                if c == 64 {
                    let start = i; i += 1
                    while i < end && name(u[i]) { i += 1 }
                    add(start, i, .keyword); continue
                }
                if digit(c) || (c == 35 && i + 1 < end && hexadecimal(u[i + 1])) {
                    let start = i; i += 1
                    while i < end && (name(u[i]) || u[i] == 46 || u[i] == 37) { i += 1 }
                    add(start, i, .number); continue
                }
                if identifierStart(c) || c == 45 {
                    let start = i; i += 1
                    while i < end && (identifierPart(u[i]) || u[i] == 45) { i += 1 }
                    let next = skipSpace(i, end)
                    if depth > 0 && next < end && u[next] == 58 { add(start, i, .attribute) }
                    else if depth == 0 { add(start, i, .selector) }
                    continue
                }
                if [58, 59, 40, 41, 44, 91, 93].contains(c) { add(i, i + 1, .punctuation) }
                i += 1
            }
        }

        func javascript(_ begin: Int, _ end: Int) {
            let keywords: Set<String> = ["as", "async", "await", "break", "case", "catch", "class", "const", "continue", "debugger", "default", "delete", "do", "else", "export", "extends", "false", "finally", "for", "from", "function", "get", "if", "import", "in", "instanceof", "let", "new", "null", "of", "return", "set", "static", "super", "switch", "this", "throw", "true", "try", "typeof", "undefined", "var", "void", "while", "with", "yield"]
            var i = begin
            var expressionMayStart = true
            var brackets: [(UInt16, Int)] = []
            while i < end {
                let c = u[i]
                if space(c) { i += 1; continue }
                if matches(i, "//", limit: end) {
                    let start = i; i += 2
                    while i < end && u[i] != 10 && u[i] != 13 { i += 1 }
                    add(start, i, .comment); continue
                }
                if matches(i, "/*", limit: end) { i = blockComment(i, end); continue }
                if c == 34 || c == 39 || c == 96 {
                    let next = quoted(i, end); add(i, next, .string); i = next; expressionMayStart = false; continue
                }
                if c == 47 && expressionMayStart {
                    let start = i
                    var next = i + 1
                    var inClass = false
                    var complete = false
                    while next < end && u[next] != 10 && u[next] != 13 {
                        if u[next] == 92 { next = min(next + 2, end); continue }
                        if u[next] == 91 { inClass = true }
                        if u[next] == 93 { inClass = false }
                        if u[next] == 47 && !inClass { next += 1; complete = true; break }
                        next += 1
                    }
                    if complete {
                        while next < end && identifierPart(u[next]) { next += 1 }
                        add(start, next, .string); i = next; expressionMayStart = false; continue
                    }
                }
                if digit(c) {
                    let start = i; i += 1
                    while i < end && (identifierPart(u[i]) || u[i] == 46) { i += 1 }
                    add(start, i, .number); expressionMayStart = false; continue
                }
                if identifierStart(c) {
                    let start = i; i += 1
                    while i < end && identifierPart(u[i]) { i += 1 }
                    let token = word(start, i)
                    if keywords.contains(token) { add(start, i, .keyword) }
                    expressionMayStart = ["return", "throw", "case", "delete", "void", "typeof", "yield", "await", "new", "in", "of"].contains(token)
                    continue
                }
                bracket(c, at: i, stack: &brackets)
                add(i, i + 1, .punctuation)
                expressionMayStart = ![41, 93].contains(c)
                i += 1
            }
        }

        func space(_ c: UInt16) -> Bool { c == 32 || c == 9 || c == 10 || c == 13 || c == 12 }
        func digit(_ c: UInt16) -> Bool { (48...57).contains(c) }
        func hexadecimal(_ c: UInt16) -> Bool { digit(c) || (65...70).contains(c) || (97...102).contains(c) }
        func identifierStart(_ c: UInt16) -> Bool { (65...90).contains(c) || (97...122).contains(c) || c == 95 || c == 36 || c >= 128 }
        func identifierPart(_ c: UInt16) -> Bool { identifierStart(c) || digit(c) }
        func name(_ c: UInt16) -> Bool { identifierPart(c) || c == 45 || c == 58 || c == 46 }
    }
}

struct SyntaxPalette {
    let background: NSColor
    let foreground: NSColor
    let selection: NSColor
    let selectionText: NSColor
    let colors: [SyntaxTokenKind: NSColor]

    static func resolved(_ theme: String, dark: Bool) -> SyntaxPalette {
        let isDark = theme == "xcodeDark" || theme == "solarizedDark" || (theme == "auto" && dark)
        let solarized = theme.hasPrefix("solarized")
        if solarized {
            return SyntaxPalette(background: color(isDark ? 0x002B36 : 0xFDF6E3), foreground: color(isDark ? 0xB6C8CD : 0x53676E),
                selection: color(isDark ? 0x24576A : 0xB4D5DB), selectionText: color(isDark ? 0xFDF6E3 : 0x002B36),
                colors: [.keyword: color(isDark ? 0xBFA027 : 0x876600), .tag: color(isDark ? 0x6EB8EB : 0x176FAD), .attribute: color(isDark ? 0x43C3B5 : 0x157A72),
                         .string: color(isDark ? 0xB7C94A : 0x657800), .comment: color(isDark ? 0x82979D : 0x677A80), .number: color(isDark ? 0xC899E0 : 0x9268B0),
                         .selector: color(isDark ? 0xE59B68 : 0xA45321), .punctuation: color(isDark ? 0x93A1A1 : 0x586E75), .entity: color(isDark ? 0xC899E0 : 0x9268B0)])
        }
        return SyntaxPalette(background: color(isDark ? 0x1F2027 : 0xFFFFFF), foreground: color(isDark ? 0xE5E5EB : 0x24242A),
            selection: color(isDark ? 0x3D5481 : 0xB7D5FF), selectionText: color(isDark ? 0xFFFFFF : 0x101C31),
            colors: [.keyword: color(isDark ? 0xF07BD2 : 0xA626A4), .tag: color(isDark ? 0x8DD3EF : 0x006699),
                     .attribute: color(isDark ? 0xC6A8F2 : 0x6F42A6), .string: color(isDark ? 0xF08F8E : 0xB42327),
                     .comment: color(isDark ? 0x8D9B8B : 0x52714B), .number: color(isDark ? 0xE7CE83 : 0x805600),
                     .selector: color(isDark ? 0xA1D995 : 0x326D24), .punctuation: color(isDark ? 0xB4B8C3 : 0x505766), .entity: color(isDark ? 0xE7CE83 : 0x805600)])
    }

    private static func color(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
}
