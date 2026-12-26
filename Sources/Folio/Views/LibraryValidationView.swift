import SwiftUI
import AppKit
import FolioCore

/// Validation belongs to the selected saved EPUB, not to an editor tab.
@MainActor
struct LibraryValidationView: View {
    let bookURL: URL
    @StateObject private var model = LibraryValidationModel()
    @StateObject private var standard: EPUBCheckModel
    @State private var severityFilter: Filter = .all
    @State private var standardPage = 0

    init(bookURL: URL, standard: EPUBCheckModel? = nil) {
        self.bookURL = bookURL
        _standard = StateObject(wrappedValue: standard ?? EPUBCheckModel())
    }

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
                    .disabled(model.isValidating || standard.isRunning)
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
            Divider()
            standardValidation
            Link("EPUBCheck \(EPUBCheckRunner.version)", destination: URL(string: "https://github.com/w3c/epubcheck")!)
                .font(.caption2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: bookURL) {
            model.selectBook(bookURL)
            standard.select(bookURL)
            severityFilter = .all
            standardPage = 0
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 1_000_000_000) }
                catch { break }
                model.refreshFileState()
                standard.refresh()
            }
        }
        .onDisappear { model.cancel(); standard.cancel() }
    }


    private var standardValidation: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("EPUBCheck \(EPUBCheckRunner.version)", systemImage: "checkmark.seal").font(.headline)
            HStack {
                EPUBCheckActionButton(
                    title: L("Полная проверка EPUB"),
                    enabled: !model.isValidating && !standard.isRunning
                ) {
                    standardPage = 0
                    standard.start(for: bookURL, locale: FolioLocalization.currentLanguage)
                }
                .fixedSize()
                if standard.isRunning {
                    ProgressView().controlSize(.small)
                    Button(L("Отменить")) { standard.cancel() }
                } else if standard.result != nil {
                    Button(L("Скопировать отчёт")) { copyStandard() }.buttonStyle(.borderless)
                }
            }
            Text(L("Нативный EPUBCheck входит в приложение. Отдельная Java не нужна; проверка локальная, без сети."))
                .font(.caption2).foregroundStyle(.secondary)
            if standard.isRunning {
                Text(L("Проверка книги…")).font(.caption).foregroundStyle(.secondary)
            } else if let result = standard.result {
                let summary = result.summary
                let clean = summary.nFatal == 0 && summary.nError == 0 && summary.nWarning == 0
                Label(clean ? L("Проблем не обнаружено") : L("EPUBCheck: обнаружены замечания"),
                      systemImage: clean ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(clean ? Color.green : Color.orange)
                    .accessibilityIdentifier("library-epubcheck-summary")
                Text(LFormat("Критических: %d · Ошибок: %d · Предупреждений: %d",
                             summary.nFatal, summary.nError, summary.nWarning))
                    .font(.caption).foregroundStyle(.secondary)
                if let checkedAt = standard.lastCheckedAt {
                    Text(LFormat("Проверено: %@", checkedAt.formatted(date: .omitted, time: .standard)))
                        .font(.caption2).foregroundStyle(.secondary)
                        .accessibilityIdentifier("library-epubcheck-checked-at")
                }
                if !result.messages.isEmpty {
                    // The inspector itself already scrolls. A nested SwiftUI
                    // ScrollView and hundreds of selectable AX elements can
                    // steal mouse events or stall hit testing after a report.
                    let messages = Array(result.messages.prefix(100))
                    let pageSize = 12
                    let pageCount = (messages.count + pageSize - 1) / pageSize
                    let page = min(standardPage, pageCount - 1)
                    let offset = page * pageSize
                    HStack {
                        Button { standardPage = max(0, page - 1) } label: { Image(systemName: "chevron.left") }
                            .disabled(page == 0).help(L("Предыдущая страница"))
                        Text(LFormat("Страница %d из %d", page + 1, pageCount)).font(.caption)
                        Button { standardPage = min(pageCount - 1, page + 1) } label: { Image(systemName: "chevron.right") }
                            .disabled(page + 1 == pageCount).help(L("Следующая страница"))
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(messages.dropFirst(offset).prefix(pageSize).enumerated()), id: \.offset) { _, item in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("\(item.severity) · \(item.ID)")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(item.severity == "WARNING" ? Color.orange : (item.severity == "FATAL" || item.severity == "ERROR" ? Color.red : Color.secondary))
                                    Text(item.message).font(.caption).textSelection(.enabled)
                                    ForEach(Array((item.locations ?? []).prefix(3).enumerated()), id: \.offset) { _, location in
                                        Text(locationText(location)).font(.caption2.monospaced()).textSelection(.enabled)
                                    }
                                    if let suggestion = item.suggestion { Text(suggestion).font(.caption2) }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    if result.messages.count > 100 {
                        Text(LFormat("Показано первых %d сообщений.", 100)).font(.caption2).foregroundStyle(.secondary)
                    }
                    Text(L("Язык замечаний зависит от переводов EPUBCheck; число строк отчёта ограничено."))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            } else if let error = standard.error {
                Text(L(error)).font(.caption).foregroundStyle(.red).textSelection(.enabled)
            } else if standard.needsRecheck {
                Text(L("Файл изменён. Повторите проверку.")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func locationText(_ location: EPUBCheckResult.Message.Location) -> String {
        var text = location.path ?? ""
        if let line = location.line, line > 0 { text += ":\(line)" }
        if let column = location.column, column > 0 { text += ":\(column)" }
        return text
    }

    private func copyStandard() {
        standard.refresh()
        guard let report = standard.result else { return }
        let summary = report.summary
        var lines = ["EPUBCheck \(summary.checkerVersion)",
                     LFormat("Критических: %d · Ошибок: %d · Предупреждений: %d", summary.nFatal, summary.nError, summary.nWarning)]
        for item in report.messages {
            lines += ["", "\(item.severity) · \(item.ID)", item.message]
            lines += (item.locations ?? []).prefix(25).map(locationText)
            if let suggestion = item.suggestion { lines.append(suggestion) }
        }
        lines.append(L("Язык замечаний зависит от переводов EPUBCheck; число строк отчёта ограничено."))
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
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


/// Native action control inside the scrolling inspector. The coordinator's
/// closure is refreshed on every update so a recycled view always checks its
/// current book, and the same control can be activated repeatedly.
@MainActor
private struct EPUBCheckActionButton: NSViewRepresentable {
    let title: String
    let enabled: Bool
    let action: @MainActor () -> Void

    @MainActor
    final class Coordinator: NSObject {
        var action: @MainActor () -> Void
        init(action: @escaping @MainActor () -> Void) { self.action = action }
        @objc func invoke(_ sender: NSButton) { action() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(action: action) }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: title, target: context.coordinator, action: #selector(Coordinator.invoke(_:)))
        button.bezelStyle = .rounded
        button.setAccessibilityIdentifier("library-epubcheck")
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.action = action
        button.title = title
        button.isEnabled = enabled
    }
}
