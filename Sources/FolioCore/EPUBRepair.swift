import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Conservative, byte-local corrections. A report location is not an edit instruction:
/// ambiguous markup, mixed block/inline content, foreign namespaces and unknown targets
/// deliberately fall back to the existing manual editor.
public enum EPUBRepair {
    public struct Candidate: Sendable {
        public let path: String
        public let before: String
        public let after: String
        public let archive: Data
        public let code: String
    }

    private static let xhtml = "http://www.w3.org/1999/xhtml"
    private static let inline = Set(["a", "abbr", "b", "bdi", "bdo", "br", "cite", "code", "dfn", "em", "i", "kbd", "mark", "q", "s", "samp", "small", "span", "strong", "sub", "sup", "time", "u", "var", "wbr"])
    private final class Node {
        let localName: String
        let name: String
        let uri: String
        let attributes: [String:String]
        var children: [Node] = []
        var hasText = false
        init(localName: String, name: String, uri: String, attributes: [String:String]) {
            self.localName = localName; self.name = name; self.uri = uri; self.attributes = attributes
        }
        var containsText: Bool { hasText || children.contains(where: \.containsText) }
        func attr(_ name: String) -> String? { attributes[name] }
    }
    private final class ParseDelegate: NSObject, XMLParserDelegate {
        var root: Node?
        var stack: [Node] = []
        var count = 0
        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String : String] = [:]) {
            count += 1
            // Bound recursion and number of elements independently of byte limit.
            guard count <= 100_000, stack.count < 128 else { parser.abortParsing(); return }
            let node = Node(localName: elementName, name: qName ?? elementName, uri: namespaceURI ?? "", attributes: attributeDict)
            if let parent = stack.last { parent.children.append(node) } else { root = node }
            stack.append(node)
        }
        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            if !stack.isEmpty { stack.removeLast() }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { stack.last?.hasText = true }
        }
    }

    private static func xml(_ data: Data) -> Node? {
        guard let source = String(data: data, encoding: .utf8), Data(source.utf8) == data,
              !source.contains("\u{0}"),
              !source.contains("<!ENTITY"), !source.contains("<![CDATA["), !source.contains("<!--"),
              source.range(of: #"<!DOCTYPE\s+html\s*>"#, options: [.regularExpression, .caseInsensitive]) != nil || !source.contains("<!DOCTYPE"),
              source.range(of: #"encoding\s*=\s*["'](?!utf-8["'])"#, options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        let parser = XMLParser(data: data)
        let delegate = ParseDelegate()
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse(), parser.parserError == nil, delegate.stack.isEmpty,
              let root = delegate.root, root.uri == xhtml else { return nil }
        // xml:base / HTML base changes the resolution of relative links; this
        // narrow repair never assumes such references address the current file.
        guard !nodeList(root, nil).contains(where: { $0.attr("xml:base") != nil || $0.localName == "base" }) else { return nil }
        return root
    }

    private static func matches(_ pattern: String, _ source: String) -> [NSTextCheckingResult] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return [] }
        return re.matches(in: source, range: NSRange(location: 0, length: (source as NSString).length))
    }
    private static func nodeList(_ root: Node, _ name: String?) -> [Node] {
        var result: [Node] = []
        func visit(_ node: Node) {
            if name == nil || node.localName == name { result.append(node) }
            node.children.forEach(visit)
        }
        visit(root)
        return result
    }
    private static func rangeForLine(_ line: Int, in source: NSString) -> NSRange? {
        guard line > 0 else { return nil }
        var offset = 0
        for index in 1...line {
            guard offset < source.length else { return nil }
            let range = source.lineRange(for: NSRange(location: offset, length: 0))
            if index == line { return range }
            offset = NSMaxRange(range)
        }
        return nil
    }
    private static func onlyInline(_ node: Node) -> Bool {
        node.uri == xhtml && inline.contains(node.localName) && node.children.allSatisfy(onlyInline)
    }
    private static func localTarget(_ href: String, source: String) -> (String,String)? {
        let parts = href.split(separator: "#", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[1].isEmpty,
              !href.contains("?"), !href.contains("&"), !href.contains(":"),
              let fragment = String(parts[1]).removingPercentEncoding,
              let file = String(parts[0]).removingPercentEncoding,
              !file.hasPrefix("/"), !file.contains("\\"),
              !file.contains(":"), !file.contains("#"),
              !fragment.contains("\u{0}") else { return nil }
        if file.isEmpty { return (source, fragment) }
        var components = source.split(separator: "/").dropLast().map(String.init)
        for part in file.split(separator: "/", omittingEmptySubsequences: false) {
            if part == ".." {
                guard !components.isEmpty else { return nil }
                components.removeLast()
            } else if part == "." { continue }
            else {
                guard !part.isEmpty else { return nil }
                components.append(String(part))
            }
        }
        return (components.joined(separator: "/"), fragment)
    }

    public static func candidate(in archiveData: Data, code: String, path: String, line: Int) throws -> Candidate? {
        guard ["RSC-005", "RSC-012"].contains(code) else { return nil }
        let zip = try ZIPArchive(data: archiveData, archiveLimit: 64 * 1024 * 1024, expandedLimit: 128 * 1024 * 1024, cancellable: true)
        // Do not touch signed or encrypted/obfuscated publications, including
        // packages whose signature/rights constraints we cannot independently verify.
        let protectedMetadata = Set(["meta-inf/signatures.xml", "meta-inf/encryption.xml", "meta-inf/rights.xml"])
        guard !zip.entries.keys.contains(where: { protectedMetadata.contains($0.lowercased()) }),
              let original = zip.entries[path], original.count <= 4 * 1024 * 1024,
              let source = String(data: original, encoding: .utf8), let doc = xml(original),
              let lineRange = rangeForLine(line, in: source as NSString) else { return nil }
        let ns = source as NSString
        let range: NSRange
        let replacement: String
        if code == "RSC-005" {
            // No nested quotations or mixed direct blocks: those require editorial judgment.
            let nodes = nodeList(doc, "blockquote")
            let tags = matches(#"<blockquote(?:\s[^<>]*)?>(.*?)</blockquote\s*>"#, source)
            guard tags.count == nodes.count else { return nil }
            let choices = zipPairs(tags, nodes).filter { tag, node in
                NSIntersectionRange(tag.range, lineRange).length > 0 &&
                node.uri == xhtml && node.name == "blockquote" &&
                node.children.allSatisfy(onlyInline) && node.containsText &&
                !ns.substring(with: tag.range(at: 1)).contains("<blockquote")
            }
            guard choices.count == 1, let match = choices.first?.0 else { return nil }
            range = match.range(at: 1)
            replacement = "<p>" + ns.substring(with: range) + "</p>"
        } else {
            // A missing fragment is only equivalent when a unique existing legacy
            // anchor name identifies the very same element with a valid current id.
            // Other near matches (case, spelling, guessed headings) are manual.
            let tags = matches(#"<a(?=\s)[^<>]*?\shref\s*=\s*(["'])([^"'<>]*)\1[^<>]*>"#, source)
            let links = nodeList(doc, "a").filter { $0.attr("href") != nil }
            guard tags.count == links.count else { return nil }
            var candidates: [(NSRange,String)] = []
            for (tag, link) in zipPairs(tags, links) where NSIntersectionRange(tag.range, lineRange).length > 0 {
                let r = tag.range(at: 2), href = ns.substring(with: r)
                guard link.name == "a", link.uri == xhtml, link.attr("href") == href,
                      let (target, fragment) = localTarget(href, source: path),
                      let targetBytes = zip.entries[target], targetBytes.count <= 4 * 1024 * 1024,
                      let targetDoc = xml(targetBytes) else { continue }
                let elements = nodeList(targetDoc, nil)
                guard !elements.contains(where: { $0.attr("id") == fragment || $0.attr("xml:id") == fragment }) else { continue }
                let legacy = elements.filter { $0.attr("name") == fragment && $0.localName == "a" && $0.uri == xhtml }
                guard legacy.count == 1, let id = legacy[0].attr("id"),
                      id.range(of: #"^[A-Za-z_][A-Za-z0-9_.:-]*$"#, options: .regularExpression) != nil,
                      elements.filter({ $0.attr("id") == id || $0.attr("xml:id") == id }).count == 1,
                      let hash = href.firstIndex(of: "#") else { continue }
                candidates.append((r, String(href[...hash]) + id))
            }
            guard candidates.count == 1 else { return nil }
            (range, replacement) = candidates[0]
        }
        guard range.length <= 8_192, replacement.utf16.count <= 8_192 else { return nil }
        let updated = ns.replacingCharacters(in: range, with: replacement)
        let data = Data(updated.utf8)
        guard data != original, xml(data) != nil else { return nil }
        let repaired = try ZIPArchive.replacingMember(in: archiveData, path: path, with: data)
        return Candidate(path: path, before: ns.substring(with: range), after: replacement, archive: repaired, code: code)
    }

    // Avoid shadowing stdlib zip with a ZIPArchive variable.
    private static func zipPairs<A,B>(_ a: [A], _ b: [B]) -> [(A,B)] { Array(Swift.zip(a,b)) }
}
