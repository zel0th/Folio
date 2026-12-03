import AppKit
import SwiftUI
import WebKit

struct CoverSearchBrowser: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var browser: CoverSearchBrowserModel
    private let onSelect: (Data) -> Void

    init(query: String, onSelect: @escaping (Data) -> Void) {
        _browser = StateObject(wrappedValue: CoverSearchBrowserModel(query: query))
        self.onSelect = onSelect
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L("Поиск обложки")).font(.title3.weight(.semibold))
                Spacer()
                Button(L("Отмена")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding()

            HStack(spacing: 10) {
                Picker(L("Источник"), selection: $browser.provider) {
                    ForEach(CoverSearchProvider.allCases) { provider in
                        Text(L(provider.title)).tag(provider)
                    }
                }
                .labelsHidden()
                .frame(width: 175)
                .onChange(of: browser.provider) { _, _ in browser.search() }
                TextField(L("Название книги или автор"), text: $browser.query)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { browser.search() }
                Button(L("Найти")) { browser.search() }
                    .disabled(browser.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal)

            HStack(spacing: 12) {
                Button { browser.webView.goBack() } label: { Image(systemName: "chevron.left") }
                    .help(L("Назад"))
                    .accessibilityLabel(L("Назад"))
                    .disabled(!browser.canGoBack)
                Button { browser.webView.goForward() } label: { Image(systemName: "chevron.right") }
                    .help(L("Вперёд"))
                    .accessibilityLabel(L("Вперёд"))
                    .disabled(!browser.canGoForward)
                Button { browser.reload() } label: { Image(systemName: "arrow.clockwise") }
                    .help(L("Обновить страницу"))
                    .accessibilityLabel(L("Обновить страницу"))
                Text(browser.pageHost).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Toggle(isOn: $browser.isPickingImage) {
                    Label(L("Выбрать изображение"), systemImage: "cursorarrow.click.2")
                }
                .toggleStyle(.button)
                .onChange(of: browser.isPickingImage) { _, _ in browser.updatePickerMode() }
            }
            .padding(.horizontal)
            .padding(.vertical, 10)

            Text(browser.isPickingImage
                 ? L("Нажмите на нужную картинку на странице. Для перехода по ссылкам выключите выбор изображения.")
                 : L("Откройте картинку нужного размера, затем нажмите «Выбрать изображение». Также можно нажать на картинку с клавишей ⌥."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)
                .padding(.bottom, 10)

            if let error = browser.errorMessage {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                    Text(error).font(.callout).textSelection(.enabled)
                    Spacer(minLength: 0)
                    Button { browser.errorMessage = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L("Скрыть сообщение"))
                }
                .padding(10)
                .background(.orange.opacity(0.12))
            }

            ProgressView(value: browser.isLoading ? browser.estimatedProgress : 0)
                .progressViewStyle(.linear)
                .opacity(browser.isLoading ? 1 : 0)
                .frame(height: 3)

            HSplitView {
                CoverSearchWebView(browser: browser)
                    .frame(minWidth: 560, minHeight: 400)
                preview
                    .frame(minWidth: 220, idealWidth: 245, maxWidth: 320)
            }
            Divider()
            HStack {
                Text(L("Если сайт просит войти или пройти проверку, выполните её на странице либо выберите другой источник."))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(L("Использовать обложку")) {
                    guard let cover = browser.selectedCover, !browser.isDownloading else { return }
                    onSelect(cover.data)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(browser.selectedCover == nil || browser.isDownloading)
            }
            .padding()
        }
        .frame(minWidth: 880, idealWidth: 1080, minHeight: 650, idealHeight: 760)
        .task { browser.startIfNeeded() }
        .onDisappear { browser.stop() }
    }

    private var preview: some View {
        VStack(spacing: 14) {
            Text(L("Предпросмотр обложки")).font(.headline)
            if browser.isDownloading {
                Spacer()
                ProgressView(L("Загрузка изображения…"))
                Button(L("Отменить загрузку")) { browser.cancelDownload() }
                Spacer()
            } else if let image = browser.selectedImage, let cover = browser.selectedCover {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel(L("Выбранная обложка"))
                Text("\(cover.width) × \(cover.height)").font(.caption).monospacedDigit()
                Text(browser.selectedImageHost).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Text(L("Обложка изменится после нажатия «Использовать обложку»."))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Spacer()
                Image(systemName: "photo").font(.system(size: 44)).foregroundStyle(.tertiary)
                Text(L("Выберите картинку на странице, чтобы посмотреть её перед применением."))
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
            }
        }
        .multilineTextAlignment(.center)
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

@MainActor
final class CoverSearchBrowserModel: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    @Published var query: String
    @Published var provider: CoverSearchProvider = .yandexImages
    @Published var isPickingImage = false
    @Published var errorMessage: String?
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var isLoading = false
    @Published private(set) var estimatedProgress = 0.0
    @Published private(set) var pageHost = ""
    @Published private(set) var isDownloading = false
    @Published private(set) var selectedCover: DownloadedCover?
    @Published private(set) var selectedImage: NSImage?
    @Published private(set) var selectedImageHost = ""

    let webView: WKWebView
    private var observations: [NSKeyValueObservation] = []
    private var imageTask: Task<Void, Never>?
    private var selectionID = UUID()
    private var frames: [WKFrameInfo] = []
    private var started = false

    init(query: String) {
        self.query = query
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.userContentController.addUserScript(WKUserScript(
            source: CoverImagePickerScript.source, injectionTime: .atDocumentEnd,
            forMainFrameOnly: false, in: .defaultClient))
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        configuration.userContentController.add(CoverPickerMessageHandler(owner: self),
                                                 contentWorld: .defaultClient,
                                                 name: CoverImagePickerScript.handlerName)
        observations = [
            webView.observe(\.canGoBack, options: [.new]) { [weak self] _, _ in self?.scheduleNavigationRefresh() },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] _, _ in self?.scheduleNavigationRefresh() },
            webView.observe(\.isLoading, options: [.new]) { [weak self] _, _ in self?.scheduleNavigationRefresh() },
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] _, _ in self?.scheduleNavigationRefresh() },
            webView.observe(\.url, options: [.new]) { [weak self] _, _ in self?.scheduleNavigationRefresh() }
        ]
    }

    func startIfNeeded() {
        guard !started else { return }
        started = true
        search()
    }

    func search() {
        errorMessage = nil
        let url = provider.searchURL(query: query)
        webView.load(URLRequest(url: url, timeoutInterval: 30))
    }

    func reload() {
        errorMessage = nil
        if webView.url == nil { search() } else { webView.reload() }
    }

    func stop() {
        webView.stopLoading()
        cancelDownload()
        frames.removeAll()
    }

    func cancelDownload() {
        selectionID = UUID()
        imageTask?.cancel()
        imageTask = nil
        isDownloading = false
    }

    private nonisolated func scheduleNavigationRefresh() {
        Task { @MainActor [weak self] in self?.refreshNavigationState() }
    }

    private func refreshNavigationState() {
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        isLoading = webView.isLoading
        estimatedProgress = webView.estimatedProgress
        pageHost = webView.url?.host ?? ""
    }

    func updatePickerMode() {
        // A history entry can restore its main frame without reinjecting scripts.
        updatePickerMode(in: nil)
        for frame in frames where !frame.isMainFrame { updatePickerMode(in: frame) }
    }

    private func updatePickerMode(in frame: WKFrameInfo?) {
        webView.evaluateJavaScript("window.__folioCoverPicker?.setEnabled(\(isPickingImage ? "true" : "false"))",
                                   in: frame, in: .defaultClient, completionHandler: nil)
    }

    fileprivate func receive(_ message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        if type == "ready" {
            if frames.count < 100 { frames.append(message.frameInfo) }
            updatePickerMode(in: message.frameInfo)
            return
        }
        guard type == "image", let values = body["urls"] as? [String], values.count <= 8 else { return }
        let urls = values.filter { $0.count <= 16384 }.compactMap(URL.init(string:)).filter(CoverImageURLPolicy.permits)
        guard !urls.isEmpty else {
            errorMessage = L("Не удалось получить адрес изображения. Откройте оригинал картинки или выберите другую.")
            return
        }
        selectImage(urls, referringPage: message.frameInfo.request.url ?? webView.url)
    }

    private func selectImage(_ urls: [URL], referringPage: URL?) {
        cancelDownload()
        let requestID = selectionID
        isDownloading = true
        selectedCover = nil
        selectedImage = nil
        selectedImageHost = ""
        errorMessage = nil
        imageTask = Task { [weak self] in
            guard let self else { return }
            let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
            var lastError: Error?
            for url in urls {
                guard !Task.isCancelled, selectionID == requestID else { return }
                do {
                    let cover = try await CoverImageDownloader.download(url, referringPage: referringPage, cookies: cookies)
                    try Task.checkCancellation()
                    guard selectionID == requestID else { return }
                    selectedCover = cover
                    selectedImage = NSImage(data: cover.data)
                    selectedImageHost = url.host ?? ""
                    isDownloading = false
                    imageTask = nil
                    return
                } catch {
                    guard !Task.isCancelled, selectionID == requestID else { return }
                    lastError = error
                }
            }
            guard selectionID == requestID else { return }
            isDownloading = false
            imageTask = nil
            errorMessage = L("Не удалось загрузить изображение.") + " " + L(lastError?.localizedDescription ?? "")
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        frames.removeAll()
        errorMessage = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        refreshNavigationState()
        updatePickerMode()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { showNavigationError(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { showNavigationError(error) }

    private func showNavigationError(_ error: Error) {
        guard (error as NSError).code != NSURLErrorCancelled else { return }
        errorMessage = L("Не удалось открыть страницу. Попробуйте обновить её или выберите другой источник.") + " " + error.localizedDescription
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        errorMessage = L("Страница была закрыта WebKit. Нажмите «Обновить страницу».")
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url,
              CoverImageURLPolicy.permits(url) || (url.absoluteString == "about:blank" && navigationAction.targetFrame?.isMainFrame == false) else {
            if navigationAction.targetFrame?.isMainFrame != false {
                errorMessage = L("Этот адрес нельзя открыть в поиске обложек.")
            }
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if navigationResponse.isForMainFrame, let response = navigationResponse.response as? HTTPURLResponse, response.statusCode >= 400 {
            errorMessage = L("Сайт временно недоступен или ограничил доступ. Можно пройти проверку на странице, обновить её или выбрать другой источник.") + " (HTTP \(response.statusCode))"
        }
        decisionHandler(navigationResponse.canShowMIMEType ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url, CoverImageURLPolicy.permits(url) {
            webView.load(navigationAction.request)
        }
        return nil
    }
}

private struct CoverSearchWebView: NSViewRepresentable {
    let browser: CoverSearchBrowserModel

    func makeNSView(context: Context) -> WKWebView { browser.webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
    static func dismantleNSView(_ nsView: WKWebView, coordinator: ()) { nsView.stopLoading() }
}

@MainActor
private final class CoverPickerMessageHandler: NSObject, WKScriptMessageHandler {
    weak var owner: CoverSearchBrowserModel?

    init(owner: CoverSearchBrowserModel) { self.owner = owner }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        owner?.receive(message)
    }
}
