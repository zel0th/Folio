import Foundation
import FolioCore

enum BatchMetadataField: String, CaseIterable, Identifiable, Sendable {
    case authors, series, publicationYear, publisher, language, subjects
    var id: String { rawValue }
    var title: String {
        switch self {
        case .authors: return "Авторы"
        case .series: return "Цикл"
        case .publicationYear: return "Год"
        case .publisher: return "Издательство"
        case .language: return "Язык"
        case .subjects: return "Жанры"
        }
    }
    var coreField: BookMetadataField {
        switch self {
        case .authors: return .authors
        case .series: return .series
        case .publicationYear: return .publicationYear
        case .publisher: return .publisher
        case .language: return .language
        case .subjects: return .subjects
        }
    }
    func value(_ metadata: BookMetadata) -> String {
        switch self {
        case .authors: return metadata.authors.joined(separator: "; ")
        case .series: return metadata.series
        case .publicationYear: return metadata.publicationYear
        case .publisher: return metadata.publisher
        case .language: return metadata.language
        case .subjects: return metadata.subjects.joined(separator: "; ")
        }
    }
    func set(_ value: String, in metadata: inout BookMetadata) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let list = trimmed.split(separator: ";").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        switch self {
        case .authors: metadata.authors = list
        case .series:
            if metadata.series != trimmed { metadata.seriesIndex = "" }
            metadata.series = trimmed
        case .publicationYear:
            guard trimmed.isEmpty || (trimmed.count == 4 && trimmed.allSatisfy(\.isNumber)) else {
                throw FolioError.message(L("Год должен содержать четыре цифры или оставаться пустым."))
            }
            metadata.publicationYear = trimmed
        case .publisher: metadata.publisher = trimmed
        case .language: metadata.language = trimmed
        case .subjects: metadata.subjects = list
        }
    }
}

struct BatchMetadataPlan: Sendable {
    struct Item: Identifiable, Sendable {
        var id: URL { source }
        let source: URL
        let target: URL
        let before: BookMetadata
        let after: BookMetadata
        let fingerprint: String
    }
    let fields: [BatchMetadataField]
    let items: [Item]
}

struct DuplicateGroup: Identifiable, Sendable {
    enum Kind: String, Sendable, Equatable { case exact, probable }
    let kind: Kind
    let books: [BookItem]
    var id: String { kind.rawValue + "\u{1f}" + books.map { $0.id.path }.joined(separator: "\u{1f}") }
}

