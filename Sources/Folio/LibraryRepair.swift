import Foundation
import Combine
import CryptoKit
import Darwin
import FolioCore

struct LibraryRepairPreview: Sendable {
    let source: EPUBCheckResult
    let fingerprint: String
    let candidate: EPUBRepair.Candidate
    let after: EPUBCheckResult.Summary
    let removed: Int
    let stagedFingerprint: String
}

enum LibraryRepairError: LocalizedError {
    case unavailable, stale, unsafe, diagnostics, backup, conflict
    case commitFailed(URL)
    var errorDescription: String? {
        switch self {
        case .unavailable: return "Для этого замечания нет однозначного исправления. Используйте редактор исходного кода."
        case .stale: return "Файл изменён. Повторите проверку."
        case .unsafe: return "Автоматическое исправление для этого файла недоступно."
        case .diagnostics: return "Исправление не прошло контрольную проверку EPUBCheck. Файл не изменён."
        case .backup: return "Не удалось проверить резервную копию книги."
        case .conflict: return "Закройте книгу во всех вкладках и завершите другие операции."
        case .commitFailed(let backup): return "Не удалось подтвердить замену книги. Проверенная резервная копия: \(backup.path)"
        }
    }
}

enum LibraryRepair {
    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Reject incomplete/truncated reports, any new material message (even if
    /// severity totals improved), and repairs that do not remove the selected
    /// diagnostic. Compare resource paths, but ignore source line shifts.
    static func improvement(before: EPUBCheckResult, after: EPUBCheckResult,
                            issue: EPUBCheckResult.Message, path: String) throws -> Int {
        struct Key: Hashable { let code: String; let severity: String; let message: String; let path: String }
        func material(_ report: EPUBCheckResult) throws -> [Key:Int] {
            var keys: [Key:Int] = [:]
            var totals: [String:Int] = [:]
            guard report.messages.count < 500 else { throw LibraryRepairError.diagnostics }
            for message in report.messages where ["FATAL","ERROR","WARNING"].contains(message.severity) {
                guard (message.additionalLocations ?? 0) == 0,
                      let locations = message.locations, !locations.isEmpty else { throw LibraryRepairError.diagnostics }
                for location in locations {
                    guard let path = location.path, !path.isEmpty else { throw LibraryRepairError.diagnostics }
                    let key = Key(code: message.ID, severity: message.severity, message: message.message, path: path)
                    keys[key, default: 0] += 1
                    totals[message.severity, default: 0] += 1
                }
            }
            guard totals["FATAL", default: 0] == report.summary.nFatal,
                  totals["ERROR", default: 0] == report.summary.nError,
                  totals["WARNING", default: 0] == report.summary.nWarning else { throw LibraryRepairError.diagnostics }
            return keys
        }
        let old = try material(before), new = try material(after)
        guard after.summary.nFatal <= before.summary.nFatal, after.summary.nError <= before.summary.nError,
              after.summary.nWarning <= before.summary.nWarning,
              new.allSatisfy({ $0.value <= old[$0.key, default: 0] }) else { throw LibraryRepairError.diagnostics }
        let key = Key(code: issue.ID, severity: issue.severity, message: issue.message, path: path)
        guard new[key,default:0] < old[key,default:0] else { throw LibraryRepairError.diagnostics }
        return old.values.reduce(0,+) - new.values.reduce(0,+)
    }

    static func preview(report: EPUBCheckResult, issue: EPUBCheckResult.Message,
                        location: EPUBCheckResult.Message.Location, locale: String,
                        runner: EPUBCheckRunner) async throws -> LibraryRepairPreview {
        try Task.checkCancellation()
        guard LibraryValidationStamp.read(report.url) == report.stamp else { throw LibraryRepairError.stale }
        guard let path = location.path, let line = location.line, line > 0,
              report.stamp.size <= 64 * 1_024 * 1_024 else { throw LibraryRepairError.unavailable }
        let bytes = try Data(contentsOf: report.url)
        let fingerprint = digest(bytes)
        guard LibraryValidationStamp.read(report.url) == report.stamp,
              try BookEditor.fingerprint(report.url, checkCancellation: { try Task.checkCancellation() }) == fingerprint else { throw LibraryRepairError.stale }
        let doc = try EPUBDocument(url: report.url)
        guard doc.resources.contains(where: { $0.id == path && $0.mediaType == "application/xhtml+xml" }),
              let candidate = try EPUBRepair.candidate(in: bytes, code: issue.ID, path: path, line: line) else { throw LibraryRepairError.unavailable }
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("Folio-Repair-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: scratch) }
        let saved = scratch.appendingPathComponent("original.epub")
        let proposed = scratch.appendingPathComponent("proposed.epub")
        try bytes.write(to: saved, options: .withoutOverwriting)
        try candidate.archive.write(to: proposed, options: .withoutOverwriting)
        // Re-run BOTH byte snapshots with the same validator and locale; a
        // previous report may have been produced in a different locale.
        let baseline = try await runner.check(saved, locale: locale)
        guard baseline.summary.nFatal == report.summary.nFatal,
              baseline.summary.nError == report.summary.nError,
              baseline.summary.nWarning == report.summary.nWarning else { throw LibraryRepairError.stale }
        let after = try await runner.check(proposed, locale: locale)
        let removed = try improvement(before: baseline, after: after, issue: issue, path: path)
        try Task.checkCancellation()
        guard LibraryValidationStamp.read(report.url) == report.stamp,
              try BookEditor.fingerprint(report.url) == fingerprint else { throw LibraryRepairError.stale }
        return LibraryRepairPreview(source: report, fingerprint: fingerprint, candidate: candidate, after: after.summary,
                                    removed: removed, stagedFingerprint: digest(candidate.archive))
    }

    /// Explicit user's Apply action only, after independently verified preview.
    /// No in-place writes. Keep a byte-verified private backup. File coordination
    /// handles cooperating providers; recheck source identity and bytes inside
    /// the coordination accessor to reduce non-cooperating writer races.
    static func apply(_ preview: LibraryRepairPreview) throws -> URL {
        let url = preview.source.url
        let fm = FileManager.default
        var outcome: Result<URL, Error>?
        var coordinationError: NSError?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { coordinated in
            outcome = Result {
                func verify() throws {
                    var value = stat()
                    guard coordinated.standardizedFileURL.resolvingSymlinksInPath() == url.standardizedFileURL.resolvingSymlinksInPath(),
                          coordinated.path.withCString({ lstat($0, &value) }) == 0,
                          value.st_nlink == 1, (value.st_mode & S_IFMT) == S_IFREG,
                          LibraryValidationStamp.read(coordinated) == preview.source.stamp,
                          try BookEditor.fingerprint(coordinated) == preview.fingerprint else { throw LibraryRepairError.stale }
                    let values = try coordinated.resourceValues(forKeys: [.ubiquitousItemHasUnresolvedConflictsKey])
                    guard values.ubiquitousItemHasUnresolvedConflicts != true,
                          NSFileVersion.unresolvedConflictVersionsOfItem(at: coordinated)?.isEmpty != false else { throw LibraryRepairError.conflict }
                }
                try verify()
                let root = try ProcessInfo.processInfo.environment["FOLIO_DATA_DIRECTORY"].map { URL(fileURLWithPath: $0, isDirectory: true) }
                    ?? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let backups = root.appendingPathComponent("Folio/Backups", isDirectory: true)
                try fm.createDirectory(at: backups, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let backupValues = try backups.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .volumeIsLocalKey])
                guard backupValues.isDirectory == true, backupValues.isSymbolicLink != true, backupValues.volumeIsLocal == true else {
                    throw LibraryRepairError.backup
                }
                let privateFolder = backups.appendingPathComponent("Repair-\(UUID().uuidString)", isDirectory: true)
                try fm.createDirectory(at: privateFolder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                let backup = privateFolder.appendingPathComponent(url.lastPathComponent)
                try fm.copyItem(at: coordinated, to: backup)
                guard LibraryValidationStamp.read(backup) != nil,
                      try BookEditor.fingerprint(backup) == preview.fingerprint else { throw LibraryRepairError.backup }
                let replacementFolder = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: coordinated, create: true)
                defer { try? fm.removeItem(at: replacementFolder) }
                let staged = replacementFolder.appendingPathComponent("repair.epub")
                try preview.candidate.archive.write(to: staged, options: .withoutOverwriting)
                guard try BookEditor.fingerprint(staged) == preview.stagedFingerprint else { throw LibraryRepairError.unsafe }
                // Validate original hash after the backup, immediately before replacement.
                try verify()
                do {
                    _ = try fm.replaceItemAt(coordinated, withItemAt: staged, backupItemName: nil, options: [])
                    guard try BookEditor.fingerprint(coordinated) == preview.stagedFingerprint else { throw LibraryRepairError.unsafe }
                } catch {
                    // The replacement API could have changed the filesystem before
                    // reporting failure; do not make a misleading unchanged claim.
                    throw LibraryRepairError.commitFailed(backup)
                }
                return backup
            }
        }
        if let coordinationError { throw coordinationError }
        guard let outcome else { throw LibraryRepairError.unsafe }
        return try outcome.get()
    }
}

@MainActor
final class LibraryRepairModel: ObservableObject {
    @Published private(set) var preview: LibraryRepairPreview?
    @Published private(set) var busy = false
    @Published private(set) var applying = false
    @Published private(set) var error: String?
    @Published private(set) var backup: URL?
    @Published private(set) var activeBook: URL?
    private let runner: EPUBCheckRunner
    private var generation = UUID()
    private var worker: Task<LibraryRepairPreview, Error>?
    private var completion: Task<Void, Never>?
    init(runner: EPUBCheckRunner) { self.runner = runner }

