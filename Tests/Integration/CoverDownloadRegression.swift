#if FOLIO_COVER_DOWNLOAD_TESTS
import Foundation
import CoreGraphics
import ImageIO

private final class CoverFixtureProtocol: URLProtocol {
    static var image = Data()
    private let lock = NSLock()
    private var stopped = false

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        if url.path.hasPrefix("/redirect-") {
            let target = URL(string: url.path == "/redirect-local" ? "http://127.0.0.1/cover.jpg" : "https://cdn.example.com/no-cookie")!
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: ["Location": target.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            return
        }
        if url.path == "/slow" {
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { [self] in
                lock.lock(); let shouldReply = !stopped; lock.unlock()
                if shouldReply { reply() }
            }
        } else { reply() }
    }

    private func reply() {
        let url = request.url!
        let status = url.path == "/forbidden" ? 403 : 200
        var headers = ["Content-Type": url.path == "/html" ? "text/html" : "image/png"]
        if url.path == "/too-long-header" { headers["Content-Length"] = String(CoverImageDownloader.maximumBytes + 1) }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if url.path == "/too-long-stream" {
            client?.urlProtocol(self, didLoad: Data(repeating: 0, count: 12 * 1_024 * 1_024))
            client?.urlProtocol(self, didLoad: Data(repeating: 0, count: 10 * 1_024 * 1_024))
        } else {
            client?.urlProtocol(self, didLoad: url.path == "/html" ? Data("<html>Sign in</html>".utf8) : Self.image)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() { lock.lock(); stopped = true; lock.unlock() }
}

@main
enum CoverDownloadRegression {
    static func expect(_ condition: @autoclosure () -> Bool, _ description: String) {
        guard condition() else { fatalError("FAIL cover download: \(description)") }
    }

    static func png(width: Int = 32, height: Int = 48) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.4, alpha: 0.5))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let result = NSMutableData()
        let destination = CGImageDestinationCreateWithData(result, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        expect(CGImageDestinationFinalize(destination), "generate PNG fixture")
        return result as Data
    }

    static func download(_ path: String, cookies: [HTTPCookie] = []) async throws -> DownloadedCover {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CoverFixtureProtocol.self]
        return try await CoverImageDownloader.download(URL(string: "https://covers.example.com\(path)")!,
                                                        referringPage: URL(string: "https://books.example.com/search?q=private#anchor"),
                                                        cookies: cookies, configuration: configuration)
    }

    static func fails(_ path: String, matching predicate: (CoverDownloadError) -> Bool) async {
        do {
            _ = try await download(path)
            fatalError("FAIL cover download: expected failure for \(path)")
        } catch let error as CoverDownloadError { expect(predicate(error), "correct error for \(path): \(error)") }
        catch { fatalError("FAIL cover download: unexpected error for \(path): \(error)") }
    }

    static func main() async throws {
        setbuf(stdout, nil)
        for value in ["https://covers.example.com/a.jpg", "http://8.8.8.8/a.png", "https://[2001:4860:4860::8888]/image"] {
            expect(CoverImageURLPolicy.permits(URL(string: value)!), "allow public URL: \(value)")
        }
        for value in ["file:///etc/passwd", "data:image/png;base64,AAAA", "javascript:alert(1)", "https://user:password@example.com/a", "http://localhost/a", "http://localhost./a", "http://server.local/a", "http://internal/a", "http://127.0.0.1/a", "http://127.1/a", "http://2130706433/a", "http://0x7f000001/a", "http://10.2.3.4/a", "http://172.16.1.2/a", "http://192.168.1.2/a", "http://169.254.169.254/a", "http://[::1]/a", "http://[::ffff:127.0.0.1]/a", "http://[fd00::1]/a", "http://[fe80::1]/a"] {
            expect(!CoverImageURLPolicy.permits(URL(string: value)!), "reject local/unsafe URL: \(value)")
        }
        CoverFixtureProtocol.image = png()
        let normalized = try CoverImageDownloader.normalize(CoverFixtureProtocol.image)
        expect(normalized.width == 32 && normalized.height == 48, "preserve image dimensions")
        expect(normalized.data.starts(with: [0xff, 0xd8, 0xff]), "normalize to JPEG")
        let large = try CoverImageDownloader.normalize(png(width: 3_200, height: 400))
        expect(large.width == 3_000 && large.height == 375, "resize oversized edge proportionally")
        for data in [Data(), Data("<html>not a cover</html>".utf8), Data([0x89, 0x50, 0x4e, 0x47])] {
            do { _ = try CoverImageDownloader.normalize(data); fatalError("FAIL: invalid image accepted") }
            catch CoverDownloadError.notImage { }
        }
        do {
            _ = try CoverImageDownloader.normalize(Data(repeating: 0, count: CoverImageDownloader.maximumBytes + 1))
            fatalError("FAIL: oversized source accepted")
        } catch CoverDownloadError.tooLarge { }
        do {
            _ = try CoverImageDownloader.normalize(png(width: 16_400, height: 1))
            fatalError("FAIL: oversized pixel dimensions accepted")
        } catch CoverDownloadError.tooLarge { }
        let downloaded = try await download("/image")
        expect(downloaded.width == 32 && downloaded.height == 48, "download and decode fixture")
        _ = try await download("/redirect-safe")
        let cookie = HTTPCookie(properties: [.domain: "covers.example.com", .path: "/", .name: "CoverFixture", .value: "allowed", .secure: "TRUE"])!
        let unrelatedCookie = HTTPCookie(properties: [.domain: "unrelated.example.com", .path: "/", .name: "UnrelatedFixture", .value: "excluded"])!
        let cookieConfiguration = URLSessionConfiguration.ephemeral
        cookieConfiguration.protocolClasses = [CoverFixtureProtocol.self]
        _ = try await CoverImageDownloader.download(URL(string: "https://covers.example.com/image")!, referringPage: nil,
                                                    cookies: [cookie, unrelatedCookie], configuration: cookieConfiguration)
        expect(cookieConfiguration.httpCookieStorage?.cookies(for: URL(string: "https://covers.example.com/image")!)?.contains(where: { $0.name == "CoverFixture" }) == true, "matching browser cookie is available to the session")
        expect(cookieConfiguration.httpCookieStorage?.cookies?.contains(where: { $0.name == "UnrelatedFixture" }) != true, "unrelated cookies are excluded")
        expect(cookieConfiguration.httpCookieStorage?.cookies(for: URL(string: "https://cdn.example.com/image")!)?.isEmpty != false, "cookies cannot follow a cross-site redirect")
        await fails("/redirect-local") { if case .unsafeURL = $0 { return true }; return false }
        await fails("/forbidden") { if case .httpStatus(403) = $0 { return true }; return false }
        await fails("/html") { if case .notImage = $0 { return true }; return false }
        await fails("/too-long-header") { if case .tooLarge = $0 { return true }; return false }
        await fails("/too-long-stream") { if case .tooLarge = $0 { return true }; return false }
        let pending = Task { try await download("/slow") }
        try await Task.sleep(nanoseconds: 20_000_000)
        pending.cancel()
        do { _ = try await pending.value; fatalError("FAIL: cancelled download completed") }
        catch is CancellationError { }
        print("Cover download regression checks passed")
    }
}
#endif
