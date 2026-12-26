import Foundation
import CZlib

enum ZIPError: LocalizedError {
    case invalid(String)
    case unsupported(String)
    case unsafePath(String)
    case limit

    var errorDescription: String? {
        switch self {
        case .invalid(let reason): return "Повреждённый EPUB/ZIP: \(reason)"
        case .unsupported(let reason): return "Этот EPUB/ZIP не поддерживается: \(reason)"
        case .unsafePath(let path): return "Недопустимый путь внутри EPUB: \(path)"
        case .limit: return "EPUB превышает безопасный размер (250 МБ в архиве, 512 МБ после распаковки, 64 МБ на файл)."
        }
    }
}

/// A bounded, in-memory ZIP implementation. No archive path is ever passed to an external process.
struct ZIPArchive {
    static let maximumArchiveSize = 250 * 1_024 * 1_024
    static let maximumExpandedSize = 512 * 1_024 * 1_024
    static let maximumEntrySize = 64 * 1_024 * 1_024
    static let maximumEntries = 10_000
    var entries: [String: Data]

    init(entries: [String: Data]) { self.entries = entries }

    init(data: Data, archiveLimit: Int = ZIPArchive.maximumArchiveSize, expandedLimit: Int = ZIPArchive.maximumExpandedSize, cancellable: Bool = false) throws {
        guard data.count <= archiveLimit else { throw ZIPError.limit }
        guard data.count >= 22 else { throw ZIPError.invalid("нет завершающей записи ZIP") }
        let bytes = [UInt8](data)
        var end: Int?
        let lower = max(0, bytes.count - 22 - 65_535)
        for position in stride(from: bytes.count - 22, through: lower, by: -1) {
            if read32(bytes, position) == 0x06054b50,
               position + 22 + Int(read16(bytes, position + 20)) == bytes.count {
                end = position
                break
            }
        }
        guard let end else { throw ZIPError.invalid("нет завершающей записи ZIP") }
        let disk = read16(bytes, end + 4)
        let directoryDisk = read16(bytes, end + 6)
        let diskCount = read16(bytes, end + 8)
        let count = read16(bytes, end + 10)
        let directorySize = read32(bytes, end + 12)
        let directoryOffset = read32(bytes, end + 16)
        guard disk == 0, directoryDisk == 0, diskCount == count else {
            throw ZIPError.unsupported("многотомный архив")
        }
        guard count != UInt16.max, directorySize != UInt32.max, directoryOffset != UInt32.max else {
            throw ZIPError.unsupported("ZIP64")
        }
        guard count <= Self.maximumEntries else { throw ZIPError.limit }
        let directoryStart = Int(directoryOffset)
        let directoryEnd = directoryStart + Int(directorySize)
        guard directoryEnd == end, directoryStart <= directoryEnd else {
            throw ZIPError.invalid("неверные границы каталога ZIP")
        }
        var cursor = directoryStart
        var expandedTotal = 0
        var result: [String: Data] = [:]
        var names = Set<String>()
        var entryRanges: [Range<Int>] = []
        for _ in 0..<Int(count) {
            if cancellable { try Task.checkCancellation() }
            guard cursor + 46 <= directoryEnd, read32(bytes, cursor) == 0x02014b50 else {
                throw ZIPError.invalid("запись каталога ZIP")
            }
            let madeBy = read16(bytes, cursor + 4)
            let flags = read16(bytes, cursor + 8)
            let method = read16(bytes, cursor + 10)
            let checksum = read32(bytes, cursor + 16)
            let compressed = read32(bytes, cursor + 20)
            let expanded = read32(bytes, cursor + 24)
            let nameSize = Int(read16(bytes, cursor + 28))
            let extraSize = Int(read16(bytes, cursor + 30))
            let commentSize = Int(read16(bytes, cursor + 32))
            let startDisk = read16(bytes, cursor + 34)
            let attributes = read32(bytes, cursor + 38)
            let localOffset = read32(bytes, cursor + 42)
            let recordEnd = cursor + 46 + nameSize + extraSize + commentSize
            guard nameSize > 0, recordEnd <= directoryEnd else { throw ZIPError.invalid("имя файла в ZIP") }
            guard flags & 0x2041 == 0 else { throw ZIPError.unsupported("зашифрованный архив") }
            guard method == 0 || method == 8 else { throw ZIPError.unsupported("метод сжатия \(method)") }
            guard startDisk == 0 else { throw ZIPError.unsupported("многотомный архив") }
            guard compressed != UInt32.max, expanded != UInt32.max, localOffset != UInt32.max else {
                throw ZIPError.unsupported("ZIP64")
            }
            guard expanded <= Self.maximumEntrySize else { throw ZIPError.limit }
            expandedTotal += Int(expanded)
            guard expandedTotal <= expandedLimit else { throw ZIPError.limit }
            let rawName = Array(bytes[(cursor + 46)..<(cursor + 46 + nameSize)])
            let name = try decodeName(rawName, utf8Required: flags & 0x0800 != 0)
            let isDirectory = name.hasSuffix("/")
            try Self.validatePath(name, isDirectory: isDirectory)
            let canonical = (isDirectory ? String(name.dropLast()) : name).precomposedStringWithCanonicalMapping.lowercased()
            guard names.insert(canonical).inserted else { throw ZIPError.unsafePath(name) }
            // UNIX creator systems expose the file kind in the upper 16 permission bits.
            let kind = (attributes >> 16) & 0xf000
            if (madeBy >> 8) == 3 || (madeBy >> 8) == 19 {
                guard kind == 0 || kind == 0x8000 || (kind == 0x4000 && isDirectory) else {
                    throw ZIPError.unsupported("символическая ссылка или специальный файл: \(name)")
                }
            }
            try validateExtra(bytes, start: cursor + 46 + nameSize, count: extraSize)
            let local = Int(localOffset)
            guard local + 30 <= directoryStart, read32(bytes, local) == 0x04034b50 else {
                throw ZIPError.invalid("локальный заголовок \(name)")
            }
            let localFlags = read16(bytes, local + 6)
            let localMethod = read16(bytes, local + 8)
            let localNameSize = Int(read16(bytes, local + 26))
            let localExtraSize = Int(read16(bytes, local + 28))
            let payload = local + 30 + localNameSize + localExtraSize
            let payloadEnd = payload + Int(compressed)
            guard payload <= directoryStart, payloadEnd <= directoryStart,
                  localFlags == flags, localMethod == method, localNameSize == nameSize,
                  Array(bytes[(local + 30)..<(local + 30 + localNameSize)]) == rawName else {
                throw ZIPError.invalid("несогласованные заголовки \(name)")
            }
            try validateExtra(bytes, start: local + 30 + localNameSize, count: localExtraSize)
            var entryEnd = payloadEnd
            if flags & 8 == 0 {
                guard read32(bytes, local + 14) == checksum,
                      read32(bytes, local + 18) == compressed,
                      read32(bytes, local + 22) == expanded else {
                    throw ZIPError.invalid("неверный размер или CRC \(name)")
                }
            } else {
                let localCRC = read32(bytes, local + 14)
                let localCompressed = read32(bytes, local + 18)
                let localExpanded = read32(bytes, local + 22)
                guard (localCRC == 0 || localCRC == checksum),
                      (localCompressed == 0 || localCompressed == compressed),
                      (localExpanded == 0 || localExpanded == expanded) else {
                    throw ZIPError.invalid("несогласованный дескриптор \(name)")
                }
                if entryEnd + 4 <= directoryStart && read32(bytes, entryEnd) == 0x08074b50 { entryEnd += 4 }
                guard entryEnd + 12 <= directoryStart,
                      read32(bytes, entryEnd) == checksum,
                      read32(bytes, entryEnd + 4) == compressed,
                      read32(bytes, entryEnd + 8) == expanded else {
                    throw ZIPError.invalid("дескриптор данных \(name)")
                }
                entryEnd += 12
            }
            entryRanges.append(local..<entryEnd)
            let packed = Data(bytes[payload..<payloadEnd])
            let unpacked: Data
            if method == 0 {
                guard compressed == expanded else { throw ZIPError.invalid("размер несжатого файла \(name)") }
                unpacked = packed
            } else {
                unpacked = try inflateRaw(packed, expectedSize: Int(expanded))
            }
            guard crc(unpacked) == checksum else { throw ZIPError.invalid("контрольная сумма \(name)") }
            if isDirectory {
                guard unpacked.isEmpty else { throw ZIPError.invalid("каталог содержит данные") }
            } else {
                result[name] = unpacked
            }
            cursor = recordEnd
        }
        guard cursor == directoryEnd else { throw ZIPError.invalid("длина каталога ZIP") }
        entryRanges.sort { $0.lowerBound < $1.lowerBound }
        for pair in zip(entryRanges, entryRanges.dropFirst()) {
            guard pair.0.upperBound <= pair.1.lowerBound else { throw ZIPError.invalid("пересекающиеся записи ZIP") }
        }
        // A regular file cannot also be an ancestor directory of another member.
        let foldedFiles = Set(result.keys.map { $0.precomposedStringWithCanonicalMapping.lowercased() })
        for path in result.keys {
            let parts = path.split(separator: "/")
            if parts.count > 1 {
                for prefixCount in 1..<parts.count {
                    let prefix = parts.prefix(prefixCount).joined(separator: "/").precomposedStringWithCanonicalMapping.lowercased()
                    guard !foldedFiles.contains(prefix) else { throw ZIPError.unsafePath(path) }
                }
            }
        }
        entries = result
    }

