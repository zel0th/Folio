import SwiftUI
import AppKit
import FolioCore

/// Keep the two validation models with the library window, not the
/// replaceable SwiftUI root of the native split-view inspector.
@MainActor
final class LibraryValidationSession: ObservableObject {
    let quick: LibraryValidationModel
    let standard: EPUBCheckModel
    let repair: LibraryRepairModel
    private var selectedBook: URL?

    init(runner: EPUBCheckRunner = .init()) {
        quick = LibraryValidationModel()
        standard = EPUBCheckModel(runner: runner)
        repair = LibraryRepairModel(runner: runner)
    }

    func select(_ book: URL?) {
        if book != selectedBook { repair.cancel(); selectedBook = book }
        guard let book else {
            quick.cancel()
            standard.cancel()
            return
        }
        quick.selectBook(book)
        standard.select(book)
    }

    func cancel() {
        repair.cancel()
        quick.cancel()
        standard.cancel()
    }
}

/// Validation belongs to the selected saved EPUB, not to an editor tab.
@MainActor
struct LibraryValidationView: View {
    let bookURL: URL
    @ObservedObject var model: LibraryValidationModel
    @ObservedObject var standard: EPUBCheckModel
    @ObservedObject var repair: LibraryRepairModel
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.openWindow) private var openWindow
    var showFullAction = true
    var onPreview: () -> Void = {}
    @State private var severityFilter: Filter = .all
    @State private var standardPage = 0

    private enum Filter: Hashable { case all, errors, warnings, limitations }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label(L("Проверка EPUB"), systemImage: "checkmark.shield").font(.headline)
                Spacer(minLength: 8)
                if model.isValidating { ProgressView().controlSize(.small) }
            }
            HStack {
                Button(L("Проверить")) { severityFilter = .all; model.selectBook(bookURL); model.validate() }
                    .disabled(model.isValidating || standard.isRunning || repair.busy || repair.applying)
                    .accessibilityIdentifier("library-validate-book")
                if model.isValidating {
                    Button(L("Отменить")) { model.cancel() }
                } else if let report = model.report, report.diagnostics.count > 0 {
                    Button(L("Скопировать отчёт")) { copy(report.diagnostics) }.buttonStyle(.borderless)
                }
            }
            if model.isValidating {
                Text(L("Проверка книги…")).font(.caption).foregroundStyle(.secondary)
            } else if let report = model.report, report.url == bookURL.standardizedFileURL {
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
        .onChange(of: standard.lastCheckedAt) { _, _ in standardPage = 0 }
        .onChange(of: repair.preview?.stagedFingerprint) { _, value in
            if value != nil { DispatchQueue.main.async { onPreview() } }
        }
        .onChange(of: repair.error) { _, value in
            if value != nil { DispatchQueue.main.async { onPreview() } }
        }
        .task(id: bookURL) {
            // The library window selects and cancels; a transient inspector
            // must never change selection or cancel a still-running check.
            severityFilter = .all
            standardPage = 0
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 1_000_000_000) }
                catch { break }
                model.refreshFileState()
                standard.refresh()
            }
        }
    }


    private var standardValidation: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("EPUBCheck \(EPUBCheckRunner.version)", systemImage: "checkmark.seal").font(.headline)
            HStack {
                if showFullAction {
                    LibraryFullValidationButton(bookURL: bookURL, model: model, standard: standard, repair: repair)
                }
                if standard.isRunning {
                    ProgressView().controlSize(.small)
                    Button(L("Отменить")) { standard.cancel() }
                } else if standard.result != nil {
                    Button(L("Скопировать отчёт")) { copyStandard() }.buttonStyle(.borderless)
                }
            }
            Text(L("Нативный EPUBCheck входит в приложение. Отдельная Java не нужна; проверка локальная, без сети."))
                .font(.caption2).foregroundStyle(.secondary)
            repairStatus.id("repair-status")
            if standard.isRunning {
                Text(L("Проверка книги…")).font(.caption).foregroundStyle(.secondary)
            } else if let result = standard.result, result.url == bookURL.standardizedFileURL {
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
                                        if let path = location.path, !path.isEmpty {
                                            HStack(spacing: 8) {
                                                Button(L("Открыть исходный код")) {
                                                    guard LibraryValidationStamp.read(result.url) == result.stamp else {
                                                        standard.refresh(); return
                                                    }
                                                    openWindow(id: "book", value: BookOpenRequest(url: result.url, mode: "content",
                                                        searchStamp: result.stamp, sourcePath: path, sourceLine: location.line, sourceColumn: location.column))
                                                }
                                                .accessibilityIdentifier("library-repair-source")
                                                if ["RSC-005", "RSC-012"].contains(item.ID), (location.line ?? 0) > 0 {
                                                    Button(L("Проверить исправление")) {
                                                        repair.prepare(report: result, issue: item, location: location)
                                                    }
                                                    .accessibilityIdentifier("library-repair-preview")
                                                }
                                            }.buttonStyle(.borderless)
                                            .font(.caption2)
                                            .disabled(repair.busy || repair.applying || standard.isRunning || model.isValidating || store.isBusy)
                                        }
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

    @ViewBuilder private var repairStatus: some View {
        if repair.busy {
            HStack {
                ProgressView().controlSize(.small)
                Text(L("Проверка исправления…")).font(.caption)
                Button(L("Отменить")) { repair.cancel() }.buttonStyle(.borderless)
            }
        }
        if repair.applying {
            Label(L("Сохранение исправления…"), systemImage: "hourglass").font(.caption)
        }
        if let backup = repair.backup, sameBookURL(repair.activeBook, bookURL) {
            Label(L("Исправление сохранено"), systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.caption)
            Button(L("Показать резервную копию")) {
                NSWorkspace.shared.activateFileViewerSelecting([backup])
            }.buttonStyle(.link).font(.caption)
        }
        if let error = repair.error, sameBookURL(repair.activeBook, bookURL) { Text(error).font(.caption).foregroundStyle(.orange) }
        if let preview = repair.preview, sameBookURL(preview.source.url, bookURL) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("Проверенное исправление")).font(.subheadline.weight(.semibold))
                Text(preview.candidate.path).font(.caption2.monospaced())
                Text(L("До")).font(.caption.weight(.medium))
                Text(preview.candidate.before).font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(L("После")).font(.caption.weight(.medium))
                Text(preview.candidate.after).font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(LFormat("Удалено замечаний: %d", preview.removed)).font(.caption)
                Text(LFormat("Критических: %d · Ошибок: %d · Предупреждений: %d",
                             preview.after.nFatal, preview.after.nError, preview.after.nWarning))
                    .font(.caption2).foregroundStyle(.secondary)
                Text(L("Новых замечаний нет. Исходная книга ещё не изменена.")).font(.caption2).foregroundStyle(.secondary)
                if !store.canRepairBook(preview.source.url) {
                    Text(L("Закройте книгу во всех вкладках и завершите другие операции.")).font(.caption2).foregroundStyle(.orange)
                }
                HStack {
                    Button(L("Применить исправление")) { confirmAndApply(preview) }.buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("library-repair-apply")
                        .disabled(repair.applying || !store.canRepairBook(preview.source.url) || standard.isRunning || model.isValidating ||
                                  LibraryValidationStamp.read(preview.source.url) != preview.source.stamp)
                    Button(L("Отмена")) { repair.cancel() }.disabled(repair.applying)
                }
            }
            .padding(8)
            .background(Color.secondary.opacity(0.08), in: .rect(cornerRadius: 8))
            .accessibilityIdentifier("library-repair-summary")
        }
    }

    private func confirmAndApply(_ preview: LibraryRepairPreview) {
        let alert = NSAlert()
        alert.messageText = L("Применить проверенное исправление?")
        alert.informativeText = L("Исходная книга будет заменена только после создания проверенной резервной копии.")
        alert.addButton(withTitle: L("Применить исправление"))
        alert.addButton(withTitle: L("Отмена"))
        guard alert.runModal() == .alertFirstButtonReturn,
              repair.preview?.stagedFingerprint == preview.stagedFingerprint,
              sameBookURL(store.selection, preview.source.url) else { return }
        repair.apply(store: store, quick: model, standard: standard)
    }

    private func locationText(_ location: EPUBCheckResult.Message.Location) -> String {
        var text = location.path ?? ""
        if let line = location.line, line > 0 { text += ":\(line)" }
        if let column = location.column, column > 0 { text += ":\(column)" }
        return text
    }

    private func copyStandard() {
        standard.refresh()
        guard let report = standard.result, report.url == bookURL.standardizedFileURL else { return }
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


/// A visible entry point placed outside the inspector ScrollView in the
/// full library window. It observes the same per-window validation models.
@MainActor
struct LibraryFullValidationButton: View {
    let bookURL: URL
    @ObservedObject var model: LibraryValidationModel
    @ObservedObject var standard: EPUBCheckModel
    @ObservedObject var repair: LibraryRepairModel

    var body: some View {
        EPUBCheckActionButton(title: L("Полная проверка EPUB"),
                              enabled: !model.isValidating && !standard.isRunning && !repair.busy && !repair.applying) {
            guard !model.isValidating, !standard.isRunning, !repair.busy, !repair.applying else {
                ValidationTrace.log.info("Full check ignored: a validation is already running")
                return
            }
            standard.start(for: bookURL, locale: FolioLocalization.currentLanguage)
        }
        .fixedSize()
    }
}

/// The button itself retains its action, independent of the lifetime of a
/// SwiftUI representable coordinator during inspector root replacements.
@MainActor
private struct EPUBCheckActionButton: NSViewRepresentable {
    let title: String
    let enabled: Bool
    let action: @MainActor () -> Void

    final class Control: NSButton {
        var invoke: (@MainActor () -> Void)?
        @objc func activateValidation(_ sender: NSButton) {
            ValidationTrace.log.info("Full check control received action; enabled=\(self.isEnabled)")
            guard isEnabled else { return }
            invoke?()
        }
        override func mouseDown(with event: NSEvent) {
            ValidationTrace.log.info("Full check control mouseDown; enabled=\(self.isEnabled)")
            super.mouseDown(with: event)
        }
    }

    func makeNSView(context: Context) -> Control {
        let button = Control(frame: .zero)
        button.bezelStyle = .rounded
        button.setButtonType(.momentaryPushIn)
        button.keyEquivalent = "v"
        button.keyEquivalentModifierMask = [.command, .shift]
        button.setAccessibilityIdentifier("library-epubcheck")
        configure(button)
        return button
    }

    func updateNSView(_ button: Control, context: Context) { configure(button) }

    private func configure(_ button: Control) {
        button.invoke = action
        button.target = button
        button.action = #selector(Control.activateValidation(_:))
        if button.title != title { button.title = title }
        if button.isEnabled != enabled {
            button.isEnabled = enabled
            ValidationTrace.log.info("Full check control enabled changed: \(enabled)")
        }
    }
}
