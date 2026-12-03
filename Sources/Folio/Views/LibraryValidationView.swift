import SwiftUI

/// Validation belongs to the selected book in the library, not to an editor
/// tab. It reads the saved file and presents progress without blocking AppKit.
struct LibraryValidationView: View {
    let bookURL: URL
    @StateObject private var model = LibraryValidationModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label(L("Проверка EPUB"), systemImage: "checkmark.shield")
                    .font(.headline)
                Spacer(minLength: 8)
                if model.isValidating { ProgressView().controlSize(.small) }
            }
            Button(L("Проверить")) { model.validate() }
                .disabled(model.isValidating)
                .accessibilityIdentifier("library-validate-book")
            if model.isValidating {
                Text(L("Проверка книги…")).font(.caption).foregroundStyle(.secondary)
            } else if let report = model.report {
                Label(report.issues.isEmpty ? L("Проблем не обнаружено") : LFormat("Замечаний: %d", report.issues.count),
                      systemImage: report.issues.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(report.issues.isEmpty ? .green : .orange)
                    .font(.subheadline.weight(.medium))
                    .accessibilityIdentifier("library-validation-summary")
                ForEach(report.issues, id: \.self) { issue in
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "circle.fill").font(.system(size: 4)).padding(.top, 5).foregroundStyle(.secondary)
                        Text(L(issue)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }.font(.caption)
                }
            } else if let error = model.errorMessage {
                Text(L(error)).font(.caption).foregroundStyle(.red).textSelection(.enabled)
            } else if model.needsRecheck {
                Text(L("Файл изменён. Повторите проверку.")).font(.caption).foregroundStyle(.secondary)
            }
            Text(L("Проверяется сохранённый EPUB. Несохранённые изменения открытой книги не учитываются."))
                .font(.caption).foregroundStyle(.secondary)
            Text(L("Это встроенная проверка целостности, а не сертификация EPUBCheck."))
                .font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: bookURL) {
            model.selectBook(bookURL)
            // Only the one selected file is checked. A save in another tab or
            // an external editor must not leave an obsolete green result here.
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 1_000_000_000) }
                catch { break }
                model.refreshFileState()
            }
        }
        .onDisappear { model.cancel() }
    }
}
