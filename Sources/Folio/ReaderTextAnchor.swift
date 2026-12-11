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
