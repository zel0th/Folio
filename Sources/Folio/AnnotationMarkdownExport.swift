import Foundation
import FolioCore

/// An ordinary UTF-8 Markdown reading-notes file. Export has no dependency
/// on another notes app, never edits the EPUB or its annotation sidecars.
enum AnnotationMarkdownExport {
    static func suggestedFilename(metadata: BookMetadata) -> String {
        let base = (BookNaming.filename(for: metadata) as NSString).deletingPathExtension
        return base + " - Notes.md"
    }

    static func render(metadata: BookMetadata, annotations: [ReaderAnnotation],
                       chapterTitles: [String: String], language: String) -> String {
        func t(_ source: String) -> String { FolioLocalization.string(source, language: language) }
        let title = metadata.title.isEmpty ? t("Без названия") : metadata.title
        var lines = ["# " + inline(title)]
        if !metadata.authors.isEmpty { lines += ["", inline(metadata.authors.joined(separator: ", "))] }
        lines += ["", "## " + t("Пометки"), ""]
        let dates = ISO8601DateFormatter()
        for item in annotations.sorted(by: {
            $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt < $1.createdAt
        }) {
            let kind: String
            switch item.kind {
            case .bookmark: kind = t("Закладка")
            case .highlight: kind = t("Выделение")
            case .note: kind = t("Заметка")
            }
            lines += ["### " + kind + " · " + dates.string(from: item.createdAt), "",
                "**" + t("Глава") + ":** " + inline(chapterTitles[item.position.chapter] ?? item.position.chapter),
                "**" + t("Ресурс") + ":** " + inline(item.position.chapter),
                "**" + t("Смещение UTF-16") + ":** " + String(item.position.anchor.offset), ""]
            if !item.quote.isEmpty {
                lines += literalLines(item.quote).map { "> " + $0 } + [""]
            }
            if !item.note.isEmpty { lines += literalLines(item.note) + [""] }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The caller chooses a path in NSSavePanel. Even if a file appears after
    /// the panel closes, the exclusive write will not replace another file.
    static func write(_ markdown: String, to destination: URL) throws {
        guard destination.isFileURL, destination.pathExtension.lowercased() == "md" else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try Data(markdown.utf8).write(to: destination, options: .withoutOverwriting)
    }

    private static func inline(_ value: String) -> String {
        literalLines(value).joined(separator: " ")
    }

    private static func literalLines(_ value: String) -> [String] {
        let normalized = value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return normalized.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            var result = ""
            for char in line {
                // Keep book text and notes literal, not executable HTML or
                // accidental Markdown links/images in a reader of the export.
                switch char {
                case "&": result += "&amp;"
                case "<": result += "&lt;"
                case ">": result += "&gt;"
                case "\\", "[", "]", "(", ")", "!", "*", "_", "#", "`", "~", "|", "-", "+", ".": result += "\\" + String(char)
                default: result.append(char)
                }
            }
            return result
        }
    }
}
