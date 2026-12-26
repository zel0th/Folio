import Foundation
import AppKit
import Darwin
import FolioCore

/// Native model-level check through the very same methods called by the
/// selected inspector's Preview/Apply and Open Source buttons. A separate
/// fixture ensures the pre-existing 12-click read-only regression remains intact.
@main
private struct EPUBRepairUIModelRegression {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let arguments = CommandLine.arguments
        let root = fm.temporaryDirectory.appendingPathComponent("Folio-Repair-Regressions-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let folder = root.appendingPathComponent("Books", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        setenv("FOLIO_LIBRARY", folder.path, 1)
        setenv("FOLIO_DATA_DIRECTORY", root.appendingPathComponent("Data").path, 1)
        UserDefaults.standard.setVolatileDomain(["folio.language":"en"], forName: UserDefaults.argumentDomain)
        _ = NSApplication.shared
        let book = folder.appendingPathComponent("Repair fixture.epub")
        try fm.copyItem(at: URL(fileURLWithPath:arguments[2]), to:book)
        let original = try Data(contentsOf:book)
        let session = LibraryValidationSession(runner: EPUBCheckRunner(resources:URL(fileURLWithPath:arguments[1])))
        let store = LibraryStore(loadLibrary:false)
        store.selection = book; session.select(book)
        func wait(_ label:String, for condition: () -> Bool) async throws {
            for _ in 0..<900 {
                if condition() { return }
                try await Task.sleep(nanoseconds:100_000_000)
            }
            throw NSError(domain:"FolioRepairRegression",code:1,userInfo:[NSLocalizedDescriptionKey:label])
        }
        func ensure(_ condition: Bool, _ why: String) throws {
            if !condition { throw NSError(domain:"FolioRepairRegression",code:2,userInfo:[NSLocalizedDescriptionKey:why]) }
        }
        session.standard.start(for:book,locale:"en")
        try await wait("initial check timeout"){ !session.standard.isRunning }
        guard let report = session.standard.result, report.summary.nError == 4,
              let issue = report.messages.first(where:{ $0.ID == "RSC-005" && $0.locations?.contains(where:{$0.line == 4}) == true }),
              let loc = issue.locations?.first(where:{$0.line == 4}) else { throw LibraryRepairError.diagnostics }
        session.repair.prepare(report:report,issue:issue,location:loc)
        try await wait("quote preview timeout"){ !session.repair.busy }
        guard let preview = session.repair.preview else { throw LibraryRepairError.diagnostics }
        try ensure(preview.removed == 2 && preview.after.nError == 2,"quote repair didn't remove exactly two diagnostics")
        try ensure(try Data(contentsOf:book) == original,"preview wrote the book")
        // A lower error total by itself is insufficient: reject a new
        // material diagnostic even when another error was removed.
        let bogus = EPUBCheckResult.Message(ID: "RSC-099", severity: "ERROR", message: "Synthetic unrelated error",
            additionalLocations: 0, locations: [loc], suggestion: nil)
        let fakeSummary = EPUBCheckResult.Summary(checkerVersion: "5.4.0", nFatal: 0, nError: 1, nWarning: 0, nUsage: 0)
        let regress = EPUBCheckResult(summary: fakeSummary, messages: [bogus], stamp: report.stamp, url: book)
        do {
            _ = try LibraryRepair.improvement(before: report, after: regress, issue: issue, path: loc.path!)
            throw LibraryRepairError.unsafe
        } catch LibraryRepairError.diagnostics {}
        // Actual manual source navigation and cross-window dirty protection.
        let other = LibraryStore(loadLibrary:false)
        other.openDocument(BookOpenRequest(url:book,mode:"content",searchStamp: report.stamp,
                         sourcePath:loc.path,sourceLine:loc.line,sourceColumn:loc.column))
        try ensure(other.editor?.selectedResource == loc.path && other.editor?.sourceJumpLine == loc.line,
                   "source navigation did not select diagnosed file/line")
        other.editor?.sourceText += " "
        try ensure(other.editor?.isDirty == true && !store.canRepairBook(book),"open dirty editor was not protected")
        do { _ = try await store.applyRepair(preview); throw LibraryRepairError.unsafe }
        catch LibraryRepairError.conflict {}
        try ensure(try Data(contentsOf:book) == original,"dirty protection wrote original")
        other.editor = nil // discard synthetic edits only; no real user data
        session.repair.apply(store:store,quick:session.quick,standard:session.standard)
        try await wait("quote apply/recheck timeout"){ !session.repair.applying && !session.standard.isRunning && !store.isBusy }
        guard let backup = session.repair.backup, let second = session.standard.result else { throw LibraryRepairError.backup }
        try ensure(try Data(contentsOf:backup) == original,"backup did not match original")
        try ensure(try Data(contentsOf:book) == preview.candidate.archive,"applied bytes differ from checked candidate")
        try ensure(second.summary.nError == 2,"stale report after apply")
        // The previously approved preview must be refused once bytes/stamp changed.
        do { _ = try LibraryRepair.apply(preview); throw LibraryRepairError.unsafe }
        catch LibraryRepairError.stale {}
        print("PASS native repair: source jump, read-only preview, dirty refusal, coordinated apply, verified backup, stale refusal and recheck")
        guard let fragment = second.messages.first(where: { $0.ID == "RSC-012" }), let location = fragment.locations?.first else { throw LibraryRepairError.diagnostics }
        session.repair.prepare(report:second,issue:fragment,location:location)
        try await wait("fragment preview timeout"){ !session.repair.busy }
        guard let correction = session.repair.preview else { throw LibraryRepairError.diagnostics }
        try ensure(correction.removed == 1 && correction.after.nError == 1,"unambiguous fragment was not corrected")
        try ensure(correction.candidate.before == "#old" && correction.candidate.after == "#new","unexpected anchor change")
        session.repair.apply(store:store,quick:session.quick,standard:session.standard)
        try await wait("fragment apply/recheck timeout"){ !session.repair.applying && !session.standard.isRunning && !store.isBusy }
        guard let final = session.standard.result, let backup2 = session.repair.backup else { throw LibraryRepairError.backup }
        try ensure(final.summary.nError == 1 && final.messages.allSatisfy{$0.ID != "RSC-012"},"final report did not retain only unrelated error")
        try ensure(try Data(contentsOf:backup2) == preview.candidate.archive,"second backup missing verified predecessor")
        try ensure(try Data(contentsOf:book) == correction.candidate.archive,"final book did not equal checked candidate")
        print("PASS native repair: second repair removed RSC-012, retained unrelated diagnostic and verified both versions")
    }
}
