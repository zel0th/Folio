import Foundation
import CoreGraphics
import ImageIO
import Darwin

/// The browser may suggest an image URL, but never a local file or an address on
/// the local machine/network. Redirects pass through the same policy.
enum CoverImageURLPolicy {
    static func permits(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.user == nil, url.password == nil,
              var host = url.host?.lowercased(), !host.isEmpty else { return false }
        host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
        guard host != "localhost", ![".localhost", ".local", ".internal", ".home", ".lan"].contains(where: host.hasSuffix) else { return false }
        var address = in_addr()
        if host.withCString({ inet_aton($0, &address) }) != 0 {
            return permitsIPv4(UInt32(bigEndian: address.s_addr))
        }
        var address6 = in6_addr()
        if host.withCString({ inet_pton(AF_INET6, $0, &address6) }) == 1 {
            let bytes = withUnsafeBytes(of: address6) { Array($0) }
            if bytes[0] & 0xfe == 0xfc || (bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80) || bytes[0] == 0xff { return false }
            if bytes.prefix(10).allSatisfy({ $0 == 0 }), bytes[10] == 0xff, bytes[11] == 0xff {
                let ipv4 = bytes.suffix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                return permitsIPv4(ipv4)
            }
            return !bytes.prefix(12).allSatisfy { $0 == 0 }
        }
        // Single-label names are commonly resolved through a local search domain.
        return host.contains(".") && !host.contains(":")
    }

    private static func permitsIPv4(_ address: UInt32) -> Bool {
        let first = address >> 24
        let second = (address >> 16) & 0xff
        return first != 0 && first != 10 && first != 127 && first < 224
            && !(first == 169 && second == 254)
            && !(first == 172 && (16...31).contains(second))
            && !(first == 192 && second == 168)
            && !(first == 100 && (64...127).contains(second))
            && !(first == 198 && (18...19).contains(second))
    }
}

struct DownloadedCover: Sendable {
    let data: Data
    let width: Int
    let height: Int
}

enum CoverDownloadError: LocalizedError {
    case unsafeURL, invalidResponse, httpStatus(Int), tooLarge, notImage, tooManyRedirects

    var errorDescription: String? {
        switch self {
        case .unsafeURL: return "Обложка должна загружаться по общедоступной ссылке HTTP или HTTPS."
        case .invalidResponse: return "Сайт не вернул изображение. Выберите другую картинку."
        case .httpStatus(let status): return "Не удалось загрузить обложку: ответ сайта \(status)."
        case .tooLarge: return "Изображение слишком велико. Выберите обложку до 20 МБ и 40 миллионов пикселей."
        case .notImage: return "По выбранной ссылке нет поддерживаемого изображения."
        case .tooManyRedirects: return "Сайт перенаправляет загрузку слишком много раз."
        }
    }
}

enum CoverImageDownloader {
    static let maximumBytes = 20 * 1_024 * 1_024

    static func download(_ url: URL, referringPage: URL?, cookies: [HTTPCookie]) async throws -> DownloadedCover {
        try await download(url, referringPage: referringPage, cookies: cookies, configuration: .ephemeral)
    }

    // An injectable configuration keeps networking regression tests offline.
    static func download(_ url: URL, referringPage: URL?, cookies: [HTTPCookie], configuration: URLSessionConfiguration) async throws -> DownloadedCover {
        guard CoverImageURLPolicy.permits(url) else { throw CoverDownloadError.unsafeURL }
        try Task.checkCancellation()
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 25
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage?.cookieAcceptPolicy = .always
        // Cookies retain their native domain/path restrictions. Never construct a
        // Cookie header that could accidentally follow a cross-site redirect.
        let host = url.host?.lowercased() ?? ""
        for cookie in cookies {
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if host == domain || host.hasSuffix("." + domain) {
                configuration.httpCookieStorage?.setCookie(cookie)
            }
        }
        var request = URLRequest(url: url)
        request.setValue("image/avif,image/webp,image/*;q=0.9,*/*;q=0.5", forHTTPHeaderField: "Accept")
        if let referringPage, CoverImageURLPolicy.permits(referringPage),
           var origin = URLComponents(url: referringPage, resolvingAgainstBaseURL: false) {
            origin.path = "/"; origin.query = nil; origin.fragment = nil
            request.setValue(origin.string, forHTTPHeaderField: "Referer")
        }
        let transfer = CoverImageTransfer(configuration: configuration)
        let data = try await withTaskCancellationHandler {
            try await transfer.load(request)
        } onCancel: {
            transfer.cancel()
        }
        try Task.checkCancellation()
        let cover = try await Task.detached(priority: .userInitiated) { try normalize(data) }.value
        try Task.checkCancellation()
        return cover
    }

