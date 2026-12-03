import Foundation

/// Shared by the rendered grid and keyboard navigation, so changing the scale
/// or pane width never leaves arrow movement using a stale column count.
struct LibraryGridMetrics: Equatable {
    static let spacing: CGFloat = 24
    static let padding: CGFloat = 28
    static let scaleRange = 0.7...1.7
    let columns: Int
    let tileWidth: CGFloat

    init(containerWidth: CGFloat, scale: Double) {
        let normalizedScale = Self.clampedScale(scale)
        let width = containerWidth.isFinite ? max(1, containerWidth - 2 * Self.padding) : 1
        let minimum = CGFloat(145 * normalizedScale)
        let maximum = CGFloat(205 * normalizedScale)
        columns = max(1, Int(floor((width + Self.spacing) / (minimum + Self.spacing))))
        tileWidth = min(maximum, max(1, (width - CGFloat(columns - 1) * Self.spacing) / CGFloat(columns)))
    }

    static func clampedScale(_ value: Double) -> Double {
        value.isFinite ? min(scaleRange.upperBound, max(scaleRange.lowerBound, value)) : 1
    }
}

enum LibraryBookDirection { case left, right, up, down }

enum LibraryBookNavigation {
    /// Every visible author/series section starts a new row. Closed sections
    /// are omitted by the caller, matching the actual disclosure hierarchy.
    static func rows<ID>(groups: [[ID]], columns: Int) -> [[ID]] {
        let count = max(1, columns)
        return groups.flatMap { books in
            stride(from: 0, to: books.count, by: count).map { offset in
                Array(books[offset..<min(offset + count, books.count)])
            }
        }
    }

    static func destination<ID: Equatable>(from selected: ID?, direction: LibraryBookDirection, rows: [[ID]]) -> ID? {
        let rows = rows.filter { !$0.isEmpty }
        guard let first = rows.first?.first, let last = rows.last?.last else { return nil }
        guard let selected, let row = rows.firstIndex(where: { $0.contains(selected) }),
              let column = rows[row].firstIndex(of: selected) else {
            switch direction { case .left, .up: return last; case .right, .down: return first }
        }
        switch direction {
        case .left:
            if column > 0 { return rows[row][column - 1] }
            return row > 0 ? rows[row - 1].last : selected
        case .right:
            if column + 1 < rows[row].count { return rows[row][column + 1] }
            return row + 1 < rows.count ? rows[row + 1].first : selected
        case .up:
            guard row > 0 else { return selected }
            return rows[row - 1][min(column, rows[row - 1].count - 1)]
        case .down:
            guard row + 1 < rows.count else { return selected }
            return rows[row + 1][min(column, rows[row + 1].count - 1)]
        }
    }
}
