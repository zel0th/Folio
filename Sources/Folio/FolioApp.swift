import AppKit
import SwiftUI

@main
struct FolioApp: App {
    @NSApplicationDelegateAdaptor(FolioDelegate.self) private var appDelegate
    @StateObject private var preferences = AppPreferences.shared

    var body: some Scene {
        WindowGroup("Folio", id: "book", for: BookOpenRequest.self) { request in
            FolioScene(initialRequest: request.wrappedValue)
                .environmentObject(preferences)
                .environment(\.locale, preferences.locale)
                .preferredColorScheme(preferences.colorScheme)
                .tint(.orange)
        }
        .defaultSize(width: 1320, height: 840)
        .commands { FolioCommands() }
        Settings {
            FolioSettings()
                .environmentObject(preferences)
                .environment(\.locale, preferences.locale)
                .preferredColorScheme(preferences.colorScheme)
                .tint(.orange)
        }
    }
}

private struct ActiveStoreKey: FocusedValueKey { typealias Value = LibraryStore }
extension FocusedValues {
    var folioStore: LibraryStore? {
        get { self[ActiveStoreKey.self] }
        set { self[ActiveStoreKey.self] = newValue }
    }
}

private struct FolioScene: View {
    let initialRequest: BookOpenRequest?
    // Every window/native tab owns its navigation, query and edit session.
    @StateObject private var store: LibraryStore
    @EnvironmentObject private var preferences: AppPreferences
    @FolioState private var initialized = false
    @Environment(\.openWindow) private var openWindow

    init(initialRequest: BookOpenRequest?) {
        self.initialRequest = initialRequest
        _store = StateObject(wrappedValue: LibraryStore(loadLibrary: initialRequest == nil))
    }

    var body: some View {
        Group {
            if let editor = store.editor {
                EditorWorkspace(editor: editor)
                    .environmentObject(store)
                    .navigationTitle(editor.metadata.title)
                    .sheet(isPresented: $store.showingMetadataSearch) { MetadataSearchView(editor: editor) }
                    .alert(L("Не удалось выполнить действие"), isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
                        Button(L("Понятно"), role: .cancel) { store.errorMessage = nil }
                    } message: { Text(L(store.errorMessage ?? "")) }
            } else {
                LibraryView().environmentObject(store)
            }
        }
        .frame(minWidth: 1000, minHeight: 660)
        .background(WindowCloseGuard(store: store))
        .focusedSceneValue(\.folioStore, store)
        .environment(\.locale, preferences.locale)
        .preferredColorScheme(preferences.colorScheme)
        .onAppear {
            guard !initialized else { return }
            initialized = true
            if let request = initialRequest { store.openDocument(request) }
        }
        .onOpenURL { url in
            guard url.pathExtension.lowercased() == "epub" else { return }
            openWindow(id: "book", value: BookOpenRequest(url: url, mode: "reader"))
        }
    }
}

private struct FolioCommands: Commands {
    @FocusedValue(\.folioStore) private var store
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var preferences = AppPreferences.shared

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(L("Новая вкладка библиотеки")) { openWindow(id: "book") }.keyboardShortcut("t")
            Button(L("Добавить EPUB…")) { store?.importBooks() }.keyboardShortcut("o").disabled(store == nil)
            Button(L("Выбрать папку библиотеки…")) { store?.chooseLibrary() }.keyboardShortcut("o", modifiers: [.command, .shift]).disabled(store == nil)
        }
        CommandGroup(replacing: .saveItem) {
            Button(L("Сохранить EPUB")) { store?.saveEditor() }.keyboardShortcut("s").disabled(store?.editor == nil)
        }
        CommandGroup(after: .saveItem) {
            Button(L("Закрыть")) { NSApp.keyWindow?.performClose(nil) }.keyboardShortcut("w")
        }
        CommandMenu(L("Библиотека")) {
            Button(L("Обновить")) { store?.refresh() }.keyboardShortcut("r").disabled(store?.isBusy != false)
            Button(L("Упорядочить имена файлов…")) { store?.renameLibrary() }.disabled(store?.books.isEmpty != false || store?.isBusy == true)
            Button(L("Вернуть исключённые книги")) { store?.restoreExcludedBooks() }.disabled(store?.hasExcludedBooks != true)
            if let book = store?.selectedBook {
                Button(L("Удалить книгу…")) { store?.requestRemoval(book) }
            }
            Divider()
            Button(L("Открыть папку резервных копий")) {
                let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Folio/Backups")
                try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                NSWorkspace.shared.open(url)
            }
        }
    }
}

private struct WindowCloseGuard: NSViewRepresentable {
    let store: LibraryStore
    func makeNSView(context: Context) -> CloseGuardView { CloseGuardView(store: store) }
    func updateNSView(_ nsView: CloseGuardView, context: Context) { nsView.attachIfNeeded() }

    final class CloseGuardView: NSView {
        private weak var store: LibraryStore?
        init(store: LibraryStore) { self.store = store; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attachIfNeeded()
        }
        func attachIfNeeded() {
            guard let window else { return }
            FolioWindowLifecycle.install(on: window, isLibrary: { [weak store] in
                guard let store else { return false }
                return store.editor == nil
            }) { [weak store] in
                store?.confirmEditorCanClose() ?? true
            }
        }
    }
}

@MainActor
final class FolioDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) { NSWindow.allowsAutomaticWindowTabbing = true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        LibraryStore.prepareToQuit() ? .terminateNow : .terminateCancel
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
