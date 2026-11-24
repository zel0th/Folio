import Foundation
#if !FOLIO_STANDALONE_TESTS
@testable import FolioCore
#endif

private struct ZIPRegressionError: Error { var message: String }

func runZIPRegressions() throws {
    func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw ZIPRegressionError(message: message) }
    }
    func rejected(_ message: String, _ action: () throws -> Void) throws {
        do { try action() } catch { return }
        throw ZIPRegressionError(message: message)
    }
    let mime = Data("application/epub+zip".utf8)
    let entries: [String: Data] = ["mimetype": mime, "OEBPS/Глава.xhtml": Data(String(repeating: "<p>Привет</p>", count: 800).utf8), "empty.css": Data()]
    let packed = try ZIPArchive(entries: entries).encoded()
    let unpacked = try ZIPArchive(data: packed)
    try check(unpacked.entries == entries, "ZIP roundtrip changed entries")
    // Independently produced by Python's standard zipfile module, with stored and deflated members.
    let externalFixture = Data(base64Encoded: "UEsDBBQAAAAAAAAAIShvYassFAAAABQAAAAIAAAAbWltZXR5cGVhcHBsaWNhdGlvbi9lcHViK3ppcFBLAwQUAAAACAAAACEoZS3FyC0AAACkAAAAEwAAAE9FQlBTL2NoYXB0ZXIueGh0bWyzKbDzSM3JyVdIK8rPVcjMS0ktSAUSeSUKAZUlGfl5ClGeAXo2+gV2NgOnEABQSwECFAMUAAAAAAAAACEob2GrLBQAAAAUAAAACAAAAAAAAAAAAAAAgAEAAAAAbWltZXR5cGVQSwECFAMUAAAACAAAACEoZS3FyC0AAACkAAAAEwAAAAAAAAAAAAAAgAE6AAAAT0VCUFMvY2hhcHRlci54aHRtbFBLBQYAAAAAAgACAHcAAACYAAAAAAA=")!
    let external = try ZIPArchive(data: externalFixture)
    try check(external.entries["OEBPS/chapter.xhtml"] == Data(String(repeating: "<p>Hello from independent Python ZIP.</p>", count: 4).utf8), "Independent deflated ZIP was not decoded correctly")
    try check(Array(packed[8..<10]) == [0, 0], "mimetype must use stored method")
    try check(Array(packed[26..<30]) == [8, 0, 0, 0], "mimetype first without extra fields")
    try check(String(data: packed[30..<38], encoding: .utf8) == "mimetype", "first ZIP member must be mimetype")
    try check(packed[38..<(38 + mime.count)] == mime, "mimetype content")
    for path in ["../outside", "a/../b", "/root", "a\\b", "a//b", "a/./b", "C:/root"] {
        try rejected("Unsafe path accepted: \(path)") { _ = try ZIPArchive(entries: ["mimetype": mime, path: Data()]).encoded() }
    }
    try rejected("Case collision accepted") { _ = try ZIPArchive(entries: ["mimetype": mime, "Book": Data(), "book": Data()]).encoded() }
    var corrupt = packed
    corrupt[38] ^= 1
    try rejected("CRC mismatch accepted") { _ = try ZIPArchive(data: corrupt) }
    for size in [0, 21, packed.count - 1] {
        try rejected("Truncated ZIP accepted") { _ = try ZIPArchive(data: Data(packed.prefix(size))) }
    }
    let plain = try ZIPArchive(entries: ["mimetype": mime, "abc": Data()]).encoded()
    var unsafe = [UInt8](plain)
    for index in 0...(unsafe.count - 3) where Array(unsafe[index..<(index + 3)]) == Array("abc".utf8) {
        unsafe.replaceSubrange(index..<(index + 3), with: Array("../".utf8))
    }
    try rejected("Archive traversal accepted on read") { _ = try ZIPArchive(data: Data(unsafe)) }
    let signature: [UInt8] = [0x50, 0x4b, 0x01, 0x02]
    let raw = [UInt8](packed)
    let central = (0...(raw.count - 4)).first { Array(raw[$0..<($0 + 4)]) == signature }!
    var encrypted = packed
    encrypted[central + 8] |= 1
    try rejected("Encrypted ZIP accepted") { _ = try ZIPArchive(data: encrypted) }
    var symlink = packed
    symlink[central + 41] = 0xa1
    try rejected("Symlink entry accepted") { _ = try ZIPArchive(data: symlink) }
}