    /// Decode only after inspecting dimensions, then flatten into a bounded JPEG
    /// accepted by both the editor and EPUB readers (including alpha/WebP input).
    static func normalize(_ data: Data) throws -> DownloadedCover {
        guard data.count <= maximumBytes else { throw CoverDownloadError.tooLarge }
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0 else { throw CoverDownloadError.notImage }
        guard width <= 16_384, height <= 16_384, Int64(width) * Int64(height) <= 40_000_000 else { throw CoverDownloadError.tooLarge }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 3_000,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                      space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw CoverDownloadError.notImage }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        guard let flattened = context.makeImage() else { throw CoverDownloadError.notImage }
        let result = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(result, "public.jpeg" as CFString, 1, nil) else { throw CoverDownloadError.notImage }
        CGImageDestinationAddImage(destination, flattened, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CoverDownloadError.notImage }
        return DownloadedCover(data: result as Data, width: flattened.width, height: flattened.height)
    }
}

private final class CoverImageTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let configuration: URLSessionConfiguration
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, Error>?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var received = Data()
    private var cancelled = false
    private var finished = false
    private var redirects = 0

    init(configuration: URLSessionConfiguration) { self.configuration = configuration }

    func load(_ request: URLRequest) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if cancelled {
                finished = true
                lock.unlock()
                continuation.resume(throwing: CancellationError())
                return
            }
            self.continuation = continuation
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 1
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
            self.session = session
            let task = session.dataTask(with: request)
            self.task = task
            lock.unlock()
            task.resume()
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
        finish(.failure(CancellationError()))
    }

    private func finish(_ result: Result<Data, Error>) {
        lock.lock()
        guard !finished, let continuation else { lock.unlock(); return }
        finished = true
        self.continuation = nil
        let session = self.session
        self.session = nil
        task = nil
        received = Data()
        lock.unlock()
        session?.invalidateAndCancel()
        continuation.resume(with: result)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let response = response as? HTTPURLResponse else {
            completionHandler(.cancel); finish(.failure(CoverDownloadError.invalidResponse)); return
        }
        guard (200...299).contains(response.statusCode) else {
            completionHandler(.cancel); finish(.failure(CoverDownloadError.httpStatus(response.statusCode))); return
        }
        guard response.expectedContentLength <= Int64(CoverImageDownloader.maximumBytes) else {
            completionHandler(.cancel); finish(.failure(CoverDownloadError.tooLarge)); return
        }
        if let mime = response.mimeType?.lowercased(), !mime.hasPrefix("image/"), mime != "application/octet-stream" {
            completionHandler(.cancel); finish(.failure(CoverDownloadError.notImage)); return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        let tooLarge = data.count > CoverImageDownloader.maximumBytes - received.count
        if !tooLarge { received.append(data) }
        lock.unlock()
        if tooLarge { finish(.failure(CoverDownloadError.tooLarge)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        redirects += 1
        guard let url = request.url, CoverImageURLPolicy.permits(url) else {
            completionHandler(nil); finish(.failure(CoverDownloadError.unsafeURL)); return
        }
        guard redirects <= 8 else {
            completionHandler(nil); finish(.failure(CoverDownloadError.tooManyRedirects)); return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let data = received
        lock.unlock()
        if let error { finish(.failure(error)) }
        else { finish(.success(data)) }
    }
}
