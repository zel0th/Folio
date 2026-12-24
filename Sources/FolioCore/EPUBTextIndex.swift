import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

public struct EPUBTextChapter: Codable, Equatable, Sendable {
    public let path: String
    public let text: String
}

public struct EPUBTextIndex: Codable, Equatable, Sendable {
    // At most one EPUB is expanded per search, with tighter limits than editing.
    public static let maximumArchiveBytes = 64 * 1024 * 1024
    public static let maximumExpandedBytes = 128 * 1024 * 1024
    public static let maximumChapterSourceBytes = 4 * 1024 * 1024
    public static let maximumChapterTextBytes = 2 * 1024 * 1024
    public static let maximumTextBytes = 8 * 1024 * 1024

    public let chapters: [EPUBTextChapter]
    public let skippedChapters: Int
}

/// Streaming XML text extraction for well-formed XHTML. Scripts, styles and
/// metadata are excluded; no WebKit, external entities or network requests.
/// A malformed/nontext/oversized chapter has no partial cached content.
final class EPUBTextExtractor: NSObject, XMLParserDelegate {
    private static let concealed: Set<String> = ["script", "style", "head", "template", "noscript", "svg", "math"]
    private static let blocks: Set<String> = ["address", "article", "aside", "blockquote", "br", "caption", "dd", "div", "dl", "dt", "figure", "figcaption", "footer", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "li", "main", "nav", "ol", "p", "pre", "section", "table", "tbody", "td", "th", "tr", "ul"]
    private var stack: [Bool] = []
    private var bodyDepth: Int?
    private var sawBody = false
    private var concealedDepth: Int?
    private var text = ""
    private var bytes = 0
    private var spacePending = false
    private var failed = false
    private let limit: Int

    private init(limit: Int) { self.limit = limit }

    static func extract(_ data: Data, limit: Int) -> String? {
        guard limit > 0 else { return nil }
        // Reject custom entities before parsing, including common UTF-16/32
        // representations. External entities are also explicitly disabled.
        let scan = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\0", with: "")
        guard scan.range(of: "<!ENTITY", options: .caseInsensitive) == nil else { return nil }
        let delegate = EPUBTextExtractor(limit: limit)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = delegate
        guard parser.parse(), !delegate.failed, delegate.sawBody, delegate.stack.isEmpty else { return nil }
        return delegate.text
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if Task.isCancelled || stack.count >= 256 { fail(parser); return }
        let name = elementName.lowercased()
        let hidden = Self.concealed.contains(name) || attributeDict.keys.contains(where: { $0.lowercased() == "hidden" }) ||
            attributeDict["aria-hidden"]?.lowercased() == "true"
        stack.append(hidden)
        if name == "body", bodyDepth == nil { bodyDepth = stack.count; sawBody = true }
        if hidden, concealedDepth == nil { concealedDepth = stack.count }
        if bodyDepth != nil, concealedDepth == nil, Self.blocks.contains(name) { spacePending = true }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        guard !stack.isEmpty else { fail(parser); return }
        if bodyDepth != nil, concealedDepth == nil, Self.blocks.contains(elementName.lowercased()) { spacePending = true }
        if concealedDepth == stack.count { concealedDepth = nil }
        if bodyDepth == stack.count { bodyDepth = nil }
        stack.removeLast()
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard bodyDepth != nil, concealedDepth == nil else { return }
        if Task.isCancelled { fail(parser); return }
        // Normalize whitespace across inline elements without inserting spaces
        // into words split by markup. Count incrementally to avoid O(n²).
        for scalar in string.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { spacePending = true; continue }
            let value = scalar.value
            let count = value < 0x80 ? 1 : (value < 0x800 ? 2 : (value < 0x10000 ? 3 : 4))
            let addSpace = spacePending && !text.isEmpty
            guard bytes + count + (addSpace ? 1 : 0) <= limit else { fail(parser); return }
            if addSpace { text.append(" "); bytes += 1 }
            text.unicodeScalars.append(scalar)
            bytes += count
            spacePending = false
        }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        guard let value = String(data: CDATABlock, encoding: .utf8) else { fail(parser); return }
        self.parser(parser, foundCharacters: value)
    }

    func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? {
        fail(parser)
        return nil
    }

    private func fail(_ parser: XMLParser) { failed = true; parser.abortParsing() }
}
