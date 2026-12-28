import Foundation

struct SourceCursor: Equatable {
    let line: Int
    let column: Int
}

/// NSTextView uses UTF-16 offsets; displayed columns count graphemes (one emoji
/// or composed letter = one column). Logical lines include the final empty line.
/// Character edits rebuild only the neighbouring line span; scrolling/selection
/// uses binary search. A compressed per-line column index is cached on demand.
final class SourceLineIndex {
    private(set) var starts: [Int] = [0]
    private(set) var length = 0
    private struct WideCluster {
        let start: Int
        let end: Int
        let column: Int
        let extraAfter: Int
    }
    private var cachedLine: Int?
    private var cachedEnd = 0
    private var wide: [WideCluster] = []
    private var extra = 0

    init(_ text: NSString) { rebuild(text) }
    var lineCount: Int { starts.count }

    func rebuild(_ text: NSString) {
        length = text.length
        starts = [0]
        appendStarts(text, from: 0, to: length, into: &starts)
        invalidateColumns()
    }

    /// The edit range describes the NEW text, as supplied by NSTextStorage.
    func edited(_ text: NSString, range: NSRange, delta: Int) {
        let oldCount = range.length.subtractingReportingOverflow(delta)
        guard !oldCount.overflow, oldCount.partialValue >= 0,
              range.location >= 0, range.location <= length,
              oldCount.partialValue <= length - range.location,
              range.location <= text.length, range.length <= text.length - range.location,
              text.length - length == delta else { rebuild(text); return }
        let first = max(0, lineNumber(at: range.location) - 2)
        let oldEnd = range.location + oldCount.partialValue
        let suffix = min(starts.count, lineNumber(at: oldEnd) + 1)
        let scanStart = starts[first]
        let scanEnd = suffix < starts.count ? starts[suffix] + delta : text.length
        guard scanStart <= scanEnd, scanEnd <= text.length else { rebuild(text); return }
        var result = Array(starts.prefix(first + 1))
        appendStarts(text, from: scanStart, to: scanEnd, into: &result)
        if suffix < starts.count {
            // If newline normalization combined a boundary with CRLF, a full
            // rebuild is safer than retaining an incorrect line start.
            guard result.last == scanEnd else { rebuild(text); return }
            for start in starts.dropFirst(suffix + 1) { result.append(start + delta) }
        }
        starts = result
        length = text.length
        invalidateColumns()
    }

    private func appendStarts(_ text: NSString, from start: Int, to limit: Int, into output: inout [Int]) {
        var offset = start
        while offset < limit {
            var end = 0, contentEnd = 0
            text.getLineStart(nil, end: &end, contentsEnd: &contentEnd, for: NSRange(location: offset, length: 0))
            guard end > offset, end <= limit else { break }
            if end < text.length || contentEnd < end { output.append(end) }
            offset = end
        }
    }

    func lineNumber(at offset: Int) -> Int {
        let position = max(0, min(length, offset))
        var lo = 0, hi = starts.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if starts[mid] <= position { lo = mid + 1 } else { hi = mid }
        }
        return max(1, lo)
    }

    func start(of line: Int) -> Int? {
        guard line > 0, line <= starts.count else { return nil }
        return starts[line - 1]
    }

    func contentRange(of line: Int, text: NSString) -> NSRange? {
        guard let start = start(of: line), start <= text.length else { return nil }
        if start == text.length { return NSRange(location: start, length: 0) }
        var end = 0
        text.getLineStart(nil, end: nil, contentsEnd: &end, for: NSRange(location: start, length: 0))
        guard end >= start else { return nil }
        return NSRange(location: start, length: end - start)
    }

    private func invalidateColumns() { cachedLine = nil; wide.removeAll(keepingCapacity: false); extra = 0 }

    private func prepareColumns(line: Int, text: NSString) -> Bool {
        if cachedLine == line { return true }
        guard let range = contentRange(of: line, text: text) else { return false }
        invalidateColumns()
        cachedLine = line
        cachedEnd = NSMaxRange(range)
        var offset = range.location, column = 0
        // Sparse entries only for multi-unit grapheme clusters. ASCII (including
        // giant minified XHTML lines) does not allocate per-character indexes.
        for character in text.substring(with: range) {
            let count = character.asciiValue != nil ? 1 : String(character).utf16.count
            if count > 1 {
                extra += count - 1
                wide.append(WideCluster(start: offset, end: offset + count, column: column, extraAfter: extra))
            }
            offset += count; column += 1
        }
        return true
    }

    func cursor(at offset: Int, text: NSString) -> SourceCursor {
        let line = lineNumber(at: offset)
        guard prepareColumns(line: line, text: text), let start = start(of: line) else { return SourceCursor(line: 1, column: 1) }
        let value = min(max(offset, start), cachedEnd)
        var lo = 0, hi = wide.count
        while lo < hi { let mid = lo + (hi - lo) / 2; if wide[mid].start <= value { lo = mid + 1 } else { hi = mid } }
        if lo > 0 {
            let item = wide[lo - 1]
            if value < item.end { return SourceCursor(line: line, column: item.column + 1) }
            return SourceCursor(line: line, column: value - start - item.extraAfter + 1)
        }
        return SourceCursor(line: line, column: value - start + 1)
    }

    func offset(line: Int, column: Int, text: NSString) -> Int? {
        guard column > 0, let start = start(of: line), prepareColumns(line: line, text: text),
              column - 1 <= cachedEnd - start - extra else { return nil }
        let target = column - 1
        var lo = 0, hi = wide.count
        while lo < hi { let mid = lo + (hi - lo) / 2; if wide[mid].column < target { lo = mid + 1 } else { hi = mid } }
        return start + target + (lo > 0 ? wide[lo - 1].extraAfter : 0)
    }

    /// EPUBCheck (Java XML parser) reports UTF-16 columns. Clamp a location to
    /// the specified line, never navigate to the next line or split a grapheme.
    func diagnosticOffset(line: Int, column: Int?, text: NSString) -> Int? {
        guard let range = contentRange(of: line, text: text) else { return nil }
        let requested = max(1, column ?? 1) - 1
        let position = range.location + min(requested, range.length)
        let caret = cursor(at: position, text: text)
        return offset(line: line, column: caret.column, text: text)
    }
}