    func encoded() throws -> Data {
        guard entries.count <= Self.maximumEntries else { throw ZIPError.limit }
        guard entries["mimetype"] == Data("application/epub+zip".utf8) else {
            throw ZIPError.invalid("неверный mimetype EPUB")
        }
        var names = Set<String>()
        var total = 0
        for (name, contents) in entries {
            try Self.validatePath(name, isDirectory: false)
            guard names.insert(name.precomposedStringWithCanonicalMapping.lowercased()).inserted else { throw ZIPError.unsafePath(name) }
            guard contents.count <= Self.maximumEntrySize else { throw ZIPError.limit }
            total += contents.count
            guard total <= Self.maximumExpandedSize else { throw ZIPError.limit }
        }
        for path in entries.keys {
            let parts = path.split(separator: "/")
            if parts.count > 1 {
                for prefixCount in 1..<parts.count {
                    let prefix = parts.prefix(prefixCount).joined(separator: "/").precomposedStringWithCanonicalMapping.lowercased()
                    guard !names.contains(prefix) else { throw ZIPError.unsafePath(path) }
                }
            }
        }
        var output = Data()
        var directory = Data()
        let orderedNames = ["mimetype"] + entries.keys.filter { $0 != "mimetype" }.sorted()
        for name in orderedNames {
            let raw = entries[name]!
            let utf8Name = Data(name.utf8)
            guard utf8Name.count <= Int(UInt16.max) else { throw ZIPError.unsafePath(name) }
            let compressed = name == "mimetype" ? raw : try deflateRaw(raw)
            let useDeflate = name != "mimetype" && compressed.count < raw.count
            let packed = useDeflate ? compressed : raw
            let method: UInt16 = useDeflate ? 8 : 0
            let checksum = crc(raw)
            let localOffset = UInt32(output.count)
            append32(0x04034b50, to: &output)
            append16(20, to: &output)
            append16(0x0800, to: &output)
            append16(method, to: &output)
            append16(0, to: &output)
            append16(0x21, to: &output) // 1980-01-01, reproducible ZIP timestamps.
            append32(checksum, to: &output)
            append32(UInt32(packed.count), to: &output)
            append32(UInt32(raw.count), to: &output)
            append16(UInt16(utf8Name.count), to: &output)
            append16(0, to: &output)
            output.append(utf8Name)
            output.append(packed)
            append32(0x02014b50, to: &directory)
            append16(0x0314, to: &directory)
            append16(20, to: &directory)
            append16(0x0800, to: &directory)
            append16(method, to: &directory)
            append16(0, to: &directory)
            append16(0x21, to: &directory)
            append32(checksum, to: &directory)
            append32(UInt32(packed.count), to: &directory)
            append32(UInt32(raw.count), to: &directory)
            append16(UInt16(utf8Name.count), to: &directory)
            append16(0, to: &directory)
            append16(0, to: &directory)
            append16(0, to: &directory)
            append16(0, to: &directory)
            append32(0x81a40000, to: &directory) // UNIX regular file, 0644.
            append32(localOffset, to: &directory)
            directory.append(utf8Name)
            guard output.count + directory.count + 22 <= Self.maximumArchiveSize else { throw ZIPError.limit }
        }
        let directoryOffset = UInt32(output.count)
        output.append(directory)
        append32(0x06054b50, to: &output)
        append16(0, to: &output)
        append16(0, to: &output)
        append16(UInt16(entries.count), to: &output)
        append16(UInt16(entries.count), to: &output)
        append32(UInt32(directory.count), to: &output)
        append32(directoryOffset, to: &output)
        append16(0, to: &output)
        return output
    }

