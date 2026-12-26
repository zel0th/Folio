import Foundation
import Darwin

/// Every operation on a child's PID is performed by its single supervisor.
/// The scratch directory is retained until that child has been reaped. This
/// also covers the exceptional case of an OS-stalled child after SIGKILL.
final class EPUBCheckScratch: @unchecked Sendable {
    let url: URL
    init(_ url: URL) { self.url = url }
    deinit { try? FileManager.default.removeItem(at: url) }
}

/// Avoid Foundation Process's internal termination notification/locking
/// lifecycle. Supervise our direct child with nonblocking waitpid on a utility
/// queue, not on the main actor or a Swift cooperative executor thread.
enum EPUBCheckProcess {
    struct Exit: Sendable {
        let rawStatus: Int32
        var exitedNormally: Bool { (rawStatus & 0x7f) == 0 }
        var status: Int32 { exitedNormally ? (rawStatus >> 8) & 0xff : rawStatus & 0x7f }
    }

    private final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func cancel() { lock.lock(); value = true; lock.unlock() }
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
    }

    // If an OS-stalled child must be reaped later, fail closed for newly
    // requested validators instead of piling up exceptional reaper work.
    private final class ReaperState: @unchecked Sendable {
        private let lock = NSLock()
        private var pending = 0
        var isClear: Bool { lock.lock(); defer { lock.unlock() }; return pending == 0 }
        func begin() { lock.lock(); pending += 1; lock.unlock() }
        func finish() { lock.lock(); pending -= 1; lock.unlock() }
    }

    private enum Poll {
        case running, exited(Exit), interrupted, noChild, failed(Int32)
    }
    private static let pollDelay = 0.05
    private static let termGrace = 0.15
    private static let killGrace = 3.0
    private static let reaperState = ReaperState()
    private static let reaper = DispatchQueue(label: "com.zel0th.Folio.epubcheck-reaper", qos: .utility)

    static func oversized(_ url: URL, maxBytes: Int) -> Bool {
        var info = stat()
        return url.path.withCString { lstat($0, &info) } == 0 && info.st_size > maxBytes
    }

    static func run(executable: String, arguments: [String], environment: [String: String],
                    directory: String, log: URL, report: URL, maxBytes: Int, timeLimit: TimeInterval,
                    scratch: EPUBCheckScratch, onStarted: (@Sendable (pid_t, URL) -> Void)? = nil) async throws -> Exit {
        let cancellation = Cancellation()
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Exit, Error>) in
                DispatchQueue.global(qos: .utility).async {
                    do {
                        guard !cancellation.isCancelled else { throw CancellationError() }
                        guard reaperState.isClear else { throw EPUBCheckFailure.launchFailed }
                        let pid = try spawn(executable: executable, arguments: arguments, environment: environment,
                                            directory: directory, log: log)
                        onStarted?(pid, scratch.url)
                        #if FOLIO_EPUBCHECK_TESTS
                        testTrace("spawned pid=\(pid)")
                        #endif
                        let exit = try supervise(pid, cancellation: cancellation, log: log, report: report,
                                                 maxBytes: maxBytes, timeLimit: timeLimit, scratch: scratch)
                        continuation.resume(returning: exit)
                    } catch { continuation.resume(throwing: error) }
                }
            }
        }, onCancel: { cancellation.cancel() })
    }

    private static func withCStringArray<T>(_ strings: [String], _ body: (UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) throws -> T) throws -> T {
        var pointers: [UnsafeMutablePointer<CChar>?] = []
        defer { for pointer in pointers { if let pointer { free(pointer) } } }
        for string in strings {
            guard !string.utf8.contains(0), let pointer = string.withCString({ strdup($0) }) else {
                throw EPUBCheckFailure.launchFailed
            }
            pointers.append(pointer)
        }
        pointers.append(nil)
        return try pointers.withUnsafeMutableBufferPointer { try body($0.baseAddress!) }
    }

    private static func spawn(executable: String, arguments: [String], environment: [String: String],
                              directory: String, log: URL) throws -> pid_t {
        // macOS 14+ supports the cwd action (introduced in macOS 10.15).
        // Explicit descriptors and CLOEXEC_DEFAULT prevent accidental inheritance
        // of unrelated open book, socket or keychain file descriptors.
        var actions: posix_spawn_file_actions_t? = nil
        var attributes: posix_spawnattr_t? = nil
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw EPUBCheckFailure.launchFailed }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawnattr_init(&attributes) == 0 else { throw EPUBCheckFailure.launchFailed }
        defer { posix_spawnattr_destroy(&attributes) }
        var mask = sigset_t()
        sigemptyset(&mask)
        guard posix_spawnattr_setsigmask(&attributes, &mask) == 0,
              posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK)) == 0,
              posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0,
              log.path.withCString({ posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, $0, O_WRONLY | O_APPEND | O_NOFOLLOW, 0) }) == 0,
              posix_spawn_file_actions_adddup2(&actions, STDOUT_FILENO, STDERR_FILENO) == 0,
              directory.withCString({ posix_spawn_file_actions_addchdir_np(&actions, $0) }) == 0 else {
            throw EPUBCheckFailure.launchFailed
        }
        var pid: pid_t = 0
        let code = try withCStringArray([executable] + arguments) { argv in
            try withCStringArray(environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }) { envp in
                executable.withCString { posix_spawn(&pid, $0, &actions, &attributes, argv, envp) }
            }
        }
        guard code == 0, pid > 0 else {
            #if FOLIO_EPUBCHECK_TESTS
            testTrace("spawn failed errno=\(code)")
            #endif
            throw EPUBCheckFailure.launchFailed
        }
        return pid
    }

    private static func poll(_ pid: pid_t) -> Poll {
        var status: Int32 = 0
        let result = waitpid(pid, &status, WNOHANG)
        if result == pid {
            // A traced child's stop is a status notification, not a reap.
            if (status & 0x7f) == 0x7f { return .running }
            return .exited(Exit(rawStatus: status))
        }
        if result == 0 { return .running }
        let error = errno
        if error == EINTR { return .interrupted }
        if error == ECHILD { return .noChild }
        return .failed(error)
    }

    private static func supervise(_ pid: pid_t, cancellation: Cancellation, log: URL, report: URL,
                                  maxBytes: Int, timeLimit: TimeInterval, scratch: EPUBCheckScratch) throws -> Exit {
        let deadline = ProcessInfo.processInfo.systemUptime + timeLimit
        var failure: Error?
        var failureAt: TimeInterval?
        var termAt: TimeInterval?
        var killAt: TimeInterval?
        while true {
            let now = ProcessInfo.processInfo.systemUptime
            if failure == nil {
                if cancellation.isCancelled { failure = CancellationError() }
                else if !(now < deadline) { failure = EPUBCheckFailure.timedOut }
                else if oversized(report, maxBytes: maxBytes) || oversized(log, maxBytes: maxBytes) {
                    failure = EPUBCheckFailure.reportTooLarge
                }
                if failure != nil { failureAt = now }
            }
            switch poll(pid) {
            case .exited(let exit):
                // The PID is no longer ours. Never signal it after a reap.
                #if FOLIO_EPUBCHECK_TESTS
                testTrace("reaped pid=\(pid) status=\(exit.rawStatus)")
                #endif
                if let failure { throw failure }
                return exit
            case .noChild:
                // No longer an owned waitable child. In particular do not kill
                // a possibly reused PID, even if cancellation was requested.
                #if FOLIO_EPUBCHECK_TESTS
                testTrace("lost child pid=\(pid) ECHILD")
                #endif
                throw failure ?? EPUBCheckFailure.launchFailed
            case .interrupted:
                // Do not signal on an inconclusive poll. The next iteration
                // checks the deadline and retries waitpid with the same child.
                if let failureAt, now - failureAt >= termGrace + killGrace {
                    reapLater(pid, scratch: scratch)
                    throw failure ?? EPUBCheckFailure.launchFailed
                }
            case .failed(let error):
                // Unexpected waitpid failure: transfer sole ownership without
                // signalling based on an indeterminate child state.
                #if FOLIO_EPUBCHECK_TESTS
                testTrace("waitpid failed pid=\(pid) errno=\(error)")
                #endif
                reapLater(pid, scratch: scratch)
                throw failure ?? EPUBCheckFailure.launchFailed
            case .running:
                if let failure {
                    if termAt == nil {
                        // waitpid confirmed a direct, unreaped child. Its PID
                        // remains reserved even if it exits before kill().
                        signalChild(pid, SIGTERM)
                        termAt = now
                    } else if killAt == nil, now - termAt! >= termGrace {
                        signalChild(pid, SIGKILL)
                        killAt = now
                    } else if let killAt, now - killAt >= killGrace {
                        // SIGKILL normally makes the child immediately waitable.
                        // If the kernel is stalled, don't block the app forever:
                        // the background reaper exclusively owns the still-live
                        // child and scratch until waitpid confirms termination.
                        reapLater(pid, scratch: scratch)
                        throw failure
                    }
                }
            }
            Thread.sleep(forTimeInterval: pollDelay)
        }
    }

    private static func signalChild(_ pid: pid_t, _ signal: Int32) {
        #if FOLIO_EPUBCHECK_TESTS
        let result = kill(pid, signal)
        let error = result == 0 ? 0 : errno
        testTrace("\(signal == SIGTERM ? "terminate" : "kill") pid=\(pid) return=\(result) errno=\(error)")
        #else
        _ = kill(pid, signal)
        #endif
    }

    private static func reapLater(_ pid: pid_t, scratch: EPUBCheckScratch) {
        // Rare OS-error fallback. No blocking wait, no handoff back to caller,
        // and no removal of scratch or loss of wait ownership before reaping.
        reaperState.begin()
        scheduleReap(pid, scratch: scratch)
    }

    private static func scheduleReap(_ pid: pid_t, scratch: EPUBCheckScratch) {
        // Exactly one delayed poll for each handed-off child, no blocked
        // worker thread. Gate new launches while any such child is pending.
        reaper.asyncAfter(deadline: .now() + .seconds(1)) {
            switch poll(pid) {
            case .exited, .noChild:
                withExtendedLifetime(scratch) {}
                reaperState.finish()
            case .running:
                _ = kill(pid, SIGKILL)
                scheduleReap(pid, scratch: scratch)
            case .interrupted, .failed:
                scheduleReap(pid, scratch: scratch)
            }
        }
    }

    #if FOLIO_EPUBCHECK_TESTS
    private static func testTrace(_ text: String) {
        FileHandle.standardError.write(Data("EPUBCheck process CI: \(text)\n".utf8))
    }
    #endif
}
