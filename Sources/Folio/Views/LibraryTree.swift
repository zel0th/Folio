import Foundation

/// The sidebar lists a collaboration under every credited author; the main list
/// uses the first author so each EPUB file appears only once.
struct LibraryAuthorNode: Identifiable {
    let author: String
    let books: [BookItem]
    let cycles: [LibraryCycleNode]
    let standalone: [BookItem]
    var id: String { author }

    init(author: String, books: [BookItem]) {
        self.author = author
        self.books = books
        cycles = LibraryTree.cycles(books)
        standalone = books.filter { $0.metadata.series.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted(by: LibraryTree.bookOrder)
    }
}

struct LibraryCycleNode: Identifiable {
    let name: String
    let books: [BookItem]
    var id: String { name }
}

enum LibraryTree {
    static func authors(_ books: [BookItem], includeCoauthors: Bool) -> [LibraryAuthorNode] {
        var groups: [String: [BookItem]] = [:]
        for book in books {
            let names = book.metadata.authors.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            let keys = names.isEmpty ? [""] : includeCoauthors ? Array(Set(names)) : [names[0]]
            for name in keys { groups[name, default: []].append(book) }
        }
        return groups.map { LibraryAuthorNode(author: $0.key, books: $0.value) }
            .sorted { lhs, rhs in
                if lhs.author.isEmpty != rhs.author.isEmpty { return !lhs.author.isEmpty }
                return lhs.author.localizedStandardCompare(rhs.author) == .orderedAscending
            }
    }
    static func cycles(_ books: [BookItem]) -> [LibraryCycleNode] {
        let groups = Dictionary(grouping: books.filter { !$0.metadata.series.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }, by: { $0.metadata.series })
        return groups.map { LibraryCycleNode(name: $0.key, books: $0.value.sorted(by: bookOrder)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    static func bookOrder(_ lhs: BookItem, _ rhs: BookItem) -> Bool {
        let a = lhs.metadata.seriesIndex.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = rhs.metadata.seriesIndex.trimmingCharacters(in: .whitespacesAndNewlines)
        if !a.isEmpty && !b.isEmpty && a != b {
            if let x = Double(a.replacingOccurrences(of: ",", with: ".")), let y = Double(b.replacingOccurrences(of: ",", with: ".")), x != y { return x < y }
            return a.localizedStandardCompare(b) == .orderedAscending
        }
        if a.isEmpty != b.isEmpty { return !a.isEmpty }
        return lhs.metadata.title.localizedStandardCompare(rhs.metadata.title) == .orderedAscending
    }
}