    private static func validatePath(_ name: String, isDirectory: Bool) throws {
        guard !name.isEmpty, !name.hasPrefix("/"), !name.contains("\\"), !name.contains(":"),
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw ZIPError.unsafePath(name)
        }
        let normalized = isDirectory ? String(name.dropLast()) : name
        guard !normalized.isEmpty, normalized.utf8.count <= 4_096 else { throw ZIPError.unsafePath(name) }
        let parts = normalized.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255 }) else {
            throw ZIPError.unsafePath(name)
        }
    }
}

private func read16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
    UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
}

private func read32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
    UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
}

private func append16(_ value: UInt16, to data: inout Data) {
    data.append(UInt8(truncatingIfNeeded: value))
    data.append(UInt8(truncatingIfNeeded: value >> 8))
}

private func append32(_ value: UInt32, to data: inout Data) {
    for shift in stride(from: 0, to: 32, by: 8) { data.append(UInt8(truncatingIfNeeded: value >> shift)) }
}

private func validateExtra(_ bytes: [UInt8], start: Int, count: Int) throws {
    var cursor = start
    let end = start + count
    while cursor < end {
        guard cursor + 4 <= end else { throw ZIPError.invalid("дополнительные поля ZIP") }
        let identifier = read16(bytes, cursor)
        let length = Int(read16(bytes, cursor + 2))
        guard cursor + 4 + length <= end else { throw ZIPError.invalid("дополнительные поля ZIP") }
        guard identifier != 1 else { throw ZIPError.unsupported("ZIP64") }
        cursor += 4 + length
    }
}

