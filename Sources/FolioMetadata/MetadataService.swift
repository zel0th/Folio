import Foundation
import ImageIO
import FolioCore

public enum MetadataSource: String, CaseIterable, Identifiable, Sendable {
    case litres, openLibrary, googleBooks
    public var id: String { rawValue }
    public var title: String {
        switch self { case .litres: return "Литрес"; case .openLibrary: return "Open Library"; case .googleBooks: return "Google Books" }
    }
}

public struct MetadataCandidate: Identifiable, Sendable {
    public var id: String
    public var metadata: BookMetadata
    public var coverURL: URL?
    public var sourceURL: URL?
    public var source: String
    public init(id: String, metadata: BookMetadata, coverURL: URL? = nil, sourceURL: URL? = nil, source: String) {
        self.id = id; self.metadata = metadata; self.coverURL = coverURL; self.sourceURL = sourceURL; self.source = source
    }
}

public enum MetadataError: LocalizedError, Equatable {
    case invalidURL, emptyQuery, responseTooLarge, invalidResponse, noBookMetadata, googleAPIKeyRequired
    case http(Int), providerUnavailable(String)
    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "Нужна ссылка HTTPS на общедоступную страницу книги. Локальные адреса не поддерживаются."
        case .emptyQuery: return "Введите название, автора или ISBN книги."
        case .responseTooLarge: return "Сайт прислал слишком большой файл."
        case .invalidResponse: return "Не удалось прочитать ответ сайта."
        case .noBookMetadata: return "На странице не найдены метаданные книги. Попробуйте прямую ссылку на книгу или другой источник."
        case .googleAPIKeyRequired: return "Для Google Books требуется собственный API-ключ. Укажите его в настройках. Без ключа доступен Open Library."
        case .http(let code): return "Сайт вернул ошибку HTTP \(code). Попробуйте другой источник или повторите позже."
        case .providerUnavailable(let name): return "\(name) не предоставил результаты. Откройте сайт в браузере и вставьте прямую ссылку на страницу книги."
        }
    }
}

/// Public metadata requests happen only after a user starts a search or supplies a URL.
/// No EPUB contents, filesystem paths, accounts or cookies are sent to providers.
public struct MetadataService: Sendable {
    private let googleAPIKey: String?
    public init(googleAPIKey: String? = nil) {
        let value = googleAPIKey ?? UserDefaults.standard.string(forKey: "googleBooksAPIKey")
        self.googleAPIKey = value?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func search(query: String, source: MetadataSource) async throws -> [MetadataCandidate] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { throw MetadataError.emptyQuery }
        if query.lowercased().hasPrefix("https://") || query.lowercased().hasPrefix("http://") {
            guard let url = URL(string: query) else { throw MetadataError.invalidURL }
            return [try await fetchPage(url: url)]
        }
        switch source {
        case .openLibrary:
            let url = try Self.endpoint("https://openlibrary.org/search.json", ["q":query, "limit":"20", "fields":"key,title,author_name,first_publish_year,cover_i"])
            return try MetadataParser.openLibrary(await load(url, limit: 4_000_000))
        case .googleBooks:
            guard let key = googleAPIKey, !key.isEmpty else { throw MetadataError.googleAPIKeyRequired }
            let url = try Self.endpoint("https://www.googleapis.com/books/v1/volumes", ["q":query,"maxResults":"20","printType":"books","key":key])
            return try MetadataParser.googleBooks(await load(url, limit: 4_000_000))
        case .litres:
            let url = try Self.endpoint("https://www.litres.ru/search/", ["q": query])
            let data = try await load(url, limit: 8_000_000)
            guard let html = String(data: data, encoding: .utf8) else { throw MetadataError.invalidResponse }
            let candidates = MetadataParser.litresSearch(html: html, baseURL: url)
            guard !candidates.isEmpty else { throw MetadataError.providerUnavailable("Литрес") }
            // A bounded number of public book pages improves incomplete search-card metadata.
            // Keep each card if a page is temporarily blocked; the user can still inspect its source.
            return await withTaskGroup(of: (Int, MetadataCandidate).self) { group in
                var result = Array(candidates.prefix(12))
                for (index, candidate) in result.prefix(4).enumerated() {
                    group.addTask {
                        guard let page = candidate.sourceURL, let enriched = try? await fetchPage(url: page) else { return (index, candidate) }
                        return (index, enriched)
                    }
                }
                for await (index, candidate) in group { result[index] = candidate }
                return result
            }
        }
    }

    public func fetchPage(url: URL) async throws -> MetadataCandidate {
        let url = try Self.publicURL(url)
        let data = try await load(url, limit: 8_000_000)
        guard let html = String(data: data, encoding: .utf8) else { throw MetadataError.invalidResponse }
        return try MetadataParser.bookPage(html: html, url: url)
    }

    public func downloadCover(url: URL) async throws -> Data {
        let data = try await load(url, limit: 12_000_000)
        guard let image = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(image) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 20_000, height <= 20_000, width * height <= 50_000_000
        else { throw MetadataError.invalidResponse }
        return data
    }

    static func endpoint(_ base: String, _ parameters: [String: String]) throws -> URL {
        var parts = URLComponents(string: base)!
        parts.queryItems = parameters.sorted(by: {$0.key < $1.key}).map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = parts.url else { throw MetadataError.invalidURL }; return url
    }

    static func publicURL(_ url: URL) throws -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 443,
              let host = parts.host?.lowercased(), !host.isEmpty,
              host.contains("."), !host.hasSuffix(".local"), !host.hasSuffix(".localhost"),
              !host.hasSuffix(".internal"), !host.hasSuffix(".test"),
              !host.contains(":"), host != "localhost", !host.hasSuffix(".onion"),
              host.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-").contains($0) }),
              !host.split(separator: ".").allSatisfy({ UInt64($0) != nil })
        else { throw MetadataError.invalidURL }
        parts.scheme = "https"; parts.fragment = nil
        guard let result = parts.url else { throw MetadataError.invalidURL }; return result
    }

    private func load(_ url: URL, limit: Int) async throws -> Data {
        let url = try Self.publicURL(url)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 18
        configuration.timeoutIntervalForResource = 30
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        let delegate = PublicRedirectDelegate()
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue("Folio/0.1 (macOS EPUB metadata editor)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json, text/html, image/*;q=0.8", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw MetadataError.invalidResponse }
        guard (200...299).contains(http.statusCode) else { throw MetadataError.http(http.statusCode) }
        if response.expectedContentLength > Int64(limit) { throw MetadataError.responseTooLarge }
        var data = Data(); data.reserveCapacity(min(limit, max(0, Int(response.expectedContentLength))))
        for try await byte in bytes {
            if data.count >= limit { throw MetadataError.responseTooLarge }
            data.append(byte)
        }
        return data
    }
}

private final class PublicRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, let safeURL = try? MetadataService.publicURL(url), safeURL == url else {
            completionHandler(nil); return
        }
        completionHandler(request)
    }
}
