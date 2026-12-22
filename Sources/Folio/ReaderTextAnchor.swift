import Foundation

/// Offsets use the same units as DOM Range. The context disambiguates repeated
/// phrases and lets a reader relocate the passage after small text edits.
struct ReaderTextAnchor: Codable, Equatable, Sendable {
    let offset: Int
    let prefix: String
    let suffix: String

    init?(message: Any?) {
        guard let payload = message as? [String: Any],
              let offset = payload["offset"] as? Int,
              let prefix = payload["prefix"] as? String,
              let suffix = payload["suffix"] as? String else { return nil }
        self.offset = offset
        self.prefix = prefix
        self.suffix = suffix
        guard isValid else { return nil }
    }

    var isValid: Bool {
        (0...Int(Int32.max)).contains(offset) && prefix.utf16.count <= 128 &&
            suffix.utf16.count <= 128 && !suffix.isEmpty
    }

    var arguments: [String: Any] { ["offset": offset, "prefix": prefix, "suffix": suffix] }
}

struct ReaderPosition: Codable, Equatable, Sendable {
    let chapter: String
    let anchor: ReaderTextAnchor
}

/// A selection in the stable text index, not in an EPUB's temporary HTML wrapper.
struct ReaderSelection: Equatable, Sendable {
    let source: URL
    let anchor: ReaderTextAnchor
    let quote: String

    init?(source: URL, message: Any?) {
        guard source.isFileURL, let payload = message as? [String: Any],
              let anchor = ReaderTextAnchor(message: payload["anchor"]),
              let quote = payload["quote"] as? String,
              !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              quote.utf16.count <= 2048 else { return nil }
        self.source = source
        self.anchor = anchor
        self.quote = quote
    }
}

enum ReaderAnnotationKind: String, Codable, Equatable, Sendable {
    case bookmark, highlight, note
}

struct ReaderAnnotation: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    let kind: ReaderAnnotationKind
    var position: ReaderPosition
    var quote: String
    var note: String
    var createdAt = Date()

    var isValid: Bool {
        !position.chapter.isEmpty && position.positionPathIsSafe && position.anchor.isValid &&
            quote.utf16.count <= 2048 && note.utf16.count <= 4096 &&
            (kind != .highlight || !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) &&
            (kind != .note || !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    var rangeArguments: [String: Any] { ["anchor": position.anchor.arguments, "quote": quote] }
}

private extension ReaderPosition {
    var positionPathIsSafe: Bool {
        !chapter.hasPrefix("/") && !chapter.contains("\0") &&
            !chapter.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0 == ".." || $0 == "." || $0.isEmpty })
    }
}