private func decodeName(_ bytes: [UInt8], utf8Required: Bool) throws -> String {
    if let text = String(bytes: bytes, encoding: .utf8) { return text }
    guard !utf8Required else { throw ZIPError.invalid("имя ZIP не является UTF-8") }
    // ZIP's historical default is IBM CP437 (never the current system locale).
    let upper = Array("ÇüéâäàåçêëèïîìÄÅÉæÆôöòûùÿÖÜ¢£¥₧ƒáíóúñÑªº¿⌐¬½¼¡«»░▒▓│┤╡╢╖╕╣║╗╝╜╛┐└┴┬├─┼╞╟╚╔╩╦╠═╬╧╨╤╥╙╘╒╓╫╪┘┌█▄▌▐▀αßΓπΣσµτΦΘΩδ∞φε∩≡±≥≤⌠⌡÷≈°∙·√ⁿ²■ ".unicodeScalars)
    return String(String.UnicodeScalarView(bytes.map { $0 < 128 ? UnicodeScalar($0) : upper[Int($0) - 128] }))
}

private func crc(_ data: Data) -> UInt32 {
    data.withUnsafeBytes { buffer in
        UInt32(crc32(0, buffer.bindMemory(to: Bytef.self).baseAddress, uInt(data.count)))
    }
}

private func inflateRaw(_ data: Data, expectedSize: Int) throws -> Data {
    var stream = z_stream()
    guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
        throw ZIPError.invalid("невозможно запустить распаковку")
    }
    defer { inflateEnd(&stream) }
    var result = Data(count: max(expectedSize, 1))
    let resultCapacity = result.count
    let status = data.withUnsafeBytes { input in
        result.withUnsafeMutableBytes { output in
            stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(data.count)
            stream.next_out = output.bindMemory(to: Bytef.self).baseAddress
            stream.avail_out = uInt(resultCapacity)
            return inflate(&stream, Z_FINISH)
        }
    }
    guard status == Z_STREAM_END, stream.total_in == data.count, stream.total_out == expectedSize else {
        throw ZIPError.invalid("повреждённые или превышающие заявленный размер сжатые данные")
    }
    result.count = expectedSize
    return result
}

private func deflateRaw(_ data: Data) throws -> Data {
    var stream = z_stream()
    guard deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY,
                       ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
        throw ZIPError.invalid("невозможно запустить сжатие")
    }
    defer { deflateEnd(&stream) }
    let capacity = Int(deflateBound(&stream, uLong(data.count)))
    var result = Data(count: max(capacity, 16))
    let resultCapacity = result.count
    let status = data.withUnsafeBytes { input in
        result.withUnsafeMutableBytes { output in
            stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(data.count)
            stream.next_out = output.bindMemory(to: Bytef.self).baseAddress
            stream.avail_out = uInt(resultCapacity)
            return deflate(&stream, Z_FINISH)
        }
    }
    guard status == Z_STREAM_END, stream.total_in == data.count else { throw ZIPError.invalid("ошибка сжатия") }
    result.count = Int(stream.total_out)
    return result
}

