import SwiftUI
import AppKit
import FolioCore

/// Validation belongs to the selected saved EPUB, not to an editor tab.
struct LibraryValidationView: View {
    let bookURL: URL
    @StateObject private var model = LibraryValidationModel()
    @State private var severityFilter: Filter = .all

    private enum Filter: Hashable { case all, errors, warnings, limitations }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label(L("Проверка EPUB"), systemImage: "checkmark.shield").font(.headline)
                Spacer(minLength: 8)
                if model.isValidating { ProgressView().controlSize(.small) }
            }
            HStack {
                Button(L("Проверить")) { severityFilter = .all; model.validate() }
                    .disabled(model.isValidating)
                    .accessibilityIdentifier("library-validate-book")
                if model.isValidating {
                    Button(L("Отменить")) { model.cancel() }
                } else if let report = model.report, report.diagnostics.count > 0 {
                    Button(L("Скопировать отчёт")) { copy(report.diagnostics) }.buttonStyle(.borderless)
                }
            }
            if model.isValidating {
                Text(L("Проверка книги…")).font(.caption).foregroundStyle(.secondary)
            } else if let report = model.report {
                let findings = report.diagnostics
                Label(findings.count == 0 ? L("Проблем не обнаружено") : LFormat("Замечаний: %d", findings.count),
                      systemImage: findings.count == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(findings.count == 0 ? Color.green : Color.orange)
                    .font(.subheadline.weight(.medium))
                    .accessibilityIdentifier("library-validation-summary")
                if findings.count > 0 {
                    Text(LFormat("Ошибок: %d · Предупреждений: %d · Ограничений: %d",
                                 findings.errorCount, findings.warningCount, findings.limitationCount))
                        .font(.caption).foregroundStyle(.secondary)
                    Picker(L("Показать замечания"), selection: $severityFilter) {
                        Text(L("Все")).tag(Filter.all)
                        Text(L("Ошибки")).tag(Filter.errors)
                        Text(L("Предупреждения")).tag(Filter.warnings)
                        Text(L("Ограничения")).tag(Filter.limitations)
                    }
                    .pickerStyle(.menu)
                    .font(.caption)
                    LazyVStack(alignment: .leading, spacing: 9) {
                        ForEach(Array(findings.issues.enumerated()).filter { includes($0.element) }, id: \.offset) { _, issue in
                            diagnosticRow(issue)
                        }
                    }
                    if findings.count > findings.issues.count {
                        Text(LFormat("Показано первых %d сообщений.", findings.issues.count))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else if let error = model.errorMessage {
                Text(L(error)).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                Text(L("Проверьте исходный файл или восстановите рабочую копию.")).font(.caption).foregroundStyle(.secondary)
            } else if model.needsRecheck {
                Text(L("Файл изменён. Повторите проверку.")).font(.caption).foregroundStyle(.secondary)
            }
            Text(L("Проверяется сохранённый EPUB. Несохранённые изменения открытой книги не учитываются."))
                .font(.caption).foregroundStyle(.secondary)
            Text(L("Это встроенная проверка целостности, а не сертификация EPUBCheck."))
                .font(.caption2).foregroundStyle(.secondary)
            Text(L("Для полной проверки стандарта используйте EPUBCheck отдельно. Folio не запускает и не устанавливает его автоматически."))
                .font(.caption2).foregroundStyle(.secondary)
            Link("EPUBCheck", destination: URL(string: "https://github.com/w3c/epubcheck")!)
                .font(.caption2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: bookURL) {
            model.selectBook(bookURL)
            severityFilter = .all
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 1_000_000_000) }
                catch { break }
                model.refreshFileState()
            }
        }
        .onDisappear { model.cancel() }
    }

    private func includes(_ issue: EPUBDiagnostic) -> Bool {
        switch severityFilter {
        case .all: return true
        case .errors: return issue.severity == .error
        case .warnings: return issue.severity == .warning
        case .limitations: return issue.severity == .limitation
        }
    }

    private func diagnosticRow(_ issue: EPUBDiagnostic) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(L(title(issue.code)), systemImage: icon(issue.severity))
                .foregroundStyle(tint(issue.severity)).font(.caption.weight(.medium))
            if let resource = issue.resource { Text(resource).font(.caption2.monospaced()).textSelection(.enabled) }
            if let reference = issue.reference { Text(reference).font(.caption2.monospaced()).textSelection(.enabled) }
            Text(L(action(issue.code))).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func icon(_ severity: EPUBDiagnosticSeverity) -> String {
        switch severity {
        case .error: return "xmark.circle"
        case .warning: return "exclamationmark.triangle"
        case .limitation: return "info.circle"
        }
    }

    private func tint(_ severity: EPUBDiagnosticSeverity) -> Color {
        switch severity {
        case .error: return .red
        case .warning: return .orange
        case .limitation: return .secondary
        }
    }

    private func title(_ code: EPUBDiagnosticCode) -> String {
        switch code {
        case .missingTitle: return "Не указано название книги."
        case .missingAuthor: return "Не указан автор."
        case .missingLanguage: return "Не указан язык книги."
        case .missingIdentifier: return "Не указан идентификатор книги."
        case .missingCover: return "Обложка отсутствует."
        case .emptyReadingOrder: return "Список чтения EPUB пуст."
        case .repeatedSpineResource: return "Ресурс повторяется в списке чтения."
        case .missingNavigation: return "Не найдено оглавление EPUB."
        case .invalidPrimaryIdentifier: return "Основной идентификатор OPF некорректен."
        case .missingResource: return "Отсутствует ресурс."
        case .invalidXML: return "Ошибка XML."
        case .invalidSpineMedia: return "Необычный тип ресурса в списке чтения."
        case .missingLinkedResource: return "Внутренняя ссылка ведёт к отсутствующему или недопустимому ресурсу."
        case .uninspectedResource: return "Дополнительная проверка ресурса ограничена размером или сложностью."
        }
    }

    private func action(_ code: EPUBDiagnosticCode) -> String {
        switch code {
        case .missingTitle, .missingAuthor, .missingLanguage, .missingIdentifier:
            return "Проверьте поля во вкладке сведений о книге."
        case .missingCover: return "Добавьте обложку в сведениях о книге, если она нужна."
        case .emptyReadingOrder, .repeatedSpineResource, .missingNavigation, .invalidPrimaryIdentifier, .invalidSpineMedia:
            return "Сверьте манифест, порядок чтения и оглавление в исходном EPUB."
        case .missingResource, .invalidXML, .missingLinkedResource:
            return "Откройте указанный ресурс в редакторе и проверьте XML или относительный путь."
        case .uninspectedResource: return "Проверьте этот ресурс внешним валидатором."
        }
    }

    private func copy(_ report: EPUBDiagnosticReport) {
        guard model.report != nil, !model.needsRecheck else { return }
        model.refreshFileState()
        guard model.report != nil else { return }
        var lines = [L("Проверка EPUB"), LFormat("Ошибок: %d · Предупреждений: %d · Ограничений: %d",
            report.errorCount, report.warningCount, report.limitationCount)]
        for issue in report.issues {
            lines += ["", L(title(issue.code))]
            if let resource = issue.resource { lines.append(resource) }
            if let reference = issue.reference { lines.append(reference) }
            lines.append(L(action(issue.code)))
        }
        if report.count > report.issues.count { lines.append(LFormat("Показано первых %d сообщений.", report.issues.count)) }
        lines.append(L("Это встроенная проверка целостности, а не сертификация EPUBCheck."))
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }
}
