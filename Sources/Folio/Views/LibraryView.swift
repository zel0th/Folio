import SwiftUI
import AppKit
import FolioCore

struct LibraryView: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var preferences = AppPreferences.shared
    @StateObject private var grouping = LibraryGroupingModel()
    @StateObject private var validation: LibraryValidationSession

    private let sourceRequestHandler: ((BookOpenRequest) -> Void)?

    init(validationSession: LibraryValidationSession? = nil, sourceRequestHandler: ((BookOpenRequest) -> Void)? = nil) {
        self.sourceRequestHandler = sourceRequestHandler
        _validation = StateObject(wrappedValue: validationSession ?? LibraryValidationSession())
    }
    @AppStorage("folio.libraryViewStyle") private var viewStyle = 0
    @AppStorage("folio.libraryBookScale") private var bookScale = 1.0
    @FocusState private var collectionFocused: Bool
    @FolioState private var inspectorVisible = true
    @FolioState private var sidebarVisible = true
    @FolioState private var collapsedListGroups: Set<String> = []
    @FolioState private var expandedSidebarGroups: Set<String> = []
    @State private var recentBooks: [BookItem] = []
    private enum MaintenanceSheet: String, Identifiable {
        case batch, duplicates, fullText
        var id: String { rawValue }
    }
    @State private var maintenance: MaintenanceSheet?

    private var sidebarAuthors: [LibraryAuthorNode] { grouping.sidebarAuthors }
    private var listAuthors: [LibraryAuthorNode] { grouping.filteredAuthors }

    var body: some View {
        libraryColumns
        .searchable(text: $store.query, placement: .toolbar, prompt: L("Название, автор или цикл"))
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { sidebarVisible.toggle() } label: {
                    Label(L(sidebarVisible ? "Скрыть боковую панель" : "Показать боковую панель"), systemImage: "sidebar.left")
                }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button { maintenance = .fullText } label: {
                    Label(L("Поиск по тексту книг"), systemImage: "doc.text.magnifyingglass")
                }
                .help(L("Поиск по тексту книг"))
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .accessibilityIdentifier("library-text-search")
                .disabled(store.books.isEmpty || store.isBusy)
                Button(action: store.importBooks) { Label(L("Добавить EPUB"), systemImage: "plus") }
                    .help(L("Добавить EPUB в библиотеку (⌘O)")).disabled(store.isBusy)
                Button(action: store.refresh) { Label(L("Обновить"), systemImage: "arrow.clockwise") }
                    .help(L("Обновить библиотеку")).disabled(store.isBusy || store.libraryURL == nil)
                Picker(L("Вид"), selection: $viewStyle) {
                    Image(systemName: "square.grid.2x2").tag(0).help(L("Обложки"))
                    Image(systemName: "list.bullet.indent").tag(1).help(L("Дерево книг"))
                    Image(systemName: "rectangle.grid.1x2").tag(2).help(L("Дерево с обложками"))
                }.pickerStyle(.segmented).frame(width: 114)
                    .accessibilityIdentifier("library-view-mode")
                Menu {
                    Button(L("Пакетное изменение метаданных")) { maintenance = .batch }
                        .disabled(store.filteredBooks.isEmpty)
                    Button(L("Поиск дубликатов")) { maintenance = .duplicates }
                        .disabled(store.books.isEmpty)
                } label: { Label(L("Обслуживание библиотеки"), systemImage: "ellipsis.circle") }
                    .disabled(store.isBusy || store.libraryURL == nil)
                Button { inspectorVisible.toggle() } label: { Label(L("Сведения о книге"), systemImage: "sidebar.right") }
                    .help(L("Показать сведения о книге"))
            }
        }
        .sheet(item: $maintenance) { action in
            switch action {
            case .batch: BatchMetadataView(store: store, books: store.filteredBooks, onClose: { maintenance = nil })
            case .duplicates:
                DuplicateBooksView(books: store.books, reveal: store.reveal, onClose: { maintenance = nil },
                    catalogGeneration: store.duplicateCatalogGeneration,
                    catalogStillCurrent: { generation in
                        generation == store.duplicateCatalogGeneration && !store.isBusy
                    })
            case .fullText:
                LibraryTextSearchView(books: store.books.map {
                    LibraryTextSearchBook(url: $0.id, title: bookTitle($0), author: $0.metadata.authors.joined(separator: ", "))
                }, onClose: { maintenance = nil }, open: { hit in
                    guard LibraryValidationStamp.read(hit.book.url) == hit.stamp else {
                        store.errorMessage = L("Файл изменён. Повторите поиск.")
                        return
                    }
                    maintenance = nil
                    let request = BookOpenRequest(url: hit.book.url, mode: "reader", searchChapter: hit.chapter, searchStamp: hit.stamp)
                    DispatchQueue.main.async { openWindow(id: "book", value: request) }
                })

            }
        }
        .navigationTitle(L("Библиотека"))
        .tint(.orange)
        .frame(minWidth: 980, minHeight: 650)
        .onAppear { grouping.observe(store); updateRecent(); validation.select(store.selection) }
        .onChange(of: store.books) { _, _ in updateRecent() }
        .onReceive(NotificationCenter.default.publisher(for: ReadingPositionFile.didChangeRecent)) { _ in updateRecent() }
        .onDisappear { grouping.stopObserving(); validation.cancel() }
        .onChange(of: store.selection) { _, next in validation.select(next) }
        .onChange(of: store.filter) { _, _ in
            if !store.filteredBooks.contains(where: { $0.id == store.selection }) { store.selection = store.filteredBooks.first?.id }
        }
        .alert(L("Не удалось выполнить действие"), isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button(L("Понятно"), role: .cancel) { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "") }
    }

    @ViewBuilder private var libraryColumns: some View {
        let columns = LibrarySplitView(sidebarVisible: $sidebarVisible, inspectorVisible: $inspectorVisible,
                                       sidebar: AnyView(sidebar), collection: AnyView(collection), inspector: AnyView(inspector))
        if #available(macOS 27, *) {
            // NSSplitViewController owns the native titlebar backing on macOS
            // 27. Give it the full top region so that backing stays behind the
            // toolbar; its child hosts retain their normal content safe areas.
            columns.ignoresSafeArea(.container, edges: .top)
        } else {
            columns
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            sidebarList.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            sidebarFooter
                .background(Color(nsColor: .windowBackgroundColor))
        }
    }

    private var sidebarList: some View {
        List(selection: Binding<LibraryFilter?>(get: { store.filter }, set: store.requestSidebarSelection)) {
            Section(L("Библиотека")) {
                Label(L("Все книги"), systemImage: "books.vertical").badge(store.books.count).tag(LibraryFilter.all)
            }
            if !recentBooks.isEmpty {
                Section(L("Продолжить чтение")) {
                    ForEach(recentBooks) { book in
                        Button { openBook(book, mode: "reader") } label: {
                            Label(bookTitle(book), systemImage: "book.pages").lineLimit(1).help(book.metadata.title)
                        }.buttonStyle(.plain)
                    }
                }
            }
            if !sidebarAuthors.isEmpty {
                Section(L("Авторы")) {
                    ForEach(sidebarAuthors) { author in
                        DisclosureGroup(isExpanded: sidebarExpansion("author:" + author.id)) {
                            ForEach(author.cycles) { cycle in
                                DisclosureGroup(isExpanded: sidebarExpansion("cycle:" + author.id + "\u{1F}" + cycle.id)) {
                                    ForEach(cycle.books) { book in sidebarBook(book) }
                                } label: {
                                    Label(cycle.name, systemImage: "square.stack").lineLimit(1).help(cycle.name)
                                }
                                .tag(LibraryFilter.authorSeries(author.author, cycle.name))
                            }
                            ForEach(author.standalone) { book in sidebarBook(book) }
                        } label: {
                            Label(authorName(author.author), systemImage: "person").lineLimit(1).help(authorName(author.author))
                        }
                        .tag(LibraryFilter.author(author.author))
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func updateRecent() { recentBooks = ReadingPositionFile.recentBooks(in: store.books) }

    private var sidebarFooter: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: store.chooseLibrary) {
                Label(L(store.libraryURL == nil ? "Выбрать папку" : "Папка библиотеки"), systemImage: "folder")
            }.buttonStyle(.borderless).disabled(store.isBusy)
            if store.hasExcludedBooks {
                Button(action: store.restoreExcludedBooks) {
                    Label(L("Восстановить скрытые книги"), systemImage: "eye")
                }.buttonStyle(.borderless).font(.caption).disabled(store.isBusy)
            }
            if let folder = store.libraryURL {
                Text(folder.lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1).help(folder.path)
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("library-folder-footer")
    }

    private func sidebarBook(_ book: BookItem) -> some View {
        Label(bookTitle(book), systemImage: "book.closed")
            .lineLimit(1).help(book.metadata.title)
            .tag(LibraryFilter.book(book.id))
            .onTapGesture(count: 2) { openBook(book, mode: "reader") }
            .contextMenu { bookMenu(book) }
    }

    private var collection: some View {
        VStack(spacing: 0) {
            collectionContent.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack(spacing: 8) {
                if store.isBusy { ProgressView().controlSize(.small) }
                Text(store.status.isEmpty ? LFormat("Книг: %d", store.filteredBooks.count) : store.status).lineLimit(1)
                Spacer()
                HStack(spacing: 5) {
                    Image(systemName: "book.closed").font(.system(size: 10)).accessibilityHidden(true)
                    Slider(value: scaleBinding, in: LibraryGridMetrics.scaleRange, step: 0.05)
                        .frame(width: 88)
                        .accessibilityIdentifier("library-book-scale")
                        .accessibilityLabel(L("Масштаб книг"))
                        .accessibilityValue("\(Int(LibraryGridMetrics.clampedScale(bookScale) * 100))%")
                        .help(L("Масштаб книг"))
                    Image(systemName: "book.closed").font(.system(size: 15)).accessibilityHidden(true)
                }
                .disabled(viewStyle == 1)
                .help(viewStyle == 1 ? L("Масштаб доступен в режимах с обложками") : L("Масштаб книг"))
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 18).padding(.vertical, 10)
        }
    }

    @ViewBuilder private var inspector: some View {
        if let book = store.selectedBook {
            BookInspector(book: book, validation: validation, openBook: { mode in openBook(book, mode: mode) }, filterByAuthor: filterByAuthor, openSource: { request in
                if let sourceRequestHandler { sourceRequestHandler(request) }
                else { openWindow(id: "book", value: request) }
            })
        } else {
            ContentUnavailableView(L("Выберите книгу"), systemImage: "book.closed", description: Text(L("Здесь появятся обложка и сведения.")))
        }
    }

    @ViewBuilder private var collectionContent: some View {
        if store.books.isEmpty && !store.isBusy {
            ContentUnavailableView {
                Label(L("Место для ваших книг"), systemImage: "books.vertical")
            } description: {
                Text(L("Выберите папку с EPUB или добавьте книги.\nВсе книги хранятся в одном каталоге."))
            } actions: {
                HStack {
                    Button(L("Выбрать папку"), action: store.chooseLibrary)
                    Button(L("Добавить EPUB…"), action: store.importBooks).buttonStyle(.borderedProminent)
                }
            }
        } else if store.filteredBooks.isEmpty && !store.isBusy {
            ContentUnavailableView.search(text: store.query)
        } else if viewStyle == 1 {
            treeList
        } else {
            coverBrowser(grouped: viewStyle == 2)
        }
    }

    private var scaleBinding: Binding<Double> {
        Binding(get: { LibraryGridMetrics.clampedScale(bookScale) },
                set: { bookScale = LibraryGridMetrics.clampedScale($0) })
    }

    private func coverBrowser(grouped: Bool) -> some View {
        GeometryReader { geometry in
            let metrics = LibraryGridMetrics(containerWidth: geometry.size.width, scale: bookScale)
            ScrollViewReader { proxy in
                ScrollView {
                    if grouped {
                        LazyVStack(alignment: .leading, spacing: 24) {
                            ForEach(listAuthors) { author in
                                authorCoverSection(author, metrics: metrics)
                            }
                        }.padding(LibraryGridMetrics.padding)
                    } else {
                        coverGrid(store.filteredBooks, metrics: metrics).padding(LibraryGridMetrics.padding)
                    }
                }
                .focusable(interactions: .edit)
                .focused($collectionFocused)
                .focusEffectDisabled()
                .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow], phases: [.down, .repeat]) { press in
                    guard press.modifiers.intersection([.command, .option, .control, .shift]).isEmpty else { return .ignored }
                    return moveSelection(press.key, columns: metrics.columns, grouped: grouped) ? .handled : .ignored
                }
                .onKeyPress(.return) {
                    guard let book = store.filteredBooks.first(where: { $0.id == store.selection }) else { return .ignored }
                    openBook(book, mode: "reader")
                    return .handled
                }
                .onChange(of: store.selection) { _, selection in
                    if let selection { proxy.scrollTo(selection, anchor: .center) }
                }
                .accessibilityIdentifier(grouped ? "library-grouped-covers" : "library-covers")
            }
        }
    }

    private func authorCoverSection(_ author: LibraryAuthorNode, metrics: LibraryGridMetrics) -> some View {
        DisclosureGroup(isExpanded: listExpansion("author:" + author.id)) {
            LazyVStack(alignment: .leading, spacing: 22) {
                ForEach(author.cycles) { cycle in
                    DisclosureGroup(isExpanded: listExpansion("cycle:" + author.id + "\u{1F}" + cycle.id)) {
                        coverGrid(cycle.books, metrics: metrics).padding(.top, 10)
                    } label: {
                        groupHeading(cycle.name, systemImage: "square.stack", count: cycle.books.count)
                    }
                }
                if !author.standalone.isEmpty {
                    coverGrid(author.standalone, metrics: metrics)
                }
            }.padding(.top, 12)
        } label: {
            groupHeading(authorName(author.author), systemImage: "person", count: author.books.count)
        }
        .disclosureGroupStyle(LibraryCoverDisclosureStyle())
        .accessibilityIdentifier("library-author-covers-" + author.id)
    }

    private func groupHeading(_ title: String, systemImage: String, count: Int) -> some View {
        HStack(spacing: 8) {
            Label(title, systemImage: systemImage).font(.headline)
            Spacer()
            Text("\(count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }.padding(.vertical, 4)
    }

    private func coverGrid(_ books: [BookItem], metrics: LibraryGridMetrics) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(metrics.tileWidth), spacing: LibraryGridMetrics.spacing), count: metrics.columns),
                  alignment: .leading, spacing: 28) {
            ForEach(books) { book in
                Button {
                    store.selection = book.id
                    inspectorVisible = true
                    collectionFocused = true
                } label: {
                    BookTile(book: book, isSelected: store.selection == book.id)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .simultaneousGesture(TapGesture(count: 2).onEnded { openBook(book, mode: "reader") })
                .contextMenu { bookMenu(book) }
                .id(book.id)
                .accessibilityLabel("\(book.metadata.title), \(book.metadata.authors.joined(separator: ", "))")
                .accessibilityAddTraits(store.selection == book.id ? [.isSelected] : [])
            }
        }
    }

    private func visibleBookGroups(grouped: Bool) -> [[URL]] {
        guard grouped else { return [store.filteredBooks.map(\.id)] }
        return listAuthors.flatMap { author -> [[URL]] in
            guard !collapsedListGroups.contains("author:" + author.id) else { return [] }
            let cycles = author.cycles.filter { !collapsedListGroups.contains("cycle:" + author.id + "\u{1F}" + $0.id) }
            return cycles.map { $0.books.map(\.id) } + [author.standalone.map(\.id)]
        }
    }

    private func moveSelection(_ key: KeyEquivalent, columns: Int, grouped: Bool) -> Bool {
        let direction: LibraryBookDirection
        switch key {
        case .leftArrow: direction = .left
        case .rightArrow: direction = .right
        case .upArrow: direction = .up
        case .downArrow: direction = .down
        default: return false
        }
        let rows = LibraryBookNavigation.rows(groups: visibleBookGroups(grouped: grouped), columns: columns)
        guard let destination = LibraryBookNavigation.destination(from: store.selection, direction: direction, rows: rows) else { return false }
        store.selection = destination
        return true
    }

    // A native-backed SwiftUI List with a synchronous selection binding and
    // nested disclosure rows could reenter NSTableView on macOS 26 when the
    // tree mode was first created in multiple hosted windows. Use the same
    // lazy SwiftUI scroll surface as cover mode; its rows own selection and
    // navigation explicitly instead of selecting a native table during layout.
    private var treeList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(listAuthors) { author in
                        DisclosureGroup(isExpanded: listExpansion("author:" + author.id)) {
                            LazyVStack(alignment: .leading, spacing: 4) {
                                ForEach(author.cycles) { cycle in
                                    DisclosureGroup(isExpanded: listExpansion("cycle:" + author.id + "\u{1F}" + cycle.id)) {
                                        LazyVStack(alignment: .leading, spacing: 2) {
                                            ForEach(cycle.books) { book in listBook(book) }
                                        }
                                    } label: {
                                        HStack {
                                            Label(cycle.name, systemImage: "square.stack").font(.headline)
                                            Spacer()
                                            Text("\(cycle.books.count)").foregroundStyle(.secondary).monospacedDigit()
                                        }.padding(.vertical, 7)
                                    }
                                }
                                ForEach(author.standalone) { book in listBook(book) }
                            }
                        } label: {
                            HStack {
                                Label(authorName(author.author), systemImage: "person").font(.headline)
                                Spacer()
                                Text("\(author.books.count)").foregroundStyle(.secondary).monospacedDigit()
                            }.padding(.vertical, 9)
                        }
                    }
                }.padding(.horizontal, 16).padding(.vertical, 12)
            }
            .focusable(interactions: .edit)
            .focused($collectionFocused)
            .focusEffectDisabled()
            .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                guard press.modifiers.intersection([.command, .option, .control, .shift]).isEmpty else { return .ignored }
                return moveSelection(press.key, columns: 1, grouped: true) ? .handled : .ignored
            }
            .onKeyPress(.return) {
                guard let book = store.filteredBooks.first(where: { $0.id == store.selection }) else { return .ignored }
                openBook(book, mode: "reader")
                return .handled
            }
            // The grouped rows are only present when their authors/cycles are
            // expanded. Do not scroll to a hidden or superseded selection.
            .onReceive(grouping.$filteredAuthors) { _ in scheduleTreeScroll(proxy) }
            .onChange(of: store.selection) { _, _ in scheduleTreeScroll(proxy) }
            .accessibilityIdentifier("library-book-tree")
        }
    }

    private func scheduleTreeScroll(_ proxy: ScrollViewProxy) {
        guard let target = store.selection else { return }
        DispatchQueue.main.async {
            guard viewStyle == 1, store.selection == target,
                  visibleBookGroups(grouped: true).contains(where: { $0.contains(target) }) else { return }
            proxy.scrollTo(target, anchor: .center)
        }
    }

    private func listBook(_ book: BookItem) -> some View {
        let selected = store.selection == book.id
        return Button {
            if store.selection != book.id { store.selection = book.id }
            collectionFocused = true
        } label: {
            HStack(spacing: 14) {
                CoverView(data: book.inlineCoverForRendering, title: book.metadata.title, author: book.metadata.authors.first ?? "", compact: true, thumbnailURL: book.coverThumbnailURL).frame(width: 35, height: 49)
                VStack(alignment: .leading, spacing: 4) {
                    Text(bookTitle(book)).font(.body.weight(.medium)).lineLimit(2)
                    if book.metadata.authors.count > 1 {
                        Text(book.metadata.authors.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 12)
                Text(book.metadata.publicationYear).foregroundStyle(.secondary).monospacedDigit().frame(width: 46, alignment: .trailing)
            }
            .padding(.vertical, 5).padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.orange.opacity(0.12) : Color.clear, in: .rect(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Color.orange.opacity(0.55) : .clear, lineWidth: 1.5) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .simultaneousGesture(TapGesture(count: 2).onEnded { openBook(book, mode: "reader") })
        .contextMenu { bookMenu(book) }
        .id(book.id)
        .accessibilityLabel("\(book.metadata.title), \(book.metadata.authors.joined(separator: ", ")), \(book.metadata.publicationYear)")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func openBook(_ book: BookItem, mode: String) {
        openWindow(id: "book", value: BookOpenRequest(url: book.id, mode: mode))
    }

    private func filterByAuthor(_ author: String) {
        // Match the same normalized author value used by the sidebar tags.
        let name = author.trimmingCharacters(in: .whitespacesAndNewlines)
        store.query = ""
        store.filter = .author(name)
        expandedSidebarGroups.insert("author:" + name)
        for group in LibraryTree.authors(store.filteredBooks, includeCoauthors: false) {
            collapsedListGroups.remove("author:" + group.id)
            for cycle in group.cycles {
                collapsedListGroups.remove("cycle:" + group.id + "\u{1F}" + cycle.id)
            }
        }
        if !store.filteredBooks.contains(where: { sameBookURL($0.id, store.selection) }) {
            store.selection = store.filteredBooks.first?.id
        }
    }

    @ViewBuilder private func bookMenu(_ book: BookItem) -> some View {
        Button(L("Читать"), systemImage: "book") { openBook(book, mode: "reader") }
        Button(L("Редактировать"), systemImage: "square.and.pencil") { openBook(book, mode: "metadata") }
        Divider()
        Button(L("Показать в Finder"), systemImage: "folder") { store.reveal(book) }
        Button(L("Удалить книгу…"), systemImage: "trash", role: .destructive) { store.requestRemoval(book) }
    }

    private func sidebarExpansion(_ key: String) -> Binding<Bool> {
        Binding(get: { expandedSidebarGroups.contains(key) }, set: { if $0 { expandedSidebarGroups.insert(key) } else { expandedSidebarGroups.remove(key) } })
    }
    private func listExpansion(_ key: String) -> Binding<Bool> {
        Binding(get: { !collapsedListGroups.contains(key) }, set: { if $0 { collapsedListGroups.remove(key) } else { collapsedListGroups.insert(key) } })
    }
    private func authorName(_ name: String) -> String { name.isEmpty ? L("Неизвестный автор") : name }
    private func bookTitle(_ book: BookItem) -> String {
        book.metadata.series.isEmpty || book.metadata.seriesIndex.isEmpty ? book.metadata.title : "\(book.metadata.seriesIndex). \(book.metadata.title)"
    }
}

struct CoverView: View {
    let data: Data?
    let title: String
    let author: String
    var compact = false
    var thumbnailURL: URL? = nil
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { geometry in
            Group {
                if let thumbnailURL,
                   let image = LibraryThumbnailRenderCache.shared.image(at: thumbnailURL, maxPixel: Double(max(geometry.size.width, geometry.size.height) * displayScale)) {
                    Image(decorative: image, scale: 1).resizable().scaledToFit().frame(width: geometry.size.width, height: geometry.size.height)
                } else if let data, let image = NSImage(data: data) {
                    Image(nsImage: image).resizable().scaledToFit().frame(width: geometry.size.width, height: geometry.size.height)
                } else {
                    ZStack(alignment: .leading) {
                        LinearGradient(colors: [Color(red: 0.78, green: 0.31, blue: 0.08), Color(red: 0.38, green: 0.13, blue: 0.035)], startPoint: .topLeading, endPoint: .bottomTrailing)
                        Rectangle().fill(.white.opacity(0.08)).frame(width: 5).padding(.leading, 5)
                        if !compact {
                            VStack(alignment: .leading, spacing: 12) {
                                Image(systemName: "book.closed").font(.title3).foregroundStyle(.white.opacity(0.55))
                                Spacer(minLength: 0)
                                Text(title).font(.system(.title3, design: .serif, weight: .semibold)).lineLimit(5).foregroundStyle(.white)
                                Text(author).font(.caption).lineLimit(2).foregroundStyle(.white.opacity(0.65))
                            }.padding(18)
                        }
                    }
                }
            }
            .clipShape(.rect(cornerRadius: compact ? 3 : 6))
            .shadow(color: .black.opacity(0.14), radius: compact ? 2 : 7, x: 0, y: 4)
        }
        .accessibilityLabel(LFormat("Обложка: %@", title))
    }
}

private struct BookTile: View {
    let book: BookItem
    let isSelected: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CoverView(data: book.inlineCoverForRendering, title: book.metadata.title, author: book.metadata.authors.first ?? "", thumbnailURL: book.coverThumbnailURL).aspectRatio(0.68, contentMode: .fit)
            VStack(alignment: .leading, spacing: 4) {
                Text(book.metadata.title).font(.system(.body, weight: .medium)).lineLimit(2)
                Text(book.metadata.authors.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if !book.metadata.series.isEmpty {
                    Text(book.metadata.series).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }.frame(height: 62, alignment: .top)
        }
        .padding(10)
        .background(isSelected ? Color.orange.opacity(0.12) : Color.clear, in: .rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(isSelected ? Color.orange.opacity(0.55) : .clear, lineWidth: 1.5) }
        .contentShape(.rect)
    }
}

private struct BookInspector: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.colorScheme) private var colorScheme
    let book: BookItem
    let validation: LibraryValidationSession
    let openBook: (String) -> Void
    let filterByAuthor: (String) -> Void
    let openSource: (BookOpenRequest) -> Void
    private var creditedAuthors: [String] {
        var seen = Set<String>()
        return book.metadata.authors.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
    private var coverAspect: CGFloat {
        if let url = book.coverThumbnailURL, let aspect = LibraryThumbnailRenderCache.shared.aspect(at: url) {
            return max(0.2, min(3, aspect))
        }
        guard let data = book.inlineCoverForRendering, let image = NSImage(data: data), image.size.height > 0 else { return 0.68 }
        return max(0.2, min(3, image.size.width / image.size.height))
    }
    var body: some View {
        VStack(spacing: 0) {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                CoverView(data: book.inlineCoverForRendering, title: book.metadata.title, author: book.metadata.authors.first ?? "", thumbnailURL: book.coverThumbnailURL)
                    .aspectRatio(coverAspect, contentMode: .fit).frame(maxWidth: .infinity).padding(.top, 10)
                VStack(alignment: .leading, spacing: 8) {
                    Text(book.metadata.title).font(.title2.weight(.semibold)).textSelection(.enabled)
                    if creditedAuthors.isEmpty {
                        Text(L("Неизвестный автор")).foregroundStyle(.secondary)
                    } else {
                        ForEach(creditedAuthors, id: \.self) { author in
                            Button { filterByAuthor(author) } label: {
                                Text(author).underline().multilineTextAlignment(.leading)
                            }
                            .buttonStyle(.link)
                            .foregroundStyle(colorScheme == .dark ? Color.orange : Color(red: 0.70, green: 0.25, blue: 0.02))
                            .help(LFormat("Показать книги автора: %@", author))
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { bookActions }
                        .fixedSize(horizontal: true, vertical: false)
                    VStack(spacing: 10) { bookActions }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                    info("Цикл", book.metadata.series)
                    info("Книга в цикле", book.metadata.seriesIndex)
                    info("Год", book.metadata.publicationYear)
                    info("Язык", book.metadata.language)
                    info("Издатель", book.metadata.publisher)
                    info("Жанры", book.metadata.subjects.joined(separator: ", "))
                    info("Размер", ByteCountFormatter.string(fromByteCount: book.fileSize, countStyle: .file))
                }.font(.caption)
                if !book.metadata.description.isEmpty {
                    Divider()
                    Text(book.metadata.description).font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Divider()
                LibraryValidationView(bookURL: book.id, model: validation.quick, standard: validation.standard, repair: validation.repair, openSource: openSource, showFullAction: false, onPreview: { proxy.scrollTo("repair-status", anchor: .top) }).id(book.id)
                Divider()
                Text(book.id.lastPathComponent).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                HStack {
                    Button(L("Показать в Finder")) { store.reveal(book) }.buttonStyle(.link)
                    Spacer()
                    Button(role: .destructive) { store.requestRemoval(book) } label: { Image(systemName: "trash") }
                        .help(L("Удалить книгу…")).accessibilityLabel(L("Удалить книгу…"))
                }
            }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
        }
        }
        Divider()
        LibraryValidationFooter(bookURL: book.id, model: validation.quick, standard: validation.standard, repair: validation.repair, openSource: openSource)
        }
    }
    @ViewBuilder private var bookActions: some View {
        Button { openBook("reader") } label: {
            Label(L("Читать"), systemImage: "book")
                .fixedSize(horizontal: true, vertical: false).frame(maxWidth: .infinity)
        }.buttonStyle(.borderedProminent)
        Button { openBook("metadata") } label: {
            Label(L("Редактировать"), systemImage: "square.and.pencil")
                .fixedSize(horizontal: true, vertical: false).frame(maxWidth: .infinity)
        }
    }
    @ViewBuilder private func info(_ label: String, _ value: String) -> some View {
        if !value.isEmpty {
            GridRow(alignment: .top) {
                Text(L(label)).foregroundStyle(.secondary)
                Text(value).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}


/// A fixed, non-scrolling inspector footer. The user can reach the full
/// validation action even when long reports or book descriptions occupy the
/// scroll area; the button state follows the persistent validation session.
private struct LibraryValidationFooter: View {
    @EnvironmentObject private var store: LibraryStore
    let bookURL: URL
    @ObservedObject var model: LibraryValidationModel
    @ObservedObject var standard: EPUBCheckModel
    @ObservedObject var repair: LibraryRepairModel
    let openSource: (BookOpenRequest) -> Void

    private var idle: Bool { !model.isValidating && !standard.isRunning && !repair.busy && !repair.applying && !store.isBusy }
    private var currentReport: EPUBCheckResult? {
        guard let report = standard.result, sameBookURL(bookURL, report.url) else { return nil }
        return report
    }
    private var repairChoices: [LibraryRepairChoice] {
        guard let report = currentReport else { return [] }
        return LibraryRepairChoice.choices(in: report)
    }
    @State private var choiceIndex = 0
    private var choice: LibraryRepairChoice? {
        let choices = repairChoices
        return choices.indices.contains(choiceIndex) ? choices[choiceIndex] : choices.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                LibraryFullValidationButton(bookURL: bookURL, model: model, standard: standard, repair: repair)
                Spacer(minLength: 0)
            }
            if let report = currentReport, !repairChoices.isEmpty {
                Picker(L("Замечание"), selection: $choiceIndex) {
                    ForEach(Array(repairChoices.enumerated()), id: \.offset) { index, candidate in
                        Text(candidate.label).tag(index)
                    }
                }.pickerStyle(.menu).font(.caption).accessibilityIdentifier("library-repair-choice")
                    .disabled(!idle)
                if let choice {
                    LibraryNativeActionButton(title: L("Исправить ошибки"), identifier: "library-repair-start", enabled: idle && choice.canRepair) {
                        guard sameBookURL(store.selection, report.url) else { return }
                        repair.prepare(report: report, issue: choice.issue, location: choice.location)
                    }.fixedSize()
                    if !choice.canRepair {
                        Text(L("Для этого замечания нет однозначного исправления. Используйте редактор исходного кода."))
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(4)
                    }
                    LibraryNativeActionButton(title: L("Открыть исходный код"), identifier: "library-repair-footer-source", enabled: idle) {
                        guard sameBookURL(store.selection, report.url), LibraryValidationStamp.read(report.url) == report.stamp else {
                            standard.refresh(); store.errorMessage = L("Файл изменён. Повторите проверку."); return
                        }
                        openSource(BookOpenRequest(url: report.url, mode: "content", searchStamp: report.stamp,
                                                   sourcePath: choice.location.path, sourceLine: choice.location.line,
                                                   sourceColumn: choice.location.column))
                    }.fixedSize()
                }
            }
            if repair.busy && sameBookURL(repair.activeBook, bookURL) {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(L("Проверка исправления…")).font(.caption)
                    LibraryNativeActionButton(title: L("Отменить"), identifier: "library-repair-cancel", enabled: true) { repair.cancel() }.fixedSize()
                }
            }
            if repair.applying && sameBookURL(repair.activeBook, bookURL) {
                Text(L("Сохранение исправления…")).font(.caption)
            }
            if let error = repair.error, sameBookURL(repair.activeBook, bookURL) {
                Text(error).font(.caption).foregroundStyle(.orange).lineLimit(4)
                    .accessibilityIdentifier("library-repair-footer-error")
            }
            if let preview = repair.preview, sameBookURL(preview.source.url, bookURL) {
                Text(LFormat("Удалено замечаний: %d", preview.removed)).font(.caption.weight(.medium))
                LibraryNativeActionButton(title: L("Применить исправление"), identifier: "library-repair-apply", enabled: idle && store.canRepairBook(preview.source.url)) {
                    confirmAndApply(preview)
                }.fixedSize()
                LibraryNativeActionButton(title: L("Отмена"), identifier: "library-repair-discard", enabled: !repair.applying) { repair.cancel() }.fixedSize()
            }
            if standard.isRunning || model.isValidating {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(L("Проверка книги…")).font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if standard.isRunning {
                        Button(L("Отменить")) { standard.cancel() }
                    }
                }
            } else if let checked = standard.lastCheckedAt {
                Text(LFormat("Проверено: %@", checked.formatted(date: .omitted, time: .standard)))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: standard.lastCheckedAt) { _, _ in choiceIndex = 0 }
        .onChange(of: bookURL) { _, _ in choiceIndex = 0 }
    }

    private func confirmAndApply(_ preview: LibraryRepairPreview) {
        guard idle, store.canRepairBook(preview.source.url),
              LibraryValidationStamp.read(preview.source.url) == preview.source.stamp else {
            standard.refresh(); store.errorMessage = L("Файл изменён. Повторите проверку."); return
        }
        let alert = NSAlert()
        alert.messageText = L("Применить проверенное исправление?")
        func excerpt(_ text: String) -> String { text.count > 240 ? String(text.prefix(240)) + "…" : text }
        alert.informativeText = [preview.candidate.path,
                                 L("До") + ": " + excerpt(preview.candidate.before),
                                 L("После") + ": " + excerpt(preview.candidate.after),
                                 LFormat("Удалено замечаний: %d", preview.removed),
                                 L("Исходная книга будет заменена только после создания проверенной резервной копии.")].joined(separator: "\n\n")
        alert.addButton(withTitle: L("Применить исправление"))
        alert.addButton(withTitle: L("Отмена"))
        guard let window = NSApp.keyWindow else { return }
        alert.beginSheetModal(for: window) { response in
            Task { @MainActor in
                guard response == .alertFirstButtonReturn,
                      repair.preview?.stagedFingerprint == preview.stagedFingerprint,
                      sameBookURL(store.selection, preview.source.url),
                      store.canRepairBook(preview.source.url),
                      LibraryValidationStamp.read(preview.source.url) == preview.source.stamp else { return }
                repair.apply(store: store, quick: model, standard: standard)
            }
        }
    }
}

/// Stable report positions, not messages inferred from an arbitrary path.
private struct LibraryRepairChoice {
    let issue: EPUBCheckResult.Message
    let location: EPUBCheckResult.Message.Location
    var canRepair: Bool { ["RSC-005", "RSC-012"].contains(issue.ID) && (location.line ?? 0) > 0 }
    var label: String {
        let file = (location.path ?? "") as NSString
        let line = location.line.map { ":\($0)" } ?? ""
        let column = location.column.map { ":\($0)" } ?? ""
        return "\(issue.ID) · \(file.lastPathComponent)\(line)\(column)"
    }
    static func choices(in report: EPUBCheckResult) -> [Self] {
        let values = report.messages.prefix(100).flatMap { item in
            (item.locations ?? []).prefix(3).compactMap { loc -> Self? in
                guard let path = loc.path, !path.isEmpty else { return nil }
                return Self(issue: item, location: loc)
            }
        }
        // EPUBCheck reports are not necessarily in document order. Prefer
        // eligible positions, then source order, so an earlier blockquote
        // issue is not hidden behind a later unsupported RSC-005 attribute.
        // Eligibility is only a candidate, never a promise of a safe repair.
        let ordered = values.sorted { a, b in
            if a.canRepair != b.canRepair { return a.canRepair }
            if a.location.path != b.location.path { return (a.location.path ?? "") < (b.location.path ?? "") }
            if a.location.line != b.location.line { return (a.location.line ?? Int.max) < (b.location.line ?? Int.max) }
            if a.location.column != b.location.column { return (a.location.column ?? Int.max) < (b.location.column ?? Int.max) }
            return a.issue.ID < b.issue.ID
        }
        return ordered
    }
}