extension ZIPArchive {
    /// Rewrite a single ZIP member without re-encoding unrelated members. Preserve
    /// timestamps, attributes, extras, archive/entry comments, directory records,
    /// compression method and local record order. Validate both sides completely.
    static func replacingMember(in data: Data, path: String, with replacement: Data) throws -> Data {
        let original = try ZIPArchive(data: data, cancellable: true)
        guard path != "mimetype", original.entries[path] != nil,
              original.entries["mimetype"] == Data("application/epub+zip".utf8),
              replacement.count <= maximumEntrySize else { throw ZIPError.invalid("исправляемый ресурс") }
        let bytes = [UInt8](data)
        let lower = max(0, bytes.count - 22 - 65_535)
        guard let end = stride(from: bytes.count - 22, through: lower, by: -1).first(where: {
            read32(bytes, $0) == 0x06054b50 && $0 + 22 + Int(read16(bytes,$0+20)) == bytes.count
        }) else { throw ZIPError.invalid("каталог ZIP") }
        let directory = Int(read32(bytes,end+16))
        var cursor = directory
        struct Entry { let center: Int; let local: Int; let name: String }
        var records: [Entry] = []
        for _ in 0..<Int(read16(bytes,end+10)) {
            let nameLength = Int(read16(bytes,cursor+28))
            let name = try decodeName(Array(bytes[(cursor+46)..<(cursor+46+nameLength)]), utf8Required: read16(bytes,cursor+8)&0x800 != 0)
            records.append(Entry(center:cursor,local:Int(read32(bytes,cursor+42)),name:name))
            cursor += 46 + nameLength + Int(read16(bytes,cursor+30)) + Int(read16(bytes,cursor+32))
        }
        guard let member = records.first(where: { $0.name == path }),
              let mime = records.first(where: { $0.name == "mimetype" }), mime.local == 0,
              read16(bytes,mime.local+8) == 0, read16(bytes,mime.local+28) == 0 else { throw ZIPError.invalid("структура ZIP") }
        let c = member.center, l = member.local
        let flags = read16(bytes,c+8), method = read16(bytes,c+10)
        // Preserve only known metadata-only extras on the edited record.
        func extrasAreMetadata(start: Int, count: Int) -> Bool {
            var pos = start
            while pos < start + count {
                let id = read16(bytes,pos)
                guard [UInt16(0x5455),0x7875,0x000a,0x7075,0x6375].contains(id) else { return false }
                pos += 4 + Int(read16(bytes,pos+2))
            }
            return true
        }
        guard extrasAreMetadata(start:c+46+Int(read16(bytes,c+28)),count:Int(read16(bytes,c+30))),
              extrasAreMetadata(start:l+30+Int(read16(bytes,l+26)),count:Int(read16(bytes,l+28))) else {
            throw ZIPError.unsupported("формат записи ZIP для автоматического исправления")
        }
        let start = l + 30 + Int(read16(bytes,l+26)) + Int(read16(bytes,l+28))
        let finish = start + Int(read32(bytes,c+20))
        let packed = method == 0 ? replacement : try deflateRaw(replacement)
        let delta = packed.count - (finish-start)
        guard data.count + delta <= maximumArchiveSize else { throw ZIPError.limit }
        var output = data
        func put(_ value: UInt32, at offset: Int) {
            var encoded = Data(); append32(value,to:&encoded)
            output.replaceSubrange(offset..<(offset+4),with:encoded)
        }
        if flags & 8 == 0 || read32(bytes,l+14) != 0 { put(crc(replacement),at:l+14) }
        if flags & 8 == 0 || read32(bytes,l+18) != 0 { put(UInt32(packed.count),at:l+18) }
        if flags & 8 == 0 || read32(bytes,l+22) != 0 { put(UInt32(replacement.count),at:l+22) }
        if flags & 8 != 0 {
            // The input decoder verified descriptor bounds, signature and values.
            let descriptor = read32(bytes,finish) == 0x08074b50 ? finish+4 : finish
            put(crc(replacement),at:descriptor)
            put(UInt32(packed.count),at:descriptor+4)
            put(UInt32(replacement.count),at:descriptor+8)
        }
        put(crc(replacement),at:c+16)
        put(UInt32(packed.count),at:c+20)
        put(UInt32(replacement.count),at:c+24)
        for record in records where record.local >= finish {
            put(UInt32(record.local+delta),at:record.center+42)
        }
        put(UInt32(directory+delta),at:end+16)
        output.replaceSubrange(start..<finish,with:packed)
        var expected = original.entries; expected[path] = replacement
        guard try ZIPArchive(data: output, cancellable: true).entries == expected else { throw ZIPError.invalid("перепроверка исправленного ZIP") }
        return output
    }
}
