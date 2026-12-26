import Foundation
import OSLog
import Combine
import Darwin

/// The standard validator is independent of Folio's quick structural inspection.
/// Never search PATH, run a system Java, or download executable code at runtime.
struct EPUBCheckResult: Sendable {
    struct Summary: Decodable, Sendable {
        let checkerVersion: String
        let nFatal: Int
        let nError: Int
        let nWarning: Int
        let nUsage: Int
    }
    struct Message: Decodable, Sendable {
        struct Location: Decodable, Sendable {
            let path: String?
            let line: Int?
            let column: Int?
        }
        let ID: String
        let severity: String
        let message: String
        let additionalLocations: Int?
        let locations: [Location]?
        let suggestion: String?
    }
    private struct Payload: Decodable { let checker: Summary; let messages: [Message] }
    let summary: Summary
    let messages: [Message]
    let stamp: LibraryValidationStamp
    let url: URL

    static func decode(_ data: Data, exitStatus: Int32, stamp: LibraryValidationStamp, url: URL) throws -> Self {
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        let summary = payload.checker
        guard summary.checkerVersion == EPUBCheckRunner.version,
              summary.nFatal >= 0, summary.nError >= 0, summary.nWarning >= 0, summary.nUsage >= 0,
              summary.nFatal <= Int.max - summary.nError,
              (exitStatus == 0 && summary.nFatal + summary.nError == 0) ||
              (exitStatus == 1 && summary.nFatal + summary.nError > 0) else {
            throw EPUBCheckFailure.invalidReport
        }
        return Self(summary: summary, messages: Array(payload.messages.prefix(500)), stamp: stamp, url: url)
    }
}

enum EPUBCheckFailure: LocalizedError {
    case missingTools, missingBook, fileChanged, sandboxUnavailable, timedOut, reportTooLarge, invalidReport, launchFailed
    var errorDescription: String? {
        switch self {
        case .missingTools: return "Встроенный EPUBCheck отсутствует. Переустановите Folio."
        case .missingBook: return "Файл книги недоступен."
        case .fileChanged: return "Файл книги изменился во время проверки. Проверьте его снова."
        case .sandboxUnavailable: return "Изолированная проверка EPUBCheck недоступна."
        case .timedOut: return "EPUBCheck превысил время проверки."
        case .reportTooLarge: return "Отчёт EPUBCheck превышает допустимый размер."
        case .invalidReport: return "EPUBCheck не завершил проверку или вернул некорректный отчёт."
        case .launchFailed: return "Не удалось запустить встроенный EPUBCheck."
        }
    }
}

struct EPUBCheckRunner {
    static let version = "5.4.0"
    static let maxReportBytes = 16 * 1024 * 1024
    let resources: URL?
    let timeLimit: TimeInterval
    init(resources: URL? = Bundle.main.resourceURL, timeLimit: TimeInterval = 120) {
        self.resources = resources
        self.timeLimit = timeLimit
    }

