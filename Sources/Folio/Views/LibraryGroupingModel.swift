import Combine
import Foundation

/// Grouping/sorting a large catalog belongs to catalog/filter changes, not to
/// every selection, focus or slider update in LibraryView.
@MainActor
final class LibraryGroupingModel: ObservableObject {
    @Published private(set) var sidebarAuthors: [LibraryAuthorNode] = []
    @Published private(set) var filteredAuthors: [LibraryAuthorNode] = []
    private weak var store: LibraryStore?
    private var subscriptions: Set<AnyCancellable> = []
    private var pendingCatalogChange = false
    private var updateScheduled = false
    private var observationGeneration = 0

    func observe(_ store: LibraryStore) {
        guard self.store !== store || subscriptions.isEmpty else { return }
        stopObserving()
        self.store = store
        store.$books.sink { [weak self] _ in self?.schedule(catalogChanged: true) }.store(in: &subscriptions)
        store.$query.removeDuplicates().sink { [weak self] _ in self?.schedule(catalogChanged: false) }.store(in: &subscriptions)
        store.$filter.removeDuplicates().sink { [weak self] _ in self?.schedule(catalogChanged: false) }.store(in: &subscriptions)
    }

    func stopObserving() {
        subscriptions.removeAll()
        store = nil
        observationGeneration += 1
        updateScheduled = false
        pendingCatalogChange = false
    }

    private func schedule(catalogChanged: Bool) {
        pendingCatalogChange = pendingCatalogChange || catalogChanged
        guard !updateScheduled else { return }
        updateScheduled = true
        let generation = observationGeneration
        // Published emits before its property's storage changes. Read the
        // final values on the next turn, coalescing a search/filter transaction.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.observationGeneration == generation, let store = self.store else { return }
            self.updateScheduled = false
            let rebuildSidebar = self.pendingCatalogChange
            self.pendingCatalogChange = false
            if rebuildSidebar { self.sidebarAuthors = LibraryTree.authors(store.books, includeCoauthors: true) }
            self.filteredAuthors = LibraryTree.authors(store.filteredBooks, includeCoauthors: false)
        }
    }
}