    func prepare(report: EPUBCheckResult, issue: EPUBCheckResult.Message, location: EPUBCheckResult.Message.Location) {
        guard !applying else { return }
        cancel()
        busy = true; activeBook = report.url
        let generation = self.generation, runner = self.runner, locale = FolioLocalization.currentLanguage
        let task = Task.detached(priority: .userInitiated) {
            try await LibraryRepair.preview(report: report, issue: issue, location: location, locale: locale, runner: runner)
        }
        worker = task
        completion = Task { [weak self] in
            let result = await task.result
            guard let self, self.generation == generation, !Task.isCancelled else { return }
            self.worker = nil; self.completion = nil; self.busy = false
            switch result {
            case .success(let preview): self.preview = preview
            case .failure(let failure):
                if !(failure is CancellationError) { self.error = L(failure.localizedDescription) }
            }
        }
    }

    func apply(store: LibraryStore, quick: LibraryValidationModel, standard: EPUBCheckModel) {
        guard let preview, !busy, !applying else { return }
        applying = true; error = nil; backup = nil
        Task { [weak self] in
            guard let self else { return }
            defer { self.applying = false; self.preview = nil }
            do {
                let backup = try await store.applyRepair(preview)
                self.backup = backup
                quick.refreshFileState(); standard.refresh()
                if sameBookURL(store.selection, preview.source.url) {
                    standard.start(for: preview.source.url, locale: FolioLocalization.currentLanguage)
                }
            } catch {
                self.error = L(error.localizedDescription)
                quick.refreshFileState(); standard.refresh()
            }
        }
    }

    func cancel() {
        guard !applying else { return }
        generation = UUID()
        worker?.cancel(); completion?.cancel()
        worker = nil; completion = nil
        busy = false; preview = nil; error = nil; backup = nil; activeBook = nil
    }
    deinit { worker?.cancel(); completion?.cancel() }
}
