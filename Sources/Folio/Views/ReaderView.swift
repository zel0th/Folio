import SwiftUI
import FolioCore

struct ReaderView: View {
    @ObservedObject private var preferences = AppPreferences.shared
    @ObservedObject var editor: BookEditor
    @Environment(\.colorScheme) private var colorScheme
    @FolioState private var chapterTitles: [String: String] = [:]
    @StateObject private var pagination = ReaderPaginationController()

    private var chapters: [EPUBResource] { editor.document.readingOrder }
    private var allDocuments: [EPUBResource] { editor.resources.filter { $0.mediaType.contains("html") } }
    private var selectedIndex: Int? { chapters.firstIndex { $0.id == editor.readerPath } }
    private var isPaged: Bool { preferences.readerLayout == "paged" }
    private var chapterURL: URL? {
        guard let root = editor.previewRootURL, !editor.readerPath.isEmpty else { return nil }
        var components = URLComponents(url: root.appendingPathComponent(editor.readerPath), resolvingAgainstBaseURL: false)
        components?.fragment = editor.readerFragment
        return components?.url
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Button { editor.readerShowsChapters.toggle() } label: { Label(L("Главы"), systemImage: "list.bullet") }
                    .help(L("Показать список глав"))
                Button { if isPaged { pagination.move(-1) } else { move(-1) } } label: { Image(systemName: isPaged && pagination.location.isRightToLeft ? "chevron.right" : "chevron.left") }
                    .disabled(isPaged ? !pagination.location.canGoBack : (selectedIndex == nil || selectedIndex == 0))
                    .help(L(isPaged ? "Предыдущая страница" : "Предыдущая глава"))
                    .accessibilityLabel(L(isPaged ? "Предыдущая страница" : "Предыдущая глава"))
                Button { if isPaged { pagination.move(1) } else { move(1) } } label: { Image(systemName: isPaged && pagination.location.isRightToLeft ? "chevron.left" : "chevron.right") }
                    .disabled(isPaged ? !pagination.location.canGoForward : (selectedIndex == nil || selectedIndex == chapters.count - 1))
                    .help(L(isPaged ? "Следующая страница" : "Следующая глава"))
                    .accessibilityLabel(L(isPaged ? "Следующая страница" : "Следующая глава"))
                if let index = selectedIndex {
                    Text(LFormat("Глава %d из %d", index + 1, chapters.count)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Picker(L("Режим чтения"), selection: $preferences.readerLayout) {
                    Text(L("Страницы")).tag("paged")
                    Text(L("По главам")).tag("chapters")
                    Text(L("Сплошное полотно")).tag("continuous")
                }.labelsHidden().frame(width: 155)
                Image(systemName: "textformat.size.smaller").accessibilityHidden(true)
                Slider(value: $editor.readerFontSize, in: 13...30, step: 1).frame(width: 120).accessibilityLabel(L("Размер шрифта"))
                Image(systemName: "textformat.size.larger").accessibilityHidden(true)
                Text("\(Int(editor.readerFontSize))").font(.caption).monospacedDigit().frame(width: 23)
            }.padding(.horizontal, 18).padding(.vertical, 11)
            Divider()
            HSplitView {
                if editor.readerShowsChapters {
                    List(selection: Binding<String?>(get: { editor.readerPath }, set: { if let value = $0 { select(value) } })) {
                        ForEach(Array(chapters.enumerated()), id: \.element.id) { index, chapter in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text("\(index + 1)").font(.caption).monospacedDigit().foregroundStyle(.secondary).frame(width: 24, alignment: .trailing)
                                Text(chapterTitles[chapter.id] ?? chapter.name).lineLimit(2)
                            }.padding(.vertical, 6).tag(chapter.id)
                        }
                    }.listStyle(.sidebar).frame(minWidth: 170, idealWidth: 230, maxWidth: 340)
                }
                if let url = chapterURL, let root = editor.previewRootURL {
                    if isPaged {
                        EPUBPagedReader(url: url, rootURL: root,
                                        chapterURLs: chapters.map { root.appendingPathComponent($0.id) },
                                        revision: editor.previewRevision,
                                        readerStyle: EPUBReaderStyle(fontSize: editor.readerFontSize, dark: colorScheme == .dark),
                                        spreads: preferences.readerPageSpread,
                                        allowedDocuments: allDocuments.map { root.appendingPathComponent($0.id) },
                                        pagination: pagination,
                                        initialAnchor: editor.readerAnchor,
                                        onAnchor: editor.recordReadingPosition, onNavigate: navigate)
                            .frame(minWidth: 330, maxWidth: .infinity, maxHeight: .infinity)
                            .overlay {
                                if let message = pagination.location.error {
                                    ContentUnavailableView(L("Не удалось открыть режим чтения."), systemImage: "book.closed", description: Text(message))
                                } else if pagination.location.isLoading {
                                    ProgressView().padding(16).background(.regularMaterial, in: .rect(cornerRadius: 12))
                                }
                            }
                    } else if preferences.readerLayout == "continuous", chapters.contains(where: { $0.id == editor.readerPath }) {
                        EPUBContinuousReader(url: url, rootURL: root,
                                             chapterURLs: chapters.map { root.appendingPathComponent($0.id) },
                                             revision: editor.previewRevision,
                                             readerStyle: EPUBReaderStyle(fontSize: editor.readerFontSize, dark: colorScheme == .dark),
                                             allowedDocuments: allDocuments.map { root.appendingPathComponent($0.id) },
                                             initialAnchor: editor.readerAnchor,
                                             onAnchor: editor.recordReadingPosition,
                                             onNavigate: navigate)
                            .frame(minWidth: 330, maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        EPUBPreview(url: url, rootURL: root, revision: editor.previewRevision,
                                readerStyle: EPUBReaderStyle(fontSize: editor.readerFontSize, dark: colorScheme == .dark),
                                allowedDocuments: allDocuments.map { root.appendingPathComponent($0.id) },
                                onNavigate: navigate)
                            .frame(minWidth: 330, maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    ContentUnavailableView(L("В книге нет глав"), systemImage: "book", description: Text(L("Проверьте порядок чтения EPUB.")))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if isPaged {
                Divider()
                HStack {
                    Text(pageStatus).fixedSize(horizontal: false, vertical: true).layoutPriority(1)
                    Spacer(minLength: 12)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 18) {
                            Text(L("← → · Пробел · Жест трекпада")).foregroundStyle(.secondary).fixedSize()
                            pageLayoutPicker
                        }
                        pageLayoutPicker
                    }
                }.font(.caption).monospacedDigit().padding(.horizontal, 18).padding(.vertical, 9)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            editor.updatePreview()
            if editor.readerPath.isEmpty { editor.readerPath = chapters.first?.id ?? "" }
            updateTitles()
        }
        .onChange(of: editor.previewRevision) { _, _ in
            if !allDocuments.contains(where: { $0.id == editor.readerPath }) { editor.readerPath = chapters.first?.id ?? "" }
            updateTitles()
        }
    }

    private var pageStatus: String {
        let location = pagination.location
        if location.endPage > location.page {
            return LFormat("Страницы %d–%d из %d в главе", location.page, location.endPage, location.count)
        }
        return LFormat("Страница %d из %d в главе", location.page, location.count)
    }

    private var pageLayoutPicker: some View {
        Picker(L("Страниц в развороте"), selection: $preferences.readerPageSpread) {
            Label(L("Одна страница"), systemImage: "rectangle").tag(false)
            Label(L("Две страницы"), systemImage: "rectangle.split.2x1").tag(true)
        }
        .labelStyle(.iconOnly)
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .frame(width: 90)
        .accessibilityIdentifier("readerPageSpread")
        .help(L("Одна страница или разворот. В узком окне разворот временно заменяется одной страницей."))
    }

    private func select(_ path: String) { editor.readerPath = path; editor.readerFragment = nil }
    private func move(_ offset: Int) {
        guard let index = selectedIndex, chapters.indices.contains(index + offset) else { return }
        select(chapters[index + offset].id)
    }
    private func navigate(_ url: URL) {
        guard let root = editor.previewRootURL,
              let resource = allDocuments.first(where: { ReaderDocumentBuilder.canonicalPath(root.appendingPathComponent($0.id)) == ReaderDocumentBuilder.canonicalPath(url) }) else { return }
        editor.readerPath = resource.id
        editor.readerFragment = URLComponents(url: url, resolvingAgainstBaseURL: false)?.fragment
    }
    private func updateTitles() {
        chapterTitles = Dictionary(chapters.map { ($0.id, chapterTitle($0)) }, uniquingKeysWith: { first, _ in first })
    }
    private func chapterTitle(_ chapter: EPUBResource) -> String {
        guard let text = try? editor.document.text(for: chapter.id),
              let regex = try? NSRegularExpression(pattern: "(?is)<(?:[A-Za-z_][\\w.-]*:)?(?:h1|h2|title)\\b[^>]*>(.*?)</(?:[A-Za-z_][\\w.-]*:)?(?:h1|h2|title)\\s*>"),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return chapter.name }
        let title = String(text[range]).replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&quot;", with: "\"").trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? chapter.name : String(title.prefix(180))
    }
}