    func check(_ url: URL, locale: String) async throws -> EPUBCheckResult {
        try Task.checkCancellation()
        guard let before = LibraryValidationStamp.read(url) else { throw EPUBCheckFailure.missingBook }
        guard let resources else { throw EPUBCheckFailure.missingTools }
        let root = resources.appendingPathComponent("EPUBCheck", isDirectory: true)
        let binary = root.appendingPathComponent("bin/epubcheck")
        let manager = FileManager.default
        guard manager.isExecutableFile(atPath: binary.path) else {
            throw EPUBCheckFailure.missingTools
        }
        let sandbox = "/usr/bin/sandbox-exec"
        guard manager.isExecutableFile(atPath: sandbox) else { throw EPUBCheckFailure.sandboxUnavailable }
        let temporary = manager.temporaryDirectory.appendingPathComponent("Folio-EPUBCheck-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: temporary) }
        // Preserve the kernel-canonical spelling, including /private/var.
        // Foundation URL/NSString normalization on macOS may remove /private.
        func canonicalPath(_ path: String) -> String? {
            guard let resolved = path.withCString({ realpath($0, nil) }) else { return nil }
            defer { free(resolved) }
            return String(cString: resolved)
        }
        guard let scratchPath = canonicalPath(temporary.path) else { throw EPUBCheckFailure.launchFailed }
        guard let input = canonicalPath(url.path) else { throw EPUBCheckFailure.missingBook }
        let scratch = URL(fileURLWithPath: scratchPath, isDirectory: true)
        let reportPath = scratchPath + "/report.json"
        let report = URL(fileURLWithPath: reportPath)
        let log = URL(fileURLWithPath: scratchPath + "/validator.log")
        guard manager.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw EPUBCheckFailure.launchFailed
        }
        let output = try FileHandle(forWritingTo: log)
        defer { try? output.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: sandbox)
        // Deny network and persistent writes. No fallback to an unrestricted validator.
        // System/framework reads remain available for the native image and helper dylibs.
        process.arguments = ["-D", "scratch=\(scratchPath)", "-p",
                             "(version 1) (allow default) (deny network*) (deny file-write*) (allow file-write* (subpath (param \"scratch\")))",
                             binary.path, "-Xmx512m", "-Djava.awt.headless=true",
                             "-Djava.io.tmpdir=\(scratchPath)", "-Duser.home=\(scratchPath)",
                             input, "--json", reportPath,
                             "--locale", locale, "--maxOfEachMessage", "25"]
        // Never inherit JAVA_TOOL_OPTIONS, CLASSPATH, proxy or credentials.
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": scratchPath, "TMPDIR": scratchPath,
                               "LANG": "en_US.UTF-8"]
        process.currentDirectoryURL = scratch
        process.standardOutput = output
        process.standardError = output
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { throw EPUBCheckFailure.launchFailed }
        // Process.run replaces sandbox-exec with the native checker. Terminate it on cancellation,
        // time or output limit before deleting its private scratch directory.
        defer {
            if process.isRunning {
                process.terminate()
                usleep(150_000)
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                process.waitUntilExit()
            }
        }
        let deadline = ProcessInfo.processInfo.systemUptime + timeLimit
        func oversized(_ file: URL) -> Bool {
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return size > Self.maxReportBytes
        }
        while process.isRunning {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw EPUBCheckFailure.timedOut }
            guard !oversized(report), !oversized(log) else { throw EPUBCheckFailure.reportTooLarge }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        try Task.checkCancellation()
        guard !oversized(report), !oversized(log) else { throw EPUBCheckFailure.reportTooLarge }
        #if FOLIO_EPUBCHECK_TESTS
        // This diagnostic is compiled only in the synthetic CI regression executable.
        func logTestFailure(_ stage: String) {
            let present = manager.fileExists(atPath: report.path)
            let reportSize = (try? report.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
            let detail = (try? FileHandle(forReadingFrom: log)).flatMap { handle -> String? in
                defer { try? handle.close() }
                guard let data = try? handle.read(upToCount: 4096) else { return nil }
                return String(decoding: data, as: UTF8.self)
            } ?? ""
            FileHandle.standardError.write(Data("EPUBCheck CI diagnostic: \(stage); reason=\(process.terminationReason.rawValue); status=\(process.terminationStatus); reportPresent=\(present); reportBytes=\(reportSize); locale=\(locale); canonicalScratch=\(scratchPath); log=\(detail)\n".utf8))
        }
        #endif
        guard process.terminationReason == .exit, let bytes = try? Data(contentsOf: report), bytes.count <= Self.maxReportBytes else {
            #if FOLIO_EPUBCHECK_TESTS
            logTestFailure("missing or unreadable report")
            #endif
            throw EPUBCheckFailure.invalidReport
        }
        guard before == LibraryValidationStamp.read(url) else { throw EPUBCheckFailure.fileChanged }
        do { return try EPUBCheckResult.decode(bytes, exitStatus: process.terminationStatus, stamp: before, url: url) }
        catch {
            #if FOLIO_EPUBCHECK_TESTS
            logTestFailure("JSON decoding or status validation: \(error)")
            #endif
            throw EPUBCheckFailure.invalidReport
        }
    }
}

/// Local, narrowly scoped diagnostic events. No paths, book content, report
/// text or credentials are recorded; no network or separate log file.
enum ValidationTrace {
    static let log = Logger(subsystem: "com.zel0th.Folio", category: "validation")
}

@MainActor
final class EPUBCheckModel: ObservableObject {
    @Published private(set) var result: EPUBCheckResult?
    @Published private(set) var isRunning = false
    @Published private(set) var error: String?
    @Published private(set) var needsRecheck = false
    @Published private(set) var lastCheckedAt: Date?
    private var generation = UUID()
    private var worker: Task<EPUBCheckResult, Error>?
    private var completion: Task<Void, Never>?
    private var selected: URL?
    private let runner: EPUBCheckRunner
    init(runner: EPUBCheckRunner = .init()) { self.runner = runner }

    func select(_ url: URL) {
        let url = url.standardizedFileURL
        guard selected != url else { refresh(); return }
        cancel(); selected = url; result = nil; error = nil; needsRecheck = false; lastCheckedAt = nil
    }
    /// The UI passes the book on every click, independently of its asynchronous
    /// selection/refresh task. Never silently do nothing because that task has
    /// not run (or has been cancelled during a view rebuild).
    func start(for url: URL, locale: String) {
        select(url)
        guard !isRunning, let selected else {
            ValidationTrace.log.info("Full check model declined start; running=\(self.isRunning)")
            return
        }
        cancel(); result = nil; error = nil; needsRecheck = false; lastCheckedAt = nil; isRunning = true
        ValidationTrace.log.notice("Full check started")
        let generation = self.generation
        let runner = self.runner
        let work = Task.detached(priority: .userInitiated) { try await runner.check(selected, locale: locale) }
        worker = work
        completion = Task { [weak self] in
            let outcome = await work.result
            guard !Task.isCancelled, let self, self.generation == generation, self.selected == selected else { return }
            self.isRunning = false; self.worker = nil; self.completion = nil
            switch outcome {
            case .success(let result):
                guard LibraryValidationStamp.read(selected) == result.stamp else { self.needsRecheck = true; return }
                self.result = result; self.lastCheckedAt = Date()
                ValidationTrace.log.notice("Full check completed")
            case .failure(let error):
                if !(error is CancellationError) { self.error = error.localizedDescription; ValidationTrace.log.error("Full check failed") }
            }
        }
    }
    func refresh() {
        guard let result, LibraryValidationStamp.read(result.url) != result.stamp else { return }
        self.result = nil; lastCheckedAt = nil; needsRecheck = true
    }
    func cancel() {
        if isRunning { ValidationTrace.log.notice("Full check cancelled") }
        generation = UUID(); worker?.cancel(); completion?.cancel()
        worker = nil; completion = nil; isRunning = false
    }
    deinit { worker?.cancel(); completion?.cancel() }
}
