import SwiftUI
import AppKit

/// Source editing with native find/replace and undo. Lexical color attributes never
/// replace source bytes or register an edit in the text view's undo history.
struct SourceCodeEditor: NSViewRepresentable {
    @Binding var text: String
    var language: String = ""
    var theme: String = "auto"
    var jumpLine: Int?
    var jumpColumn: Int?
    @Environment(\.colorScheme) private var colorScheme

    init(text: Binding<String>, language: String = "", theme: String = "auto", jumpLine: Int? = nil, jumpColumn: Int? = nil) {
        _text = text
        self.language = language
        self.theme = theme
        self.jumpLine = jumpLine
        self.jumpColumn = jumpColumn
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        let editor = SourceTextView(frame: .zero)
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
        editor.delegate = context.coordinator
        editor.string = text
        editor.setAccessibilityLabel(L("Исходный код EPUB"))
        scroll.documentView = editor
        context.coordinator.editor = editor
        context.coordinator.configure(language: language, theme: theme, dark: colorScheme == .dark)
        editor.appearanceDidChange = { [weak coordinator = context.coordinator, weak editor] in
            guard let editor else { return }
            coordinator?.dark = editor.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            coordinator?.scheduleHighlight(immediate: true)
        }
        if let line = jumpLine {
            DispatchQueue.main.async { [weak editor] in
                guard let editor else { return }
                let string = editor.string as NSString
                guard line > 0, line <= string.length + 1 else { return }
                var offset = 0
                for _ in 1..<line {
                    guard offset < string.length else { return }
                    offset = NSMaxRange(string.lineRange(for: NSRange(location: offset, length: 0)))
                }
                let range = string.lineRange(for: NSRange(location: offset, length: 0))
                let column = max(0, (jumpColumn ?? 1) - 1)
                let position = min(NSMaxRange(range), offset + min(column, range.length))
                editor.setSelectedRange(NSRange(location: position, length: 0))
                editor.scrollRangeToVisible(range)
                editor.window?.makeFirstResponder(editor)
            }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.text = $text
        guard let editor = scroll.documentView as? SourceTextView else { return }
        if editor.string != text {
            let selection = editor.selectedRange()
            coordinator.applyingAttributes = true
            editor.string = text
            editor.setSelectedRange(NSRange(location: min(selection.location, (text as NSString).length), length: 0))
            coordinator.applyingAttributes = false
            coordinator.scheduleHighlight(immediate: true)
        }
        editor.setAccessibilityLabel(L("Исходный код EPUB"))
        coordinator.configure(language: language, theme: theme, dark: colorScheme == .dark)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.pending?.cancel()
        coordinator.generation += 1
        (scroll.documentView as? SourceTextView)?.appearanceDidChange = nil
    }

    final class SourceTextView: NSTextView {
        var appearanceDidChange: (() -> Void)?
        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            appearanceDidChange?()
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        weak var editor: SourceTextView?
        var language = ""
        var theme = "auto"
        var dark = false
        var configured = false
        var generation = 0
        var pending: DispatchWorkItem?
        var applyingAttributes = false
        private var appliedPaletteKey = ""
        private let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)

        init(text: Binding<String>) { self.text = text }

        func configure(language: String, theme: String, dark: Bool) {
            guard !configured || self.language != language || self.theme != theme || self.dark != dark else { return }
            configured = true
            self.language = language
            self.theme = theme
            self.dark = dark
            scheduleHighlight(immediate: true)
        }

        func textDidChange(_ notification: Notification) {
            guard !applyingAttributes, let editor = notification.object as? SourceTextView else { return }
            text.wrappedValue = editor.string
            scheduleHighlight(immediate: false)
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
                    let tokens = SyntaxHighlighter.tokens(in: source, language: language)
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.generation == requestedGeneration, let editor = self.editor, editor.string == source else { return }
                        self.apply(tokens)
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
        }
    }
}
