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

    private static func attribute(_ object: NSObject, _ name: String) -> String {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector),
              let result = object.perform(selector)?.takeUnretainedValue() else { return "" }
        return (result as? String) ?? ""
    }

    private static func ax(_ window: NSWindow, point: NSPoint, tag: String,
                           role: String, label: String, identifier: String = "") throws -> Bool {
        mark("AX_BEGIN \(tag)")
        let hit = NSApp.accessibilityHitTest(point) as? NSObject
        var node = hit
        var matched = false
        var details: [[String: String]] = []
        // The point came from the external descendant's actual AX frame.
        // A status hit may still resolve to a containing group. Record,
        // never treat that as a verified leaf.
        for _ in 0..<4 {
            guard let object = node else { break }
            let info = ["role":attribute(object,"accessibilityRole"),
                        "identifier":attribute(object,"accessibilityIdentifier"),
                        "label":attribute(object,"accessibilityLabel"),
                        "title":attribute(object,"accessibilityTitle"),
                        "value":attribute(object,"accessibilityValue")]
            details.append(info)
            let textMatches = [info["label"], info["title"], info["value"]].compactMap { $0 }.contains(label)
            let idMatches = !identifier.isEmpty && info["identifier"] == identifier
            if info["role"] == role && (textMatches || idMatches) { matched = true; break }
            let selector = NSSelectorFromString("accessibilityParent")
            node = object.responds(to: selector) ? object.perform(selector)?.takeUnretainedValue() as? NSObject : nil
        }
        mark("AX_END \(tag)")
        try require(window.isVisible, "The synthetic sheet must remain visible after AX")
        let diagnostic = try JSONSerialization.data(withJSONObject: details, options: [.sortedKeys])
        FileHandle.standardOutput.write(Data(("AX_TARGET \(tag) verified=\(matched) " + String(decoding: diagnostic, as: UTF8.self) + "\n").utf8))
        return matched
    }

    private static func external(_ targets: [[String: Any]], pass: Int) async throws -> [String: Any] {
        guard let directory = ProcessInfo.processInfo.environment["FOLIO_DUPLICATE_EXTERNAL_AX"],
              let bundle = Bundle.main.bundleIdentifier else { throw FolioError.message("Missing isolated external AX root") }
        let root = URL(fileURLWithPath: directory, isDirectory: true)
        let request = root.appendingPathComponent("request-\(pass).json")
        let response = root.appendingPathComponent("response-\(pass).json")
        let heartbeat = root.appendingPathComponent("heartbeat")
        let value: [String: Any] = ["pid":Int(getpid()), "bundle":bundle, "targets":targets]
        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]).write(to: request, options: .atomic)
        mark("EXTERNAL_WAIT \(pass)")
        let deadline = Date().addingTimeInterval(25)
        while !FileManager.default.fileExists(atPath: response.path) && Date() < deadline {
            try Data(String(Date().timeIntervalSince1970).utf8).write(to: heartbeat, options: .atomic)
            try await Task.sleep(for: .milliseconds(150))
        }
        try require(FileManager.default.fileExists(atPath: response.path), "External AX runner response missing")
        let bytes = try Data(contentsOf: response)
        let result = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] ?? [:]
        FileHandle.standardOutput.write(Data(("EXTERNAL_RESULT " + String(decoding:bytes,as:UTF8.self) + "\n").utf8))
        return result
    }

    private static func pointFromFrame(_ result: [String: Any], tag: String) -> NSPoint? {
        guard let row = (result["targets"] as? [[String:Any]])?.first(where: { $0["tag"] as? String == tag }),
              row["discovered"] as? Bool == true,
              let frame = row["frame"] as? [String:Double],
              let x = frame["x"], let y = frame["y"], let w = frame["width"], let h = frame["height"],
              w > 0, h > 0, let primary = NSScreen.screens.first else { return nil }
        let quartz = CGDisplayBounds(CGMainDisplayID())
        return NSPoint(x: CGFloat(x+w/2)-quartz.minX+primary.frame.minX,
                       y: primary.frame.maxY-(CGFloat(y+h/2)-quartz.minY))
    }

    private static func inspect(_ sheet: NSWindow, result: [String:Any], targets: [[String:Any]]) throws -> [String:NSPoint] {
        var points: [String:NSPoint] = [:]
        for target in targets {
            guard let tag=target["tag"] as? String, let role=target["role"] as? String,
                  let label=target["label"] as? String, let identifier=target["identifier"] as? String else { continue }
            guard let point=pointFromFrame(result,tag:tag) else {
                FileHandle.standardOutput.write(Data(("AX_TARGET \(tag) verified=false no_exact_descendant_frame\n").utf8))
                continue
            }
            let sheetRect = sheet.contentRect(forFrameRect: sheet.frame)
            guard sheetRect.contains(point) else {
                FileHandle.standardOutput.write(Data(("AX_TARGET \(tag) verified=false frame_outside_sheet\n").utf8))
                continue
            }
            points[tag]=point
            _ = try ax(sheet,point:point,tag:tag,role:role,label:label,identifier:identifier)
        }
        return points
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
        try require(window.isVisible && NSApp.windows.contains(where:{$0===window}), "Refuse to click a non-fixture window")
        let local = window.convertFromScreen(NSRect(x: screen.x, y: screen.y, width: 1, height: 1)).origin
        // Deliver local NSEvents ONLY to our own fixture window; no CGEvent,
        // accessibility permission, global click, or interaction with a user app.
        for kind: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: kind, location: local, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: kind == .leftMouseDown ? 1 : 2, clickCount: 1, pressure: kind == .leftMouseDown ? 1 : 0) else {
                throw FolioError.message("Cannot construct test mouse event")
            }
            // Queue both events for this app-owned window so AppKit's button
            // tracking loop can consume mouse-up without blocking the test.
            NSApp.postEvent(event, atStart:false)
            FileHandle.standardOutput.write(Data(("POINTER_QUEUED \(kind.rawValue) window=\(window.windowNumber) local=\(local)\n").utf8))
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
        let desiredWidth = Double(ProcessInfo.processInfo.environment["FOLIO_DUPLICATE_WINDOW_WIDTH"] ?? "") ?? 1710
        let desiredHeight = Double(ProcessInfo.processInfo.environment["FOLIO_DUPLICATE_WINDOW_HEIGHT"] ?? "") ?? 1072
        if let screen = parent.screen ?? NSScreen.main {
            let visible = screen.visibleFrame
            let width = min(CGFloat(desiredWidth), visible.width), height = min(CGFloat(desiredHeight), visible.height)
            parent.setFrame(NSRect(x: visible.midX-width/2, y: visible.midY-height/2, width: width, height: height), display: true)
            try await Task.sleep(for: .milliseconds(350))
            FileHandle.standardOutput.write(Data(("GEOMETRY_REQUEST \(desiredWidth)x\(desiredHeight) ACTUAL \(parent.frame) SCREEN \(visible) SCALE \(parent.backingScaleFactor) LOCALE \(AppPreferences.shared.locale.identifier)\n").utf8))
        }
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
        FileHandle.standardOutput.write(Data(("SHEET_GEOMETRY \(sheet.frame) SCALE \(sheet.backingScaleFactor)\n").utf8))
        let targets: [[String: Any]] = [
            ["tag":"empty-status", "role":"AXStaticText", "label":L("Дубликаты не найдены"), "identifier":""],
            ["tag":"repeat-button", "role":"AXButton", "label":L("Повторить поиск"), "identifier":"duplicate-scan-retry"],
            ["tag":"close-button", "role":"AXButton", "label":L("Закрыть"), "identifier":"duplicate-scan-close"]
        ]
        // The public AX client discovers sheet descendants and hits their actual
        // AX frames FIRST. In-process role mismatch cannot suppress it.
        var activeTargets=targets
        var result=try await external(activeTargets,pass:1)
        var points=try inspect(sheet,result:result,targets:activeTargets)
        // The real report occurs on Repeat, not on initial scan. Exercise
        // three genuine local pointer-event cycles and verify exact AX leaves
        // before and after each, with no global events or owner data.
        for pass in 1...3 {
            let retryTag=pass==1 ? "repeat-button" : "repeat-after-\(pass-1)"
            guard let repeatPoint=points[retryTag] else {
                throw FolioError.message("AX_DISCOVERY_MISSING repeat-button; no assumed click")
            }
            try await Task.sleep(for:.milliseconds(250))
            var sawRepeat=false
            let subscription=model.$isScanning.sink{if $0{sawRepeat=true}}
            mark("REPEAT_BEGIN \(pass)")
            try click(sheet,screen:repeatPoint)
            try await wait("repeat button starts another scan"){sawRepeat}
            try await wait("repeat scan completed",seconds:35){sawRepeat && model.isCurrent && !model.isScanning}
            subscription.cancel()
            try require(model.result?.totalRows==0,"Repeat must return same empty result")
            try await Task.sleep(for:.milliseconds(300))
            activeTargets=[
                ["tag":"empty-after-\(pass)","role":"AXStaticText","label":L("Дубликаты не найдены"),"identifier":""],
                ["tag":"repeat-after-\(pass)","role":"AXButton","label":L("Повторить поиск"),"identifier":"duplicate-scan-retry"],
                ["tag":"close-after-\(pass)","role":"AXButton","label":L("Закрыть"),"identifier":"duplicate-scan-close"]
            ]
            result=try await external(activeTargets,pass:pass+1)
            points=try inspect(sheet,result:result,targets:activeTargets)
            mark("REPEAT_END \(pass)")
        }
        guard let closePoint=points["close-after-3"] else {
            throw FolioError.message("AX_DISCOVERY_MISSING close-button; no assumed click")
        }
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
