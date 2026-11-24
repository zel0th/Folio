import Foundation
import FolioCore

enum MetadataParser {
    static func openLibrary(_ data: Data) throws -> [MetadataCandidate] {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any], let docs = json["docs"] as? [[String: Any]] else { throw MetadataError.invalidResponse }
        return docs.compactMap { item in
            guard let title = item["title"] as? String, !title.isEmpty else { return nil }
            var metadata = BookMetadata()
            metadata.language = ""
            metadata.title = title
            metadata.authors = item["author_name"] as? [String] ?? []
            metadata.publicationYear = string(item["first_publish_year"])
            // Search works merge editions. Do not select an arbitrary edition's publisher, ISBN or language.
            let key = string(item["key"])
            let path = key.hasPrefix("/") ? key : "/works/\(key)"
            let coverID = string(item["cover_i"])
            return MetadataCandidate(id: "openlibrary:\(key.isEmpty ? title : key)", metadata: metadata,
                coverURL: coverID.isEmpty ? nil : URL(string: "https://covers.openlibrary.org/b/id/\(coverID)-L.jpg?default=false"),
                sourceURL: URL(string: "https://openlibrary.org\(path)"), source: "Open Library")
        }
    }

    static func googleBooks(_ data: Data) throws -> [MetadataCandidate] {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any], json["error"] == nil else { throw MetadataError.invalidResponse }
        guard let items = json["items"] as? [[String: Any]] else {
            if json["totalItems"] != nil { return [] }; throw MetadataError.invalidResponse
        }
        return items.compactMap { item in
            guard let volume = item["volumeInfo"] as? [String: Any], let title = volume["title"] as? String, !title.isEmpty else { return nil }
            var metadata = BookMetadata()
            metadata.title = title; metadata.authors = volume["authors"] as? [String] ?? []
            metadata.publicationYear = year(string(volume["publishedDate"]))
            metadata.publisher = string(volume["publisher"]); metadata.language = language(string(volume["language"]))
            metadata.description = plainText(string(volume["description"]))
            metadata.subjects = volume["categories"] as? [String] ?? []
            let identifiers = volume["industryIdentifiers"] as? [[String: Any]] ?? []
            metadata.identifier = string((identifiers.first(where: {string($0["type"]) == "ISBN_13"}) ?? identifiers.first)?["identifier"])
            let images = volume["imageLinks"] as? [String: Any] ?? [:]
            let cover = string(images["thumbnail"] ?? images["smallThumbnail"])
            let id = string(item["id"])
            return MetadataCandidate(id: "google:\(id.isEmpty ? title : id)", metadata: metadata,
                coverURL: safeURL(cover), sourceURL: safeURL(string(volume["canonicalVolumeLink"] ?? volume["infoLink"])), source: "Google Books")
        }
    }

    static func bookPage(html: String, url: URL) throws -> MetadataCandidate {
        let objects = structuredObjects(html)
        // Book takes priority over generic Product and WebPage entries in @graph.
        if let object = objects.first(where: { types($0).contains("Book") }) ?? objects.first(where: { types($0).contains("Product") }) {
            if var result = candidate(object, baseURL: url) {
                supplement(&result, html: html, url: url)
                return result
            }
        }
        let tags = metaTags(html)
        let h1 = captures("(?is)<h1\\b[^>]*>(.*?)</h1\\s*>", in: html).first?.first.map(plainText) ?? ""
        let title = h1.isEmpty ? (tags["og:title"] ?? "") : h1
        let isBook = tags["og:type"]?.lowercased().contains("book") == true || url.path.contains("/book/") || url.path.contains("/books/") || tags["book:isbn"] != nil
        guard isBook, !title.isEmpty, tags["og:title"] != nil || tags["book:isbn"] != nil else { throw MetadataError.noBookMetadata }
        var metadata = BookMetadata(); metadata.title = title; metadata.language = ""
        metadata.description = plainText(tags["og:description"] ?? tags["description"] ?? "")
        metadata.identifier = tags["book:isbn"] ?? ""
        metadata.publicationYear = year(tags["book:release_date"] ?? "")
        var result = MetadataCandidate(id: url.absoluteString, metadata: metadata,
            coverURL: safeURL(tags["og:image"] ?? "", relativeTo: url), sourceURL: url, source: sourceName(url))
        supplement(&result, html: html, url: url)
        return result
    }

    static func litresSearch(html: String, baseURL: URL) -> [MetadataCandidate] {
        var results = structuredObjects(html).compactMap { candidate($0, baseURL: baseURL) }.filter {
            guard let page = $0.sourceURL, let host = page.host,
                  host == "litres.ru" || host.hasSuffix(".litres.ru") else { return false }
            return !captures("^/book/[^/]+/[^/]+-[0-9]+/?$", in: page.path).isEmpty
        }
        var seen = Set(results.compactMap {$0.sourceURL?.absoluteString})
        for match in captures("(?is)<a\\b([^>]*)>(.*?)</a\\s*>", in: html) {
            let attributes = attrs(match[0]); let href = attributes["href"] ?? ""
            guard let url = safeURL(href, relativeTo: baseURL), let host = url.host,
                  host == "litres.ru" || host.hasSuffix(".litres.ru"),
                  let bookPath = captures("^(/book/[^/]+/[^/]+-[0-9]+)/?$", in: url.path).first?.first,
                  let canonical = URL(string: "https://www.litres.ru\(bookPath)/"), !seen.contains(canonical.absoluteString)
            else { continue }
            var title = plainText(attributes["aria-label"] ?? attributes["title"] ?? match[1])
            if title.isEmpty { title = captures("(?is)<img\\b[^>]*alt\\s*=\\s*[\"']([^\"']+)", in: match[1]).first?.first ?? "" }
            guard !title.isEmpty, title.count < 300, title != "Читать", title != "Купить" else { continue }
            seen.insert(canonical.absoluteString)
            var metadata = BookMetadata(); metadata.title = title; metadata.language = ""
            let id = captures("-([0-9]+)$", in: bookPath).first?.first ?? ""
            let server = id.count >= 2 ? String(id[id.index(id.endIndex, offsetBy: -2)]) : "0"
            results.append(MetadataCandidate(id: canonical.absoluteString, metadata: metadata,
                coverURL: id.isEmpty ? nil : URL(string: "https://cv\(server).litres.ru/pub/c/cover_415/\(id).jpg"),
                sourceURL: canonical, source: "Литрес"))
            if results.count >= 20 { break }
        }
        return results
    }

    private static func supplement(_ result: inout MetadataCandidate, html: String, url: URL) {
        let tags = metaTags(html)
        if result.coverURL == nil { result.coverURL = safeURL(tags["og:image"] ?? "", relativeTo: url) }
        if result.metadata.description.isEmpty { result.metadata.description = plainText(tags["og:description"] ?? tags["description"] ?? "") }
        // Only explicit author markup, never infer authors from translators or product recommendations.
        if result.metadata.authors.isEmpty {
            let authors = captures("(?is)<[^>]+itemprop\\s*=\\s*[\"']author[\"'][^>]*>(.*?)</(?:a|span|div)\\s*>", in: html).compactMap { $0.first.map(plainText) }.filter { !$0.isEmpty }
            result.metadata.authors = Array(NSOrderedSet(array: authors)) as? [String] ?? []
        }
    }

    private static func candidate(_ object: [String: Any], baseURL: URL) -> MetadataCandidate? {
        let objectTypes = types(object)
        guard objectTypes.contains("Book") || objectTypes.contains("Product") else { return nil }
        let title = plainText(string(object["name"] ?? object["headline"]))
        guard !title.isEmpty else { return nil }
        var metadata = BookMetadata(); metadata.title = title
        metadata.authors = names(object["author"])
        metadata.publisher = names(object["publisher"]).joined(separator: ", ")
        metadata.publicationYear = year(string(object["datePublished"]))
        metadata.language = language(string(object["inLanguage"]))
        metadata.identifier = string(object["isbn"])
        metadata.description = plainText(string(object["description"]))
        if let genres = object["genre"] as? [String] { metadata.subjects = genres }
        else if let genre = object["genre"] as? String { metadata.subjects = [genre] }
        // A named BookSeries is explicit literary structure; generic collections and product lines are not.
        if let series = object["isPartOf"] as? [String: Any], types(series).contains("BookSeries") {
            metadata.series = plainText(string(series["name"]))
            metadata.seriesIndex = string(object["position"])
        }
        let image = object["image"]
        let imageString: String
        if let list = image as? [Any] { imageString = imageURLString(list.first) } else { imageString = imageURLString(image) }
        let pageURL = safeURL(string(object["url"] ?? object["@id"]), relativeTo: baseURL) ?? baseURL
        return MetadataCandidate(id: pageURL.absoluteString, metadata: metadata, coverURL: safeURL(imageString, relativeTo: baseURL), sourceURL: pageURL, source: sourceName(baseURL))
    }

    private static func structuredObjects(_ html: String) -> [[String: Any]] {
        var result: [[String: Any]] = []
        for match in captures("(?is)<script\\b([^>]*)>(.*?)</script\\s*>", in: html) {
            guard attrs(match[0])["type"]?.lowercased() == "application/ld+json",
                  let data = match[1].data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data)
            else { continue }
            walk(json, depth: 0, into: &result)
        }
        return result
    }

    private static func walk(_ value: Any, depth: Int, into result: inout [[String: Any]]) {
        guard depth <= 12, result.count < 500 else { return }
        if let object = value as? [String: Any] {
            result.append(object)
            for key in ["@graph", "mainEntity", "itemListElement", "item", "hasPart"] {
                if let child = object[key] { walk(child, depth: depth + 1, into: &result) }
            }
        } else if let array = value as? [Any] { for child in array.prefix(100) { walk(child, depth: depth + 1, into: &result) } }
    }

    private static func imageURLString(_ value: Any?) -> String {
        if let dict = value as? [String: Any] { return string(dict["url"] ?? dict["contentUrl"]) }; return string(value)
    }
    private static func types(_ object: [String: Any]) -> [String] {
        let values = object["@type"] as? [String] ?? [string(object["@type"])]
        return values.map { $0.components(separatedBy: "/").last ?? $0 }
    }
    private static func names(_ value: Any?) -> [String] {
        if let array = value as? [Any] { return array.flatMap { names($0) } }
        if let dictionary = value as? [String: Any] { return names(dictionary["name"]) }
        if let text = value as? String, !text.isEmpty { return [plainText(text)] }; return []
    }
    private static func metaTags(_ html: String) -> [String: String] {
        var result: [String: String] = [:]
        for tag in captures("(?is)<meta\\b([^>]*)>", in: html) {
            let properties = attrs(tag[0]); if let key = properties["property"] ?? properties["name"], let value = properties["content"] { result[key.lowercased()] = entities(value) }
        }
        return result
    }
    private static func attrs(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for match in captures("([A-Za-z_:][-A-Za-z0-9_:.]*)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s\"'=<>`]+))", in: text) {
            result[match[0].lowercased()] = entities(match.dropFirst().first(where: {!$0.isEmpty}) ?? "")
        }
        return result
    }
    static func captures(_ pattern: String, in text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let source = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: source.length)).map { match in
            (1..<match.numberOfRanges).map { index in let range = match.range(at: index); return range.location == NSNotFound ? "" : source.substring(with: range) }
        }
    }
    static func plainText(_ value: String) -> String {
        let text = value.replacingOccurrences(of: "(?is)<(?:script|style)\\b[^>]*>.*?</(?:script|style)\\s*>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?i)<(?:br\\b[^>]*|/p|/div)>", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return entities(text).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func entities(_ value: String) -> String {
        var result = value
        let replacements = ["&quot;":"\"", "&#34;":"\"", "&#39;":"'", "&apos;":"'", "&lt;":"<", "&gt;":">", "&nbsp;":" ", "&ndash;":"–", "&mdash;":"—", "&laquo;":"«", "&raquo;":"»"]
        for (entity, literal) in replacements { result = result.replacingOccurrences(of: entity, with: literal) }
        if let regex = try? NSRegularExpression(pattern: "&#(x[0-9a-fA-F]+|[0-9]+);") {
            for match in regex.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed() {
                guard let range = Range(match.range(at: 1), in: result), let whole = Range(match.range, in: result) else { continue }
                let encoded = String(result[range]); let number = encoded.hasPrefix("x") ? UInt32(encoded.dropFirst(), radix:16) : UInt32(encoded)
                if let number, let scalar = UnicodeScalar(number) { result.replaceSubrange(whole, with: String(scalar)) }
            }
        }
        return result.replacingOccurrences(of: "&amp;", with: "&")
    }
    private static func string(_ value: Any?) -> String {
        if let string = value as? String { return string }; if let number = value as? NSNumber { return number.stringValue }; return ""
    }
    private static func year(_ value: String) -> String { captures("(?<![0-9])([12][0-9]{3})(?![0-9])", in: value).first?.first ?? "" }
    private static func language(_ value: String) -> String {
        ["rus":"ru", "eng":"en", "fre":"fr", "fra":"fr", "ger":"de", "deu":"de", "spa":"es"][value.lowercased()] ?? value
    }
    private static func safeURL(_ text: String, relativeTo base: URL? = nil) -> URL? {
        guard !text.isEmpty, let url = URL(string: entities(text), relativeTo: base)?.absoluteURL else { return nil }; return try? MetadataService.publicURL(url)
    }
    private static func sourceName(_ url: URL) -> String {
        guard let host = url.host else { return "Веб-страница" }; return host == "litres.ru" || host.hasSuffix(".litres.ru") ? "Литрес" : host
    }
}
