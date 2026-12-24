import Foundation
import Combine
import Darwin
import FolioCore

/// A read-only validation snapshot of the saved EPUB. Never reuse it after a
/// replacement or in-place write, even when the path and file size stay equal.
struct LibraryValidationStamp: Codable, Hashable, Sendable {
    let size: Int64
    let inode: UInt64
    let device: UInt64
    let modified: Int64
    let modifiedNanos: Int64
    let changed: Int64
    let changedNanos: Int64

    static func read(_ url: URL) -> Self? {
        guard url.isFileURL else { return nil }
        var value = stat()
        guard url.path.withCString({ lstat($0, &value) }) == 0,
              (value.st_mode & S_IFMT) == S_IFREG else { return nil }
        return Self(size: Int64(value.st_size), inode: UInt64(value.st_ino), device: UInt64(value.st_dev),
                    modified: Int64(value.st_mtimespec.tv_sec), modifiedNanos: Int64(value.st_mtimespec.tv_nsec),
                    changed: Int64(value.st_ctimespec.tv_sec), changedNanos: Int64(value.st_ctimespec.tv_nsec))
    }
}

struct LibraryValidationReport: Sendable {
    let url: URL
    let stamp: LibraryValidationStamp
    let issues: [String]
    let diagnostics: EPUBDiagnosticReport
    let checkedAt: Date
}

private enum LibraryValidationError: LocalizedError {
    case missingFile, changedDuringRead
    var errorDescription: String? {
        switch self {
        case .missingFile: return "Файл книги недоступен."
        case .changedDuringRead: return "Файл книги изменился во время проверки. Проверьте его снова."
        }
    }
}

@MainActor
final class LibraryValidationModel: ObservableObject {
    @Published private(set) var isValidating = false
    @Published private(set) var report: LibraryValidationReport?
    @Published private(set) var errorMessage: String?
    @Published private(set) var needsRecheck = false
    private(set) var bookURL: URL?
    private var generation = UUID()
    private var worker: Task<LibraryValidationReport, Error>?
    private var completion: Task<Void, Never>?

    func selectBook(_ url: URL) {
        let url = url.standardizedFileURL
        guard bookURL != url else { refreshFileState(); return }
        cancel()
        bookURL = url
        report = nil
        errorMessage = nil
        needsRecheck = false
    }

    func validate() {
        guard !isValidating, let url = bookURL else { return }
        cancel()
        let generation = self.generation
        isValidating = true
        report = nil
        errorMessage = nil
        needsRecheck = false
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            guard let before = LibraryValidationStamp.read(url) else { throw LibraryValidationError.missingFile }
            let document = try EPUBDocument(url: url)
            try Task.checkCancellation()
            let issues = document.validate()
            try Task.checkCancellation()
            let diagnostics = try document.detailedValidation()
            try Task.checkCancellation()
            guard let after = LibraryValidationStamp.read(url), before == after else {
                throw LibraryValidationError.changedDuringRead
            }
            return LibraryValidationReport(url: url, stamp: after, issues: issues, diagnostics: diagnostics, checkedAt: Date())
        }
        self.worker = worker
        completion = Task { [weak self] in
            let result = await worker.result
            guard !Task.isCancelled, let self, self.generation == generation, self.bookURL == url else { return }
            self.isValidating = false
            self.worker = nil
            self.completion = nil
            switch result {
            case .success(let report):
                // The file may have changed between the worker finishing and
                // the main actor being scheduled to display the report.
                guard LibraryValidationStamp.read(url) == report.stamp else {
                    self.needsRecheck = true
                    return
                }
                self.report = report
            case .failure(let error):
                if !(error is CancellationError) { self.errorMessage = error.localizedDescription }
            }
        }
    }

    func refreshFileState() {
        guard let report, LibraryValidationStamp.read(report.url) != report.stamp else { return }
        self.report = nil
        needsRecheck = true
    }

    func cancel() {
        generation = UUID()
        worker?.cancel()
        completion?.cancel()
        worker = nil
        completion = nil
        isValidating = false
    }

    deinit { worker?.cancel(); completion?.cancel() }
}
