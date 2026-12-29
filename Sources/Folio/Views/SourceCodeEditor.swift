import SwiftUI
import AppKit

struct SourceJump: Equatable {
    let id = UUID()
    let line: Int
    let column: Int?
    var diagnostic = false
}

/// Source editing with native search/undo. The ruler, current line and pairing
/// are display-only: no source change, no persistent selection attributes.
struct SourceCodeEditor: NSViewRepresentable {
    @Binding var text: String
    var language: String = ""
    var theme: String = "auto"
    var jumpLine: Int?
    var jumpColumn: Int?
    var jump: SourceJump?
    var diagnostics: [SourceDiagnostic] = []
    var onCursor: (SourceCursor) -> Void = { _ in }
    var onDiagnostic: (SourceDiagnostic) -> Bool = { _ in false }
    var onInitialJump: () -> Void = {}
    @Environment(\.colorScheme) private var colorScheme

    init(text: Binding<String>, language: String = "", theme: String = "auto", jumpLine: Int? = nil, jumpColumn: Int? = nil,
         jump: SourceJump? = nil, diagnostics: [SourceDiagnostic] = [], onCursor: @escaping (SourceCursor) -> Void = { _ in },
         onDiagnostic: @escaping (SourceDiagnostic) -> Bool = { _ in false }, onInitialJump: @escaping () -> Void = {}) {
        _text = text
        self.language = language
        self.theme = theme
        self.jumpLine = jumpLine
        self.jumpColumn = jumpColumn
        self.jump = jump
        self.diagnostics = diagnostics
        self.onCursor = onCursor
        self.onDiagnostic = onDiagnostic
        self.onInitialJump = onInitialJump
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> SourceEditorContainer {
        // Keep the gutter a sibling of the native scroll view, not an
        // NSRulerView: native ruler tiling obscured the entire document in
        // macOS 27, while the same scroll view without its ruler drew normally.
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 480, height: 320))
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        scroll.contentView.automaticallyAdjustsContentInsets = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        // Explicit TextKit 1 stack avoids mixing layout-manager coordinates and
        // TextKit 2 fragments. Native editing/undo/find remains NSTextView.
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let editor = SourceTextView(frame: NSRect(origin: .zero, size: scroll.contentSize), textContainer: container)
        editor.ownedStorage = storage
        editor.isRichText = false
        editor.isEditable = true
        editor.isSelectable = true
        editor.allowsUndo = true
        editor.usesFindBar = true
        editor.isIncrementalSearchingEnabled = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.isAutomaticDataDetectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.smartInsertDeleteEnabled = false
        editor.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        editor.textContainerInset = NSSize(width: 14, height: 14)
        editor.minSize = NSSize(width: 0, height: 0)
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = true
        editor.autoresizingMask = [.width]
        editor.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.widthTracksTextView = false
        editor.string = text
        editor.setAccessibilityLabel(L("Исходный код EPUB"))
        scroll.documentView = editor
        let coordinator = context.coordinator
        coordinator.editor = editor
        coordinator.lineIndex.rebuild(editor.string as NSString)
        editor.lineIndex = coordinator.lineIndex
        editor.delegate = coordinator
        storage.delegate = coordinator
        let ruler = SourceLineRuler(frame: .zero)
        ruler.editor = editor
        ruler.lineIndex = coordinator.lineIndex
        ruler.clicked = { [weak coordinator] diagnostic in coordinator?.chooseDiagnostic(diagnostic) }
        ruler.setAccessibilityLabel(L("Номера строк"))
        let host = SourceEditorContainer(scroll: scroll, gutter: ruler)
        coordinator.gutter = ruler
        scroll.contentView.postsBoundsChangedNotifications = true
        coordinator.scrollObservation = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak ruler] _ in
            DispatchQueue.main.async { ruler?.needsDisplay = true }
        }
        editor.appearanceDidChange = { [weak coordinator, weak editor] in
            guard let editor else { return }
            coordinator?.dark = editor.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            coordinator?.scheduleHighlight(immediate: true)
        }
        coordinator.onCursor = onCursor
        coordinator.onDiagnostic = onDiagnostic
        coordinator.setDiagnostics(diagnostics)
        coordinator.configure(language: language, theme: theme, dark: colorScheme == .dark)
        coordinator.updateCursor()
        if let line = jumpLine {
            DispatchQueue.main.async { [weak coordinator] in
                guard let coordinator, coordinator.editor != nil else { return }
                _ = coordinator.navigate(SourceJump(line: line, column: jumpColumn, diagnostic: true))
                onInitialJump()
            }
        }
        return host
    }

    func updateNSView(_ host: SourceEditorContainer, context: Context) {
        let scroll = host.scroll
        let coordinator = context.coordinator
        coordinator.text = $text
        coordinator.onCursor = onCursor
        coordinator.onDiagnostic = onDiagnostic
        guard let editor = scroll.documentView as? SourceTextView else { return }
        if editor.string != text {
            let selection = editor.selectedRange()
            coordinator.invalidatePairs()
            coordinator.applyingAttributes = true
            editor.string = text
            coordinator.lineIndex.rebuild(text as NSString)
            editor.setSelectedRange(NSRange(location: min(selection.location, (text as NSString).length), length: 0))
            coordinator.applyingAttributes = false
            coordinator.indexedEdit = false
            coordinator.scheduleHighlight(immediate: true)
            coordinator.updateCursor()
        }
        coordinator.setDiagnostics(diagnostics)
        editor.setAccessibilityLabel(L("Исходный код EPUB"))
        coordinator.configure(language: language, theme: theme, dark: colorScheme == .dark)
        if let jump, coordinator.lastJumpID != jump.id {
            coordinator.lastJumpID = jump.id
            DispatchQueue.main.async { [weak coordinator] in _ = coordinator?.navigate(jump) }
        }
    }

    static func dismantleNSView(_ host: SourceEditorContainer, coordinator: Coordinator) {
        let scroll = host.scroll
        coordinator.pending?.cancel()
        coordinator.generation += 1
        coordinator.cursorGeneration += 1
        if let observation = coordinator.scrollObservation { NotificationCenter.default.removeObserver(observation) }
        coordinator.scrollObservation = nil
        if let editor = scroll.documentView as? SourceTextView {
            editor.appearanceDidChange = nil
            editor.textStorage?.delegate = nil
        }
        coordinator.editor = nil
    }

    final class SourceTextView: NSTextView {
        var appearanceDidChange: (() -> Void)?
        var ownedStorage: NSTextStorage?
        weak var lineIndex: SourceLineIndex?
        var activeLine = 1
        var activeLineColor = NSColor.secondaryLabelColor.withAlphaComponent(0.08)
        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            appearanceDidChange?()
        }

        // TextKit fragment geometry shared by the ruler and active-line fill.
        // Includes the extra line fragment for an empty document/trailing newline.
        func fragmentRect(forLine line: Int) -> NSRect? {
            guard let offset = lineIndex?.start(of: line), let layoutManager, textContainer != nil else { return nil }
            let origin = textContainerOrigin
            var fragment: NSRect
            if offset == (textStorage?.length ?? 0) {
                fragment = layoutManager.extraLineFragmentRect
                if fragment.height <= 0 {
                    let height = layoutManager.defaultLineHeight(for: font ?? .monospacedSystemFont(ofSize: 13, weight: .regular))
                    let y: CGFloat = offset > 0 ? layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: offset - 1), effectiveRange: nil).maxY : 0
                    fragment = NSRect(x: 0, y: y, width: max(bounds.width, 1), height: height)
                }
            } else {
                let glyph = layoutManager.glyphIndexForCharacter(at: offset)
                fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            }
            return fragment.offsetBy(dx: origin.x, dy: origin.y)
        }

        override func drawBackground(in rect: NSRect) {
            super.drawBackground(in: rect)
            guard let fragment = fragmentRect(forLine: activeLine) else { return }
            let fill = NSRect(x: rect.minX, y: fragment.minY, width: rect.width, height: fragment.height)
            let clipped = rect.intersection(fill)
            guard !clipped.isEmpty else { return }
            activeLineColor.setFill()
            clipped.fill()
        }
    }

    /// A fixed, non-scrolling sibling gutter. The native NSScrollView tiles
    /// only its clip and scrollers; it never includes an NSRulerView.
    final class SourceEditorContainer: NSView {
        let scroll: NSScrollView
        let gutter: SourceLineRuler
        var showsGutter = true {
            didSet {
                gutter.isHidden = !showsGutter
                needsLayout = true
            }
        }

        init(scroll: NSScrollView, gutter: SourceLineRuler) {
            self.scroll = scroll
            self.gutter = gutter
            super.init(frame: NSRect(x: 0, y: 0, width: 480, height: 320))
            addSubview(scroll)
            addSubview(gutter)
            gutter.clipsToBounds = true
            gutter.widthDidChange = { [weak self] in self?.needsLayout = true }
            needsLayout = true
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func layout() {
            super.layout()
            let width = showsGutter ? min(gutter.ruleThickness, max(0, bounds.width - 1)) : 0
            scroll.frame = NSRect(x: bounds.minX + width, y: bounds.minY,
                                  width: max(0, bounds.width - width), height: bounds.height)
            gutter.frame = NSRect(x: bounds.minX, y: bounds.minY, width: width, height: bounds.height)
            gutter.needsDisplay = true
        }
    }

    final class SourceLineRuler: NSView {
        private(set) var ruleThickness: CGFloat = 51
        var widthDidChange: (() -> Void)?
        weak var editor: SourceTextView?
        weak var lineIndex: SourceLineIndex?
        var foreground = NSColor.labelColor
        var background = NSColor.textBackgroundColor
        var clicked: ((SourceDiagnostic) -> Void)?
        private var byLine: [Int: [SourceDiagnostic]] = [:]
        var diagnosticCount: Int { byLine.values.reduce(0) { $0 + $1.count } }
        func visibleLineRect(line: Int) -> NSRect? { rows.first(where: { $0.line == line })?.frame }
        func visibleMarkerRect(line: Int) -> NSRect? { byLine[line]?.isEmpty == false ? visibleLineRect(line: line) : nil }
        private var rows: [(frame: NSRect, line: Int)] = []
        private let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)

        override var isFlipped: Bool { true }
        func updateWidth() {
            let digits = max(3, String(lineIndex?.lineCount ?? 1).count)
            let newWidth = CGFloat(digits) * 7 + 30
            if ruleThickness != newWidth {
                ruleThickness = newWidth
                widthDidChange?()
            }
            needsDisplay = true
        }
        func updateDiagnostics(_ diagnostics: [SourceDiagnostic]) {
            byLine = Dictionary(grouping: diagnostics, by: \.line)
            needsDisplay = true
        }

        override func draw(_ rect: NSRect) {
            // Since macOS 14, NSView's dirty rectangle may extend beyond
            // its bounds. Never allow a gutter repaint to cover the editor.
            let dirty = rect.intersection(bounds)
            guard !dirty.isEmpty else { return }
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSBezierPath(rect: bounds).addClip()
            (background.blended(withFraction: 0.045, of: foreground) ?? background).setFill()
            dirty.fill()
            rows.removeAll(keepingCapacity: true)
            guard let editor, let lineIndex, let manager = editor.layoutManager, let container = editor.textContainer else { return }
            let visible = editor.visibleRect
            let viewport = convert(visible, from: editor)
            let origin = editor.textContainerOrigin
            let band = NSRect(x: 0, y: max(0, visible.minY - origin.y), width: max(1, editor.bounds.width), height: visible.height + 28)
            let glyphs = manager.glyphRange(forBoundingRect: band, in: container)
            let characters = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            let first = lineIndex.lineNumber(at: characters.location)
            let last = min(lineIndex.lineCount, lineIndex.lineNumber(at: NSMaxRange(characters)) + 1)
            guard last >= first else { return }
            for line in first...last {
                guard let fragment = editor.fragmentRect(forLine: line) else { continue }
                let y = convert(NSPoint(x: 0, y: fragment.minY), from: editor).y
                let frame = NSRect(x: 0, y: y, width: bounds.width, height: fragment.height)
                guard frame.intersects(bounds), frame.maxY > viewport.minY, frame.minY < viewport.maxY else { continue }
                rows.append((frame, line))
                if line == editor.activeLine {
                    foreground.withAlphaComponent(0.075).setFill()
                    frame.fill()
                }
                let style: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: foreground.withAlphaComponent(line == editor.activeLine ? 1 : 0.56)]
                let label = String(line) as NSString
                let size = label.size(withAttributes: style)
                label.draw(at: NSPoint(x: bounds.maxX - size.width - 8, y: frame.midY - size.height / 2), withAttributes: style)
                if let findings = byLine[line], !findings.isEmpty {
                    let critical = findings.contains(where: \.critical)
                    let color = critical ? NSColor.systemRed : NSColor.systemOrange
                    color.setFill()
                    let dot = NSRect(x: 8, y: frame.midY - 5, width: 10, height: 10)
                    NSBezierPath(ovalIn: dot).fill()
                    let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 9, weight: .bold), .foregroundColor: NSColor.white]
                    let mark = (critical ? "!" : "•") as NSString
                    let size = mark.size(withAttributes: attrs)
                    mark.draw(at: NSPoint(x: dot.midX - size.width / 2, y: dot.midY - size.height / 2), withAttributes: attrs)
                }
            }
            foreground.withAlphaComponent(0.13).setFill()
            NSRect(x: bounds.maxX - 1, y: dirty.minY, width: 1, height: dirty.height).fill()
        }

        override func mouseDown(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            guard let row = rows.first(where: { $0.frame.contains(point) }),
                  let findings = byLine[row.line], !findings.isEmpty else { return }
            if findings.count == 1, let diagnostic = findings.first { clicked?(diagnostic); return }
            let menu = NSMenu(title: L("Замечания EPUBCheck"))
            for finding in findings {
                let item = NSMenuItem(title: "\(finding.code) · \(finding.severity) · \(String(finding.message.prefix(120)))", action: #selector(choose(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = finding.id
                menu.addItem(item)
            }
            selectedFindings = findings
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }
        private var selectedFindings: [SourceDiagnostic] = []
        @objc private func choose(_ sender: NSMenuItem) {
            guard let id = sender.representedObject as? String, let finding = selectedFindings.first(where: { $0.id == id }) else { return }
            clicked?(finding)
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
        var text: Binding<String>
        weak var editor: SourceTextView?
        weak var gutter: SourceLineRuler?
        let lineIndex = SourceLineIndex("" as NSString)
        var scrollObservation: NSObjectProtocol?
        var language = ""
        var theme = "auto"
        var dark = false
        var configured = false
        var generation = 0
        var cursorGeneration = 0
        var pending: DispatchWorkItem?
        var applyingAttributes = false
        var lastJumpID: UUID?
        var onCursor: (SourceCursor) -> Void = { _ in }
        var onDiagnostic: (SourceDiagnostic) -> Bool = { _ in false }
        private var appliedPaletteKey = ""
        private let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        private var pairIndex = SourcePairIndex()
        private var highlightedPair: SourcePair?
        private var lastCursor: SourceCursor?
        private var diagnostics: [SourceDiagnostic] = []
        var indexedEdit = false

        init(text: Binding<String>) { self.text = text }

        func configure(language: String, theme: String, dark: Bool) {
            guard !configured || self.language != language || self.theme != theme || self.dark != dark else { return }
            configured = true
            if self.language != language { invalidatePairs() }
            self.language = language
            self.theme = theme
            self.dark = dark
            scheduleHighlight(immediate: true)
        }

        func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions, range editedRange: NSRange, changeInLength delta: Int) {
            guard editedMask.contains(.editedCharacters) else { return }
            lineIndex.edited(textStorage.string as NSString, range: editedRange, delta: delta)
            indexedEdit = true
        }

        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
            if !applyingAttributes { invalidatePairs() }
            return true
        }

        func textDidChange(_ notification: Notification) {
            guard !applyingAttributes, let editor = notification.object as? SourceTextView else { return }
            if !indexedEdit { lineIndex.rebuild(editor.string as NSString) }
            indexedEdit = false
            invalidatePairs()
            // The first user edit immediately invalidates saved EPUBCheck locations.
            setDiagnostics([])
            text.wrappedValue = editor.string
            gutter?.updateWidth()
            updateCursor()
            scheduleHighlight(immediate: false)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !applyingAttributes else { return }
            updateCursor()
        }

        func setDiagnostics(_ value: [SourceDiagnostic]) {
            let filtered = value.filter { $0.line > 0 && $0.line <= lineIndex.lineCount }
            guard filtered != diagnostics else { return }
            diagnostics = filtered
            gutter?.updateDiagnostics(filtered)
        }

        func chooseDiagnostic(_ diagnostic: SourceDiagnostic) {
            guard diagnostics.contains(diagnostic), onDiagnostic(diagnostic) else { setDiagnostics([]); return }
            _ = navigate(SourceJump(line: diagnostic.line, column: diagnostic.column, diagnostic: true))
        }

        @discardableResult func navigate(_ jump: SourceJump) -> Bool {
            guard let editor else { return false }
            let source = editor.string as NSString
            let offset = jump.diagnostic
                ? lineIndex.diagnosticOffset(line: jump.line, column: jump.column, text: source)
                : lineIndex.offset(line: jump.line, column: jump.column ?? 1, text: source)
            guard let offset else { return false }
            let selection = NSRange(location: offset, length: 0)
            editor.setSelectedRange(selection)
            editor.scrollRangeToVisible(selection)
            editor.window?.makeFirstResponder(editor)
            updateCursor()
            return true
        }

        func updateCursor() {
            guard let editor else { return }
            let offset = min(editor.selectedRange().location, editor.textStorage?.length ?? 0)
            let cursor = lineIndex.cursor(at: offset, text: editor.string as NSString)
            editor.activeLine = cursor.line
            editor.needsDisplay = true
            gutter?.updateWidth()
            updatePair(at: offset)
            guard cursor != lastCursor else { return }
            lastCursor = cursor
            cursorGeneration += 1
            let ticket = cursorGeneration
            DispatchQueue.main.async { [weak self] in
                guard let self, self.cursorGeneration == ticket, self.editor != nil else { return }
                self.onCursor(cursor)
            }
        }

        func invalidatePairs() {
            pairIndex = SourcePairIndex()
            updatePair(at: -1)
        }

        private func updatePair(at offset: Int) {
            guard let editor, let layout = editor.layoutManager else { return }
            let pair = pairIndex.match(at: offset)
            guard pair != highlightedPair else { return }
            let length = editor.textStorage?.length ?? 0
            if let previous = highlightedPair {
                for range in [previous.first, previous.second] where NSMaxRange(range) <= length {
                    layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: range)
                }
            }
            highlightedPair = pair
            if let pair {
                let color = SyntaxPalette.resolved(theme, dark: dark).foreground.withAlphaComponent(0.22)
                for range in [pair.first, pair.second] where NSMaxRange(range) <= length {
                    layout.addTemporaryAttribute(.backgroundColor, value: color, forCharacterRange: range)
                }
            }
        }

        func scheduleHighlight(immediate: Bool) {
            pending?.cancel()
            generation += 1
            let requestedGeneration = generation
            let task = DispatchWorkItem { [weak self] in
                guard let self, let editor = self.editor else { return }
                let source = editor.string
                let language = self.language
                self.applyPalette()
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let result = SyntaxHighlighter.analyze(in: source, language: language)
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.generation == requestedGeneration, let editor = self.editor, editor.string == source else { return }
                        self.pairIndex = result.pairs
                        self.apply(result.tokens)
                    }
                }
            }
            pending = task
            if immediate { task.perform() }
            else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: task) }
        }

        private func applyPalette() {
            guard let editor else { return }
            let palette = SyntaxPalette.resolved(theme, dark: dark)
            let key = "\(theme):\(dark)"
            if appliedPaletteKey != key {
                // Repaint temporary pairing with the new palette.
                let saved = pairIndex
                invalidatePairs()
                pairIndex = saved
                // Set the base color for the unhighlighted tail of very large
                // documents only when the palette changes, not on each keypress.
                appliedPaletteKey = key
                let undo = editor.undoManager
                let undoWasEnabled = undo?.isUndoRegistrationEnabled == true
                if undoWasEnabled { undo?.disableUndoRegistration() }
                applyingAttributes = true
                editor.textColor = palette.foreground
                applyingAttributes = false
                if undoWasEnabled { undo?.enableUndoRegistration() }
            }
            editor.backgroundColor = palette.background
            editor.activeLineColor = palette.foreground.withAlphaComponent(0.055)
            gutter?.foreground = palette.foreground
            gutter?.background = palette.background
            gutter?.needsDisplay = true
            editor.needsDisplay = true
            editor.enclosingScrollView?.backgroundColor = palette.background
            editor.insertionPointColor = palette.foreground
            editor.selectedTextAttributes = [.backgroundColor: palette.selection, .foregroundColor: palette.selectionText]
            editor.typingAttributes = [.font: font, .foregroundColor: palette.foreground]
        }

        private func apply(_ tokens: [SyntaxToken]) {
            guard let editor, let storage = editor.textStorage else { return }
            let palette = SyntaxPalette.resolved(theme, dark: dark)
            let ranges = editor.selectedRanges
            let undo = editor.undoManager
            let undoWasEnabled = undo?.isUndoRegistrationEnabled == true
            if undoWasEnabled { undo?.disableUndoRegistration() }
            applyingAttributes = true
            storage.beginEditing()
            var highlightLength = min(storage.length, SyntaxHighlighter.maximumHighlightedLength)
            let source = storage.string as NSString
            if highlightLength < storage.length && highlightLength > 0 && (0xD800...0xDBFF).contains(Int(source.character(at: highlightLength - 1))) {
                highlightLength -= 1
            }
            storage.setAttributes([.font: font, .foregroundColor: palette.foreground], range: NSRange(location: 0, length: highlightLength))
            for token in tokens where NSMaxRange(token.range) <= storage.length {
                if let color = palette.colors[token.kind] { storage.addAttribute(.foregroundColor, value: color, range: token.range) }
            }
            storage.endEditing()
            editor.selectedRanges = ranges
            editor.typingAttributes = [.font: font, .foregroundColor: palette.foreground]
            applyingAttributes = false
            if undoWasEnabled { undo?.enableUndoRegistration() }
            updateCursor()
        }
    }
}