enum LibraryMaintenance {
    static func destinationKey(_ url: URL) -> String {
        canonicalBookPath(url).precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func requireRegularEPUB(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard url.pathExtension.lowercased() == "epub", values.isRegularFile == true, values.isSymbolicLink != true else {
            throw FolioError.message(LFormat("Недоступный файл EPUB: %@", url.lastPathComponent))
        }
    }

    static func preview(_ books: [BookItem], changes: [BatchMetadataField: String]) throws -> BatchMetadataPlan {
        let files = books.sorted { $0.id.path < $1.id.path }
        let fields = BatchMetadataField.allCases.filter { changes[$0] != nil }
        var items: [BatchMetadataPlan.Item] = []
        for book in files {
            try requireRegularEPUB(book.id)
            let fingerprint = try BookEditor.fingerprint(book.id)
            let document = try EPUBDocument(url: book.id)
            let actual = document.metadata
            guard actual == book.metadata, try BookEditor.fingerprint(book.id) == fingerprint else {
                throw FolioError.message(LFormat("Файл изменился после обновления библиотеки: %@", book.id.lastPathComponent))
            }
            var after = actual
            for field in fields { if let value = changes[field] { try field.set(value, in: &after) } }
            guard after != actual else { continue }
            // The independent EPUB writer may normalize required fields.
            // Show the actual values that would be serialized and reject
            // any change to a field not explicitly selected.
            try document.updateMetadata(after, fields: Set(fields.map(\.coreField)))
            after = document.metadata
            var untouched = actual
            for field in fields {
                switch field {
                case .authors: untouched.authors = after.authors
                case .series: untouched.series = after.series; untouched.seriesIndex = after.seriesIndex
                case .publicationYear: untouched.publicationYear = after.publicationYear
                case .publisher: untouched.publisher = after.publisher
                case .language: untouched.language = after.language
                case .subjects: untouched.subjects = after.subjects
                }
            }
            guard untouched == after else {
                throw FolioError.message(LFormat("Не выбранные поля книги изменились бы при сохранении: %@", book.id.lastPathComponent))
            }
            guard after != actual else { continue }
            let target = book.id.deletingLastPathComponent().appendingPathComponent(BookNaming.filename(for: after))
            items.append(BatchMetadataPlan.Item(source: book.id, target: target, before: actual, after: after, fingerprint: fingerprint))
        }
        var destinations = Set<String>()
        for item in items {
            guard destinations.insert(destinationKey(item.target)).inserted else {
                throw FolioError.message(LFormat("Имя уже занято: %@. Измените метаданные; другая книга не будет перезаписана.", item.target.lastPathComponent))
            }
            if !sameBookURL(item.target, item.source) {
                let siblingKeys = try FileManager.default.contentsOfDirectory(at: item.target.deletingLastPathComponent(),
                    includingPropertiesForKeys: nil).map(destinationKey)
                guard !siblingKeys.contains(destinationKey(item.target)) else {
                    throw FolioError.message(LFormat("Имя уже занято: %@. Измените метаданные; другая книга не будет перезаписана.", item.target.lastPathComponent))
                }
            }
        }
        return BatchMetadataPlan(fields: fields, items: items)
    }

    /// Every item is revalidated after preview. Existing files are never replaced
    /// by a different book; the original edition has a verified backup.
    static func verify(_ item: BatchMetadataPlan.Item) throws {
        try requireRegularEPUB(item.source)
        guard try BookEditor.fingerprint(item.source) == item.fingerprint else {
            throw FolioError.message(LFormat("Файл изменился после обновления библиотеки: %@", item.source.lastPathComponent))
        }
        if !sameBookURL(item.target, item.source) {
            let siblings = try FileManager.default.contentsOfDirectory(at: item.target.deletingLastPathComponent(),
                includingPropertiesForKeys: nil)
            guard !siblings.map(destinationKey).contains(destinationKey(item.target)) else {
                throw FolioError.message(LFormat("Имя уже занято: %@. Измените метаданные; другая книга не будет перезаписана.", item.target.lastPathComponent))
            }
        }
    }

    static func duplicateGroups(_ books: [BookItem]) throws -> [DuplicateGroup] {
        let active = books.sorted { $0.id.path < $1.id.path }
        for book in active {
            try Task.checkCancellation()
            try requireRegularEPUB(book.id)
            guard Int64(try book.id.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? -1) == book.fileSize else {
                throw FolioError.message(LFormat("Файл изменился после обновления библиотеки: %@", book.id.lastPathComponent))
            }
        }
        var result: [DuplicateGroup] = []
        // Only size collisions need a streaming full SHA-256; equal titles
        // alone are not treated as byte-identical files.
        for sameSize in Dictionary(grouping: active, by: \.fileSize).values where sameSize.count > 1 {
            try Task.checkCancellation()
            var byDigest: [String: [BookItem]] = [:]
            for book in sameSize {
                try Task.checkCancellation()
                try requireRegularEPUB(book.id)
                let before = try book.id.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                let digest = try BookEditor.fingerprint(book.id)
                let after = try book.id.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                guard before.fileSize == after.fileSize, before.contentModificationDate == after.contentModificationDate,
                      Int64(after.fileSize ?? -1) == book.fileSize else {
                    throw FolioError.message(LFormat("Файл изменился после обновления библиотеки: %@", book.id.lastPathComponent))
                }
                byDigest[digest, default: []].append(book)
            }
            result += byDigest.values.filter { $0.count > 1 }.map { DuplicateGroup(kind: .exact, books: $0) }
        }

        let normalized: (String) -> String = { value in
            value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        }
        let metadataGroups = Dictionary(grouping: active) { book in
            let title = normalized(book.metadata.title)
            let authors = book.metadata.authors.map(normalized).filter { !$0.isEmpty }.sorted()
            guard !title.isEmpty, !authors.isEmpty else { return "" }
            return ([title] + authors).joined(separator: "\u{1f}")
        }
        for (key, group) in metadataGroups where !key.isEmpty && group.count > 1 {
            let ids = Set(group.map(\.id))
            let alreadyExact = result.contains { $0.kind == .exact && ids.isSubset(of: Set($0.books.map(\.id))) }
            if !alreadyExact { result.append(DuplicateGroup(kind: .probable, books: group)) }
        }
        return result.sorted {
            if $0.kind != $1.kind { return $0.kind == .exact }
            return $0.id < $1.id
        }
    }
}
