import Foundation
#if canImport(XCTest)
import XCTest
@testable import FolioCore

final class ZIPArchiveTests: XCTestCase {
    private let mimetype = Data("application/epub+zip".utf8)

    func testRoundTripIncludesUTF8EmptyAndDeflatedMembers() throws {
        let original: [String: Data] = [
            "mimetype": mimetype,
            "OEBPS/Глава.xhtml": Data(String(repeating: "<p>Текст книги.</p>", count: 500).utf8),
            "OEBPS/empty.css": Data(),
            "OEBPS/image.bin": Data((0..<255).map { UInt8($0) })
        ]
        let data = try ZIPArchive(entries: original).encoded()
        XCTAssertEqual(try ZIPArchive(data: data).entries, original)
        XCTAssertEqual(Array(data.prefix(4)), [0x50, 0x4b, 0x03, 0x04])
        XCTAssertEqual(Array(data[8..<10]), [0, 0], "mimetype must be stored")
        XCTAssertEqual(Array(data[26..<30]), [8, 0, 0, 0], "mimetype has no extra field")
        XCTAssertEqual(String(data: data[30..<38], encoding: .utf8), "mimetype")
        XCTAssertEqual(data[38..<(38 + mimetype.count)], mimetype)
        XCTAssertLessThan(data.count, original.values.reduce(0) { $0 + $1.count })
    }

    func testRejectsUnsafePathsOnWrite() throws {
        for unsafe in ["../outside", "/absolute", "C:/root", "a\\b", "a//b", "a/./b", "a/../b", "a\u{0}b"] {
            XCTAssertThrowsError(try ZIPArchive(entries: ["mimetype": mimetype, unsafe: Data()]).encoded(), unsafe)
        }
        XCTAssertThrowsError(try ZIPArchive(entries: ["mimetype": mimetype, "Book": Data(), "book": Data()]).encoded())
    }

    func testRejectsUnsafePathsOnRead() throws {
        let valid = try ZIPArchive(entries: ["mimetype": mimetype, "abc": Data()]).encoded()
        var bytes = [UInt8](valid)
        for start in 0...(bytes.count - 3) where Array(bytes[start..<(start + 3)]) == Array("abc".utf8) {
            bytes.replaceSubrange(start..<(start + 3), with: Array("../".utf8))
        }
        XCTAssertThrowsError(try ZIPArchive(data: Data(bytes)))
    }

    func testRejectsCorruptCRCAndTruncation() throws {
        let valid = try ZIPArchive(entries: ["mimetype": mimetype, "chapter.xhtml": Data("<p>Book</p>".utf8)]).encoded()
        var corrupt = valid
        corrupt[38] ^= 1 // stored mimetype byte; unchanged header CRC
        XCTAssertThrowsError(try ZIPArchive(data: corrupt))
        for count in [0, 5, 21, valid.count - 1, valid.count - 20] {
            XCTAssertThrowsError(try ZIPArchive(data: Data(valid.prefix(count))))
        }
    }

    func testRejectsEncryptedAndSymlinkEntries() throws {
        let valid = try ZIPArchive(entries: ["mimetype": mimetype]).encoded()
        let central = find([0x50, 0x4b, 0x01, 0x02], in: valid)!
        var encrypted = valid
        encrypted[central + 8] |= 1
        XCTAssertThrowsError(try ZIPArchive(data: encrypted))
        var symlink = valid
        symlink[central + 41] = 0xa1 // upper UNIX mode changes regular file to symlink
        XCTAssertThrowsError(try ZIPArchive(data: symlink))
    }

    func testRejectsOverstatedExpansionAndLocalHeaderMismatch() throws {
        let valid = try ZIPArchive(entries: ["mimetype": mimetype]).encoded()
        let central = find([0x50, 0x4b, 0x01, 0x02], in: valid)!
        var bomb = valid
        bomb[central + 27] = 0x40 // one GiB expanded size
        XCTAssertThrowsError(try ZIPArchive(data: bomb))
        var mismatch = valid
        mismatch[30] = UInt8(ascii: "M")
        XCTAssertThrowsError(try ZIPArchive(data: mismatch))
    }

    private func find(_ pattern: [UInt8], in data: Data) -> Int? {
        let bytes = [UInt8](data)
        return (0...(bytes.count - pattern.count)).first { Array(bytes[$0..<($0 + pattern.count)]) == pattern }
    }
}
#endif
