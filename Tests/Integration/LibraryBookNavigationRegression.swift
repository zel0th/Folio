import Foundation

@main
enum LibraryBookNavigationRegression {
    static var assertions = 0
    static func expect(_ condition: @autoclosure () -> Bool, _ description: String) {
        assertions += 1
        guard condition() else { fatalError("FAIL library navigation: " + description) }
    }
    static func main() {
        let compact = LibraryGridMetrics(containerWidth: 425, scale: 1)
        let large = LibraryGridMetrics(containerWidth: 425, scale: 1.7)
        expect(compact.columns == 2, "ordinary pane fits two default covers")
        expect(large.columns == 1 && large.tileWidth > compact.tileWidth, "zoom increases books and reduces column count")
        expect(LibraryGridMetrics(containerWidth: 50, scale: 1).tileWidth == 1, "tiny transient pane never creates negative cell dimensions")
        expect(LibraryGridMetrics(containerWidth: .infinity, scale: 1).columns == 1, "unresolved geometry remains finite")
        expect(LibraryGridMetrics.clampedScale(.nan) == 1, "invalid persisted preference falls back safely")
        expect(LibraryGridMetrics.clampedScale(-1) == 0.7, "minimum zoom is clamped")
        expect(LibraryGridMetrics.clampedScale(12) == 1.7, "maximum zoom is clamped")

        let rows = LibraryBookNavigation.rows(groups: [[1, 2, 3, 4, 5], [], [6, 7, 8, 9]], columns: 3)
        expect(rows == [[1, 2, 3], [4, 5], [6, 7, 8], [9]], "each author or series starts a new grid row")
        expect(LibraryBookNavigation.destination(from: 2, direction: .down, rows: rows) == 5, "down preserves visual column")
        expect(LibraryBookNavigation.destination(from: 3, direction: .down, rows: rows) == 5, "down clamps to a short row")
        expect(LibraryBookNavigation.destination(from: 5, direction: .down, rows: rows) == 7, "down crosses a section boundary in the same column")
        expect(LibraryBookNavigation.destination(from: 8, direction: .down, rows: rows) == 9, "down reaches the final short section")
        expect(LibraryBookNavigation.destination(from: 9, direction: .down, rows: rows) == 9, "down stops at the library end")
        expect(LibraryBookNavigation.destination(from: 7, direction: .up, rows: rows) == 5, "up crosses a section boundary")
        expect(LibraryBookNavigation.destination(from: 1, direction: .up, rows: rows) == 1, "up stops at the first row")
        expect(LibraryBookNavigation.destination(from: 5, direction: .right, rows: rows) == 6, "right continues in reading order across sections")
        expect(LibraryBookNavigation.destination(from: 6, direction: .left, rows: rows) == 5, "left continues in reverse reading order")
        expect(LibraryBookNavigation.destination(from: 1, direction: .left, rows: rows) == 1, "left does not wrap past the first book")
        expect(LibraryBookNavigation.destination(from: nil, direction: .right, rows: rows) == 1, "forward movement establishes the first selection")
        expect(LibraryBookNavigation.destination(from: nil, direction: .up, rows: rows) == 9, "backward movement establishes the last selection")
        expect(LibraryBookNavigation.destination(from: 42, direction: .down, rows: rows) == 1, "hidden or removed selection recovers to visible books")
        expect(LibraryBookNavigation.destination(from: 1, direction: .right, rows: [[Int]]()) == nil, "empty library leaves selection untouched")
        let list = LibraryBookNavigation.rows(groups: [[1, 2], [6]], columns: 1)
        expect(LibraryBookNavigation.destination(from: 2, direction: .down, rows: list) == 6, "tree movement skips closed groups omitted from the model")
        print("PASS: \(assertions) library scale and keyboard navigation checks")
    }
}
