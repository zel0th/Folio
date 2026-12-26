import Foundation
import Darwin
import FolioCore

private final class ProcessObservation: @unchecked Sendable {
    private let lock = NSLock()
    private var value: (pid_t, URL)?
    func record(_ pid: pid_t, _ scratch: URL) { lock.lock(); value = (pid, scratch); lock.unlock() }
    var snapshot: (pid_t, URL)? { lock.lock(); defer { lock.unlock() }; return value }
}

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
        func trace(_ phase: String, _ stage: String) {
            FileHandle.standardError.write(Data("\(phase) EPUBCheck regression: \(stage)\n".utf8))
        }
        trace("START", "valid Russian-locale fixture")
        let good = try await runner.check(valid, locale: "ru")
        expect(good.summary.checkerVersion == "5.4.0", "exact bundled version")
        expect(good.summary.nFatal == 0 && good.summary.nError == 0, "valid EPUB passes standard validator")
        try expect(Data(contentsOf: valid) == before, "valid file unchanged")
        trace("PASS", "valid Russian-locale fixture")
        trace("START", "corrupt English-locale fixture")
        let bad = try await runner.check(invalid, locale: "en")
        expect(bad.summary.nError + bad.summary.nFatal > 0 && !bad.messages.isEmpty, "corrupt ZIP yields actual validator errors, not success or generic failure")
        expect(bad.messages.contains { $0.ID == "PKG-003" || $0.ID == "PKG-008" }, "standard diagnostic code")
        try expect(Data(contentsOf: invalid) == invalidBefore, "invalid file unchanged")
        trace("PASS", "corrupt English-locale fixture")
        trace("START", "missing runtime")
        do {
            _ = try await EPUBCheckRunner(resources: root).check(valid, locale: "en")
            fatalError("Missing runtime incorrectly passed")
        } catch EPUBCheckFailure.missingTools { checks += 1 }
        trace("PASS", "missing runtime")
        trace("START", "zero timeout on bundled validator")
        do {
            _ = try await EPUBCheckRunner(resources: resources, timeLimit: 0).check(valid, locale: "en")
            fatalError("Timeout incorrectly passed")
        } catch EPUBCheckFailure.timedOut { checks += 1 }
        trace("PASS", "zero timeout on bundled validator")
        trace("START", "cancellation of bundled validator")
        let work = Task.detached { try await runner.check(valid, locale: "en") }
        try await Task.sleep(nanoseconds: 150_000_000)
        work.cancel()
        do { _ = try await work.value; fatalError("Cancelled validator published success") }
        catch is CancellationError { checks += 1 }
        trace("PASS", "cancellation of bundled validator")

        // Deliberately stubborn synthetic executable through the *same* runner
        // entry point, sandbox, spawn and cleanup. exec preserves its PID and
        // ignored SIGTERM disposition; no child or network/persistent write.
        let faultResources = root.appendingPathComponent("FaultResources")
        let fault = faultResources.appendingPathComponent("EPUBCheck/bin/epubcheck")
        try FileManager.default.createDirectory(at: fault.deletingLastPathComponent(), withIntermediateDirectories: true)
        func installFault(_ body: String) throws {
            try Data(("#!/bin/sh\n" + body + "\n").utf8).write(to: fault)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fault.path)
        }
        try installFault("trap '' TERM\n: > \"$TMPDIR/ready\"\nexec /bin/sleep 120")
        // Confirm that both timeout and cancellation wait for a normal reap
        // even if the child needs SIGKILL. waitpid(ECHILD) checks ownership;
        // never signal the observed PID after the runner has returned.
        func expectReaped(_ observation: ProcessObservation) async throws {
            guard let (pid, scratch) = observation.snapshot else { fatalError("Validator did not spawn") }
            var status: Int32 = 0
            let result = waitpid(pid, &status, WNOHANG)
            expect(result == -1 && errno == ECHILD, "owned validator child was reaped before return")
            for _ in 0..<40 where FileManager.default.fileExists(atPath: scratch.path) {
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            expect(!FileManager.default.fileExists(atPath: scratch.path), "private scratch reclaimed after child reap")
        }
        func awaitReady(_ observation: ProcessObservation) async throws {
            for _ in 0..<250 {
                if let (_, scratch) = observation.snapshot,
                   FileManager.default.fileExists(atPath: scratch.appendingPathComponent("ready").path) { return }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            fatalError("Stubborn synthetic validator did not start")
        }
        trace("START", "forced timeout of TERM-resistant sandboxed validator")
        let timeoutObservation = ProcessObservation()
        var timeoutRunner = EPUBCheckRunner(resources: faultResources, timeLimit: 2)
        timeoutRunner.testProcessStarted = { timeoutObservation.record($0, $1) }
        let timeoutStart = ProcessInfo.processInfo.systemUptime
        let timeoutFixture = timeoutRunner
        let timeoutWork = Task.detached { try await timeoutFixture.check(valid, locale: "en") }
        try await awaitReady(timeoutObservation)
        do { _ = try await timeoutWork.value; fatalError("Synthetic hang incorrectly passed") }
        catch EPUBCheckFailure.timedOut { checks += 1 }
        expect(ProcessInfo.processInfo.systemUptime - timeoutStart < 7, "forced timeout and cleanup are bounded")
        try await expectReaped(timeoutObservation)
        trace("PASS", "forced timeout of TERM-resistant sandboxed validator")

        trace("START", "forced cancellation of TERM-resistant sandboxed validator")
        let cancelObservation = ProcessObservation()
        var cancelRunner = EPUBCheckRunner(resources: faultResources)
        cancelRunner.testProcessStarted = { cancelObservation.record($0, $1) }
        let cancellationFixture = cancelRunner
        let stubbornWork = Task.detached { try await cancellationFixture.check(valid, locale: "en") }
        try await awaitReady(cancelObservation)
        let cancelStart = ProcessInfo.processInfo.systemUptime
        stubbornWork.cancel()
        do { _ = try await stubbornWork.value; fatalError("Synthetic cancellation published success") }
        catch is CancellationError { checks += 1 }
        expect(ProcessInfo.processInfo.systemUptime - cancelStart < 5, "forced cancellation and cleanup are bounded")
        try await expectReaped(cancelObservation)
        trace("PASS", "forced cancellation of TERM-resistant sandboxed validator")

        trace("START", "oversized output from sandboxed validator")
        try installFault("exec /bin/dd if=/dev/zero bs=1048576 count=17")
        let oversizedObservation = ProcessObservation()
        var oversizedRunner = EPUBCheckRunner(resources: faultResources, timeLimit: 10)
        oversizedRunner.testProcessStarted = { oversizedObservation.record($0, $1) }
        do { _ = try await oversizedRunner.check(valid, locale: "en"); fatalError("Oversized output incorrectly passed") }
        catch EPUBCheckFailure.reportTooLarge { checks += 1 }
        try await expectReaped(oversizedObservation)
        trace("PASS", "oversized output from sandboxed validator")

        trace("START", "cancellation before validator launch")
        let preObservation = ProcessObservation()
        var preRunner = EPUBCheckRunner(resources: faultResources)
        preRunner.testProcessStarted = { preObservation.record($0, $1) }
        let preFixture = preRunner
        let preCancelled = Task.detached {
            while !Task.isCancelled { await Task.yield() }
            return try await preFixture.check(valid, locale: "en")
        }
        preCancelled.cancel()
        do { _ = try await preCancelled.value; fatalError("Pre-cancelled validator launched") }
        catch is CancellationError { checks += 1 }
        expect(preObservation.snapshot == nil, "pre-cancelled request does not spawn")
        trace("PASS", "cancellation before validator launch")

        trace("START", "overlapping validation and cancellation")
        try installFault("trap '' TERM\n: > \"$TMPDIR/ready\"\nexec /bin/sleep 120")
        let overlapObservation = ProcessObservation()
        var overlapRunner = EPUBCheckRunner(resources: faultResources)
        overlapRunner.testProcessStarted = { overlapObservation.record($0, $1) }
        let overlapFixture = overlapRunner
        let previousWork = Task.detached { try await overlapFixture.check(valid, locale: "en") }
        try await awaitReady(overlapObservation)
        let newWork = Task.detached { try await runner.check(invalid, locale: "en") }
        previousWork.cancel()
        do { _ = try await previousWork.value; fatalError("Old validator published success") }
        catch is CancellationError { checks += 1 }
        try await expectReaped(overlapObservation)
        let newReport = try await newWork.value
        expect(newReport.url == invalid && newReport.summary.nError + newReport.summary.nFatal > 0,
               "cancelling old child does not affect the new validator")
        trace("PASS", "overlapping validation and cancellation")

        func settle(_ model: EPUBCheckModel) async throws {
            for _ in 0..<1500 {
                if !model.isRunning { break }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        let model = EPUBCheckModel(runner: runner)
        // The user can press the button before the view's selection task runs.
        trace("START", "model first validation")
        model.start(for: valid, locale: "en")
        expect(model.isRunning && model.result == nil, "explicit progress without prior selection")
        try await settle(model)
        expect(!model.isRunning && model.result?.url == valid && model.lastCheckedAt != nil, "first check completed")
        trace("PASS", "model first validation")
        let first = model.lastCheckedAt!
        trace("START", "model repeat validation")
        model.start(for: valid, locale: "ru")
        expect(model.isRunning && model.result == nil && model.lastCheckedAt == nil, "same book starts again")
        try await settle(model)
        expect(!model.isRunning && model.result?.url == valid && model.lastCheckedAt.map { $0 > first } == true, "repeat publishes new timestamp")
        trace("PASS", "model repeat validation")
        let second = model.lastCheckedAt!
        trace("START", "model changes selected book during validation")
        model.start(for: valid, locale: "en")
        expect(model.isRunning, "third click starts")
        model.start(for: invalid, locale: "en")
        try await settle(model)
        expect(!model.isRunning && model.result?.url == invalid && model.lastCheckedAt.map { $0 > second } == true, "only new selected book receives report")
        trace("PASS", "model changes selected book during validation")
        // A fresh instance, as on restart/reopen, must not depend on old view state.
        trace("START", "model first validation after reopen")
        let reopened = EPUBCheckModel(runner: runner)
        reopened.start(for: invalid, locale: "ru")
        expect(reopened.isRunning, "fresh instance starts directly from book URL")
        try await settle(reopened)
        expect(reopened.result?.url == invalid && reopened.lastCheckedAt != nil, "fresh instance publishes report")
        trace("PASS", "model first validation after reopen")
        trace("START", "model repeat validation after reopen")
        reopened.start(for: invalid, locale: "en")
        expect(reopened.isRunning && reopened.result == nil, "reopen repeat starts")
        try await settle(reopened)
        expect(reopened.result?.url == invalid && reopened.lastCheckedAt != nil, "reopen repeat completes")
        trace("PASS", "model repeat validation after reopen")
        trace("START", "file stamp invalidation")
        try Data("changed bytes".utf8).write(to: invalid)
        model.refresh()
        expect(model.result == nil && model.needsRecheck, "modified book invalidates EPUBCheck result")
        try expect(Data(contentsOf: valid) == before, "source book preserved throughout")
        trace("PASS", "file stamp invalidation")
        print("PASS: \(checks) native bundled EPUBCheck checks")
    }
}
