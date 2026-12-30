import AppKit
import Combine
import Darwin
import Foundation
import SwiftUI

/// Compiled only into the disposable probe. Its model is supplied to the actual
/// LibraryView maintenance sheet: production starts its normal model work.
@MainActor
enum DuplicateModalProbeBridge {
    static let present = Notification.Name("FolioDuplicateModalProbe.present")
    static let model = DuplicateReviewModel()
    private static var started = false

    static func start(store: LibraryStore) {
        guard !started else { return }
        started = true
        Task { @MainActor in
            do {
                try await run(store)
                mark("PASS")
                exit(0)
            } catch {
                mark("FAIL: \(error.localizedDescription)")
                exit(1)
            }
        }
    }

    private static func mark(_ phase: String) {
        if let path = ProcessInfo.processInfo.environment["FOLIO_DUPLICATE_PROBE_PHASE"] {
            try? Data(phase.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
        }
        FileHandle.standardOutput.write(Data((phase + "\n").utf8))
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw FolioError.message(message) }
    }

    private static func wait(_ name: String, seconds: Double = 20, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() && Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        try require(condition(), "Timed out: \(name)")
    }

    private static func ax(_ window: NSWindow, point: NSPoint, tag: String) throws {
        mark("AX_BEGIN \(tag)")
        // Match the actual user's stack entry: NSApplication hit-test, not a
        // detached, test-only hosting view. Driver watchdog bounds graph loops.
        _ = NSApp.accessibilityHitTest(point)
        mark("AX_END \(tag)")
        try require(window.isVisible, "The synthetic sheet must remain visible after AX")
    }

    private static func capture(_ window: NSWindow, name: String) async {
        // WindowServer screenshots are supplementary evidence. A hosted
        // capture permission/tool failure must not hide the actual AX test.
        guard let folder = ProcessInfo.processInfo.environment["FOLIO_DUPLICATE_PROBE_CAPTURE"] else {
            FileHandle.standardOutput.write(Data(("CAPTURE_UNAVAILABLE \(name): no directory\n").utf8))
            return
        }
        let path = URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(name + ".png")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-o", "-l", String(window.windowNumber), path.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let deadline = Date().addingTimeInterval(8)
            while process.isRunning && Date() < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            if process.isRunning {
                process.terminate()
                throw FolioError.message("Synthetic window capture exceeded its deadline")
            }
            try require(process.terminationStatus == 0, "Synthetic window capture failed")
            let bytes = try Data(contentsOf: path)
            guard let image = NSBitmapImageRep(data: bytes),
                  image.pixelsWide > 200, image.pixelsHigh > 200 else {
                throw FolioError.message("Invalid synthetic window screenshot")
            }
            FileHandle.standardOutput.write(Data(("CAPTURE_PASS \(name) \(image.pixelsWide)x\(image.pixelsHigh)\n").utf8))
        } catch {
            // Only the test-owned capture path may be removed. Continue to AX.
            try? FileManager.default.removeItem(at: path)
            FileHandle.standardOutput.write(Data(("CAPTURE_UNAVAILABLE \(name): \(error.localizedDescription)\n").utf8))
        }
    }

    private static func point(_ window: NSWindow, fractionX: CGFloat, fromBottom: CGFloat) -> NSPoint {
        let rect = window.contentRect(forFrameRect: window.frame)
        return NSPoint(x: rect.minX + rect.width * fractionX, y: rect.minY + fromBottom)
    }

    private static func click(_ window: NSWindow, screen: NSPoint) throws {
        let local = window.convertFromScreen(NSRect(x: screen.x, y: screen.y, width: 1, height: 1)).origin
        // Deliver local NSEvents ONLY to our own fixture window; no CGEvent,
        // accessibility permission, global click, or interaction with a user app.
        for kind: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: kind, location: local, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else {
                throw FolioError.message("Cannot construct test mouse event")
            }
            window.sendEvent(event)
        }
    }

    private static func run(_ store: LibraryStore) async throws {
        guard Bundle.main.bundleIdentifier?.hasPrefix("com.zel0th.Folio.DuplicateModalProbe.") == true,
              ProcessInfo.processInfo.environment["FOLIO_DUPLICATE_PROBE_PHASE"] != nil else {
            throw FolioError.message("Refusing to run outside isolated probe bundle")
        }
        mark("CATALOG_BEGIN")
        try await wait("300-book fixture catalog", seconds: 35) { store.books.count == 300 && !store.isBusy }
        try require(UserDefaults.standard.integer(forKey: "folio.libraryViewStyle") == 2,
                    "Grouped cover view must be configured")
        store.selection = store.books[150].id
        try await Task.sleep(for: .milliseconds(400))
        guard let parent = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.attachedSheet == nil }) else {
            throw FolioError.message("Missing normal SwiftUI library window")
        }
        parent.makeKeyAndOrderFront(nil)
        try require(store.selection != nil, "Fixture inspector needs a selected book")
        mark("CATALOG_READY_300")
        NotificationCenter.default.post(name: present, object: nil)
        try await wait("actual SwiftUI attached sheet") { parent.attachedSheet != nil }
        guard let sheet = parent.attachedSheet else { throw FolioError.message("Missing real maintenance sheet") }
        mark("ATTACHED_SHEET")
        try await wait("duplicate scan finished", seconds: 35) { model.result != nil && !model.isScanning }
        try require(model.isCurrent && model.result?.totalRows == 0, "Expected a successful empty duplicate report")
        try await Task.sleep(for: .milliseconds(400))
        mark("EMPTY_READY")
        await capture(parent, name: "grouped-library-with-sheet")
        await capture(sheet, name: "empty-duplicate-sheet")
        let rect = sheet.contentRect(forFrameRect: sheet.frame)
        let center = NSPoint(x: rect.midX, y: rect.midY)
        let repeatPoint = point(sheet, fractionX: 0.10, fromBottom: 34)
        let closePoint = point(sheet, fractionX: 0.94, fromBottom: 34)
        try ax(sheet, point: center, tag: "empty-center")
        try ax(sheet, point: repeatPoint, tag: "repeat-button")
        try ax(sheet, point: closePoint, tag: "close-button")
        var sawRepeat = false
        let subscription = model.$isScanning.sink { if $0 { sawRepeat = true } }
        mark("REPEAT_BEGIN")
        try click(sheet, screen: repeatPoint)
        try await wait("repeat button starts another scan") { sawRepeat }
        try await wait("repeat scan completed", seconds: 35) {
            sawRepeat && model.isCurrent && !model.isScanning
        }
        subscription.cancel()
        try require(model.result?.totalRows == 0, "Repeat must return the same empty result")
        try await Task.sleep(for: .milliseconds(300))
        try ax(sheet, point: center, tag: "empty-after-repeat")
        mark("CLOSE_BEGIN")
        try click(sheet, screen: closePoint)
        try await wait("Close dismisses the real attached sheet") { parent.attachedSheet == nil }
        try require(store.books.count == 300 && store.selection != nil, "Library and selection must survive")
        try await Task.sleep(for: .milliseconds(300))
        // Main-thread event loop must advance after dismissal.
        await capture(parent, name: "library-after-close")
        mark("CLOSE_END")
    }
}
