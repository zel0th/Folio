import Foundation
import FolioCore

@main
private struct LibraryValidationRegression {
    @MainActor
    static func main() async throws {
        setbuf(stdout, nil)
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("Folio-Validation-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let fixtures = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let source = try manager.contentsOfDirectory(at: fixtures, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "epub" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard let fixture = source.first else { fatalError("No EPUB fixture") }
        let first = root.appendingPathComponent("first.epub")
        let second = root.appendingPathComponent("second.epub")
        try manager.copyItem(at: fixture, to: first)
        try manager.copyItem(at: source.last ?? fixture, to: second)
        let firstBytes = try Data(contentsOf: first)
        let secondBytes = try Data(contentsOf: second)
        var checks = 0
        func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) rethrows {
            checks += 1
            if try !condition() { fatalError("FAIL validation: \(message)") }
        }
        func settle(_ model: LibraryValidationModel) async throws {
            for _ in 0..<1000 {
                if !model.isValidating { return }
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            fatalError("FAIL validation: worker did not finish")
        }

        let model = LibraryValidationModel()
        model.selectBook(first)
        expect(model.report == nil && !model.isValidating, "unvalidated book has no misleading green result")
        model.validate()
        expect(model.isValidating, "validation exposes progress immediately")
        try await settle(model)
        expect(model.errorMessage == nil && model.report?.url == first, "selected book receives its validation result")
        try expect(model.report?.issues == EPUBDocument(url: first).validate(), "reported issues match the saved EPUB")
        try expect(Data(contentsOf: first) == firstBytes, "validation leaves original EPUB bytes unchanged")
        model.refreshFileState()
        expect(model.report != nil && !model.needsRecheck, "unchanged file preserves its report")

        // A same-path, same-size write must invalidate the old report. No cached
        // result may survive a save performed by another tab or application.
        var changedBytes = firstBytes
        changedBytes[0] ^= 1
        try changedBytes.write(to: first)
        model.refreshFileState()
        expect(model.report == nil && model.needsRecheck, "same-size rewrite invalidates completed result")
        try firstBytes.write(to: first)
        model.validate()
        try await settle(model)
        expect(model.report != nil && !model.needsRecheck, "explicit rerun replaces stale state")

        // Switching before the main actor can publish the first result tests
        // cancellation/generation ownership without relying on disk timing.
        model.selectBook(first)
        model.validate()
        model.selectBook(second)
        expect(model.report == nil && !model.isValidating, "selection change clears first book's state")
        model.validate()
        try await settle(model)
        try await Task.sleep(nanoseconds: 50_000_000)
        expect(model.report?.url == second && model.errorMessage == nil, "old asynchronous completion cannot replace the selected book's report")
        try expect(Data(contentsOf: second) == secondBytes, "second book remains unchanged")

        model.validate()
        model.cancel()
        try await Task.sleep(nanoseconds: 50_000_000)
        expect(!model.isValidating && model.report == nil && model.errorMessage == nil, "view teardown cancels pending publication without showing an error")
        model.validate()
        try await settle(model)
        try manager.removeItem(at: second)
        model.refreshFileState()
        expect(model.report == nil && model.needsRecheck, "deleted file invalidates completed result")
        model.validate()
        try await settle(model)
        expect(model.report == nil && model.errorMessage != nil, "missing file reports an error rather than stale success")

        let broken = root.appendingPathComponent("broken.epub")
        try Data("not an EPUB".utf8).write(to: broken)
        model.selectBook(broken)
        model.validate()
        try await settle(model)
        expect(model.report == nil && model.errorMessage != nil, "malformed EPUB reports a read error")
        try expect(Data(contentsOf: first) == firstBytes, "all validation scenarios preserve restored source bytes")
        print("PASS: \(checks) library validation checks (saved file, background completion, selection race, cancellation, same-path writes and unchanged EPUBs)")
    }
}
