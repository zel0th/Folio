import CryptoKit
import Foundation

/// Editors of the same file share a destination, so an open reader follows a
/// confirmed rename made in a different tab. Each reader keeps its own cursor.
@MainActor
final class ReadingPositionFile {
    private static let files = NSMapTable<NSString, ReadingPositionFile>.strongToWeakObjects()
    private static let writer = DispatchQueue(label: "com.zel0th.Folio.reading-positions", qos: .utility)
    private var url: URL
    private(set) var latest: ReaderPosition?

    private static func location(for book: URL, fingerprint: String) -> URL {
        let support = ProcessInfo.processInfo.environment["FOLIO_DATA_DIRECTORY"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        } ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // Names, titles and OPF identifiers can all coincide across editions.
        let key = canonicalBookPath(book) + "\0" + fingerprint
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return support.appendingPathComponent("Folio/ReadingPositions/v1", isDirectory: true)
            .appendingPathComponent(digest + ".plist")
    }

    static func open(_ book: URL, fingerprint: String) -> ReadingPositionFile {
        let url = location(for: book, fingerprint: fingerprint)
        if let existing = files.object(forKey: url.path as NSString) { return existing }
        let file = ReadingPositionFile(url: url)
        files.setObject(file, forKey: url.path as NSString)
        return file
    }

    private init(url: URL) {
        self.url = url
        latest = Self.writer.sync {
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 32_768,
                  let data = try? Data(contentsOf: url),
                  let position = try? PropertyListDecoder().decode(ReaderPosition.self, from: data),
                  position.anchor.isValid else { return nil }
            return position
        }
    }

    func record(_ position: ReaderPosition) {
        guard latest != position else { return }
        latest = position
        let destination = url
        Self.writer.async { Self.write(position, to: destination) }
    }

    /// Called only after Folio has successfully saved/moved this exact EPUB.
    /// Never infer transfers by scanning for a matching title or identifier.
    func move(to book: URL, fingerprint: String) {
        let destination = Self.location(for: book, fingerprint: fingerprint)
        guard destination != url else { return }
        let old = url
        Self.files.removeObject(forKey: old.path as NSString)
        url = destination
        Self.files.setObject(self, forKey: destination.path as NSString)
        guard let position = latest else { return }
        Self.writer.sync {
            if Self.write(position, to: destination) { try? FileManager.default.removeItem(at: old) }
        }
    }

    static func flush() { writer.sync {} }

    @discardableResult
    private nonisolated static func write(_ position: ReaderPosition, to file: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try PropertyListEncoder().encode(position).write(to: file, options: .atomic)
            return true
        } catch {
            NSLog("Folio could not save the local reading position (%ld).", (error as NSError).code)
            return false
        }
    }
}
