import SwiftUI
import AppKit

struct OptimizationChangesView: View {
    @ObservedObject private var preferences = AppPreferences.shared
    @ObservedObject var editor: BookEditor
    let onClose: () -> Void
    @FolioState private var selectedID: String?

    private var selected: ResourceChange? {
        editor.optimizationChanges.first { $0.id == selectedID } ?? editor.optimizationChanges.first
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(L("Изменения после оптимизации")).font(.title2.weight(.semibold))
                    Text(editor.optimizationMessage).foregroundStyle(.secondary).font(.subheadline)
                }
                Spacer()
                Button(L("Отменить оптимизацию")) { editor.undoOptimization(); onClose() }
                    .disabled(editor.optimizationChanges.isEmpty)
                Button(L("Готово")) { onClose() }.keyboardShortcut(.defaultAction)
            }.padding(20)
            Divider()
            if editor.optimizationChanges.isEmpty {
                ContentUnavailableView(L("Изменений нет"), systemImage: "checkmark.circle", description: Text(L("Файлы уже отформатированы.")))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    List(editor.optimizationChanges, selection: $selectedID) { change in
                        Label(change.path, systemImage: "doc.badge.ellipsis")
                            .font(.caption).lineLimit(3).padding(.vertical, 5).tag(change.id)
                    }.frame(minWidth: 170, idealWidth: 210, maxWidth: 300)
                    if let selected {
                        HSplitView {
                            DiffSnapshot(title: L("До"), text: selected.before, other: selected.after, isBefore: true)
                            DiffSnapshot(title: L("После"), text: selected.after, other: selected.before, isBefore: false)
                        }.id(selected.id).frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack(spacing: 14) {
                Label(L("Удалённые строки"), systemImage: "minus").foregroundStyle(.red)
                Label(L("Добавленные строки"), systemImage: "plus").foregroundStyle(.green)
                Spacer()
                Text(L("Изменения сохраняются в EPUB по команде «Сохранить».")).foregroundStyle(.secondary)
            }.font(.caption).padding(12)
        }
        .frame(minWidth: 780, idealWidth: 1040, maxWidth: .infinity, minHeight: 540, idealHeight: 680, maxHeight: .infinity)
        .onExitCommand(perform: onClose)
        .onAppear { selectedID = editor.optimizationChanges.first?.id }
    }
}

private struct DiffSnapshot: View {
    let title: String
    let text: String
    let other: String
    let isBefore: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Text(LFormat("Строк: %d", text.components(separatedBy: "\n").count)).font(.caption).foregroundStyle(.secondary)
            }.padding(12)
            Divider()
            DiffTextView(text: text, other: other, isBefore: isBefore)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }.frame(minWidth: 220, maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct DiffTextView: NSViewRepresentable {
    let text: String
    let other: String
    let isBefore: Bool

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        let view = NSTextView(frame: .zero)
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.usesFindBar = true
        view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        view.backgroundColor = .textBackgroundColor
        view.textColor = .textColor
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = true
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = false
        view.textContainerInset = NSSize(width: 10, height: 10)
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        let lines = text.components(separatedBy: "\n")
        let comparison = other.components(separatedBy: "\n")
        var changed = Set<Int>()
        if lines.count <= 5000 && comparison.count <= 5000 {
            // Deletions from this side's sequence identify its changed lines;
            // the opposite pane performs the symmetric comparison.
            for change in comparison.difference(from: lines) {
                if case .remove(let offset, _, _) = change { changed.insert(offset) }
            }
        } else {
            for (index, line) in lines.enumerated() where index >= comparison.count || comparison[index] != line { changed.insert(index) }
        }
        let attributed = NSMutableAttributedString()
        let highlight = (isBefore ? NSColor.systemRed : .systemGreen).withAlphaComponent(0.13)
        for (index, line) in lines.enumerated() {
            let marker = changed.contains(index) ? (isBefore ? "−" : "+") : " "
            let row = "\(marker) \(String(format: "%4d", index + 1))  \(line)" + (index < lines.count - 1 ? "\n" : "")
            var attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.textColor]
            if changed.contains(index) { attributes[.backgroundColor] = highlight }
            attributed.append(NSAttributedString(string: row, attributes: attributes))
        }
        view.textStorage?.setAttributedString(attributed)
    }
}
