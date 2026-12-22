import Foundation

public struct BookMetadata: Codable, Equatable, Sendable {
    public var title: String
    public var authors: [String]
    public var series: String
    public var seriesIndex: String
    public var publicationYear: String
    public var language: String
    public var publisher: String
    public var identifier: String
    public var description: String
    public var subjects: [String]

    public init(title: String = "", authors: [String] = [], series: String = "", seriesIndex: String = "", publicationYear: String = "", language: String = "ru", publisher: String = "", identifier: String = "", description: String = "", subjects: [String] = []) {
        self.title = title; self.authors = authors; self.series = series; self.seriesIndex = seriesIndex
        self.publicationYear = publicationYear; self.language = language; self.publisher = publisher
        self.identifier = identifier; self.description = description; self.subjects = subjects
    }
}

/// Explicit field selection for batch editing. The normal book editor keeps
/// the full update behavior, while a batch only rewrites opted-in XML fields.
public enum BookMetadataField: Sendable, Hashable {
    case title, authors, series, publicationYear, language, publisher, identifier, description, subjects
}

public struct EPUBResource: Identifiable, Hashable, Sendable {
    public let id: String
    public let mediaType: String
    public var name: String { (id as NSString).lastPathComponent }
    public var isEditable: Bool { ["application/xhtml+xml", "text/html", "text/css", "application/x-dtbncx+xml", "image/svg+xml", "application/javascript", "text/javascript", "application/ecmascript", "text/ecmascript"].contains(mediaType) }
    public init(id: String, mediaType: String) { self.id = id; self.mediaType = mediaType }
}

public enum EPUBError: LocalizedError {
    case invalid(String)
    public var errorDescription: String? { if case .invalid(let text) = self { return text }; return nil }
}

public enum BookNaming {
    public static func filename(for metadata: BookMetadata) -> String {
        let author = clean(metadata.authors.joined(separator: ", "), fallback: "Неизвестный автор")
        let title = clean(metadata.title, fallback: "Без названия")
        let series = clean(metadata.series, fallback: "")
        var parts = [author]
        if !series.isEmpty {
            let year = String(metadata.publicationYear.prefix(4))
            if year.count == 4 && year.allSatisfy(\.isNumber) { parts.insert(year, at: 0) }
            parts.append(series)
        }
        parts.append(title)
        var base = parts.joined(separator: "_")
        // APFS/HFS+ names are limited in bytes; leave room for collision suffixes.
        while base.utf8.count > 220 { base.removeLast() }
        return base + ".epub"
    }

    private static func clean(_ value: String, fallback: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:?*\"<>|_").union(.controlCharacters)
        let result = value.components(separatedBy: forbidden).joined(separator: " ")
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return result.isEmpty ? fallback : result.precomposedStringWithCanonicalMapping
    }
}

