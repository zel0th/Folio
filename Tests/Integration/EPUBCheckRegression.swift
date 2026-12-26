import Foundation
import FolioCore

@main
private struct EPUBCheckRegression {
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Folio-EPUBCheck-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let resources = URL(fileURLWithPath: CommandLine.arguments[1])
        precondition(!FileManager.default.fileExists(atPath: resources.appendingPathComponent("EPUBCheck/Java").path), "No standalone Java runtime in Folio.app")
        let source = URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent("Анна Лесная_Тихий свет.epub")
        let valid = root.appendingPathComponent("Годная книга с пробелами.epub")
        let invalid = root.appendingPathComponent("Повреждённая книга.epub")
        try FileManager.default.copyItem(at: source, to: valid)
        try Data("not an EPUB".utf8).write(to: invalid)
        let before = try Data(contentsOf: valid)
        let invalidBefore = try Data(contentsOf: invalid)
        let runner = EPUBCheckRunner(resources: resources)
        var checks = 0
        func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) rethrows {
            checks += 1
            if try !condition() { fatalError("FAIL EPUBCheck: \(message)") }
        }
        FileHandle.standardError.write(Data("START EPUBCheck regression: valid Russian-locale fixture\n".utf8))
        let good = try await runner.check(valid, locale: "ru")
        expect(good.summary.checkerVersion == "5.4.0", "exact bundled version")
        expect(good.summary.nFatal == 0 && good.summary.nError == 0, "valid EPUB passes standard validator")
        try expect(Data(contentsOf: valid) == before, "valid file unchanged")
        FileHandle.standardError.write(Data("START EPUBCheck regression: corrupt English-locale fixture\n".utf8))
        let bad = try await runner.check(invalid, locale: "en")
        expect(bad.summary.nError + bad.summary.nFatal > 0 && !bad.messages.isEmpty, "corrupt ZIP yields actual validator errors, not success or generic failure")
        expect(bad.messages.contains { $0.ID == "PKG-003" || $0.ID == "PKG-008" }, "standard diagnostic code")
        try expect(Data(contentsOf: invalid) == invalidBefore, "invalid file unchanged")
        do {
            _ = try await EPUBCheckRunner(resources: root).check(valid, locale: "en")
            fatalError("Missing runtime incorrectly passed")
        } catch EPUBCheckFailure.missingTools { checks += 1 }
        do {
            _ = try await EPUBCheckRunner(resources: resources, timeLimit: 0).check(valid, locale: "en")
            fatalError("Timeout incorrectly passed")
        } catch EPUBCheckFailure.timedOut { checks += 1 }
        let work = Task.detached { try await runner.check(valid, locale: "en") }
        try await Task.sleep(nanoseconds: 150_000_000)
        work.cancel()
        do { _ = try await work.value; fatalError("Cancelled validator published success") }
        catch is CancellationError { checks += 1 }

        let model = EPUBCheckModel(runner: runner)
        model.select(valid)
        model.start(locale: "en")
        expect(model.isRunning && model.result == nil, "explicit progress")
        model.select(invalid)
        model.start(locale: "en")
        for _ in 0..<1500 {
            if !model.isRunning { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        expect(!model.isRunning && model.result?.url == invalid, "only selected saved book receives report")
        try Data("changed bytes".utf8).write(to: invalid)
        model.refresh()
        expect(model.result == nil && model.needsRecheck, "modified book invalidates EPUBCheck result")
        try expect(Data(contentsOf: valid) == before, "source book preserved throughout")
        print("PASS: \(checks) native bundled EPUBCheck checks")
    }
}
