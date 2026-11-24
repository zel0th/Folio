import XCTest
@testable import FolioMetadata

final class MetadataTests: XCTestCase {
    func testOpenLibraryKeepsWorkMetadataWithoutChoosingUnrelatedEdition() throws {
        let data = Data(#"{"docs":[{"key":"/works/OL123W","title":"A book","author_name":["A. Writer"],"first_publish_year":2001,"cover_i":123,"isbn":["not-the-same-edition"],"language":["eng","rus"],"publisher":["Unknown edition"]}]}"#.utf8)
        let result = try XCTUnwrap(MetadataParser.openLibrary(data).first)
        XCTAssertEqual(result.metadata.title, "A book")
        XCTAssertEqual(result.metadata.publicationYear, "2001")
        XCTAssertEqual(result.metadata.authors, ["A. Writer"])
        XCTAssertEqual(result.metadata.publisher, "")
        XCTAssertEqual(result.metadata.identifier, "")
        XCTAssertEqual(result.metadata.language, "")
        XCTAssertEqual(result.sourceURL?.absoluteString, "https://openlibrary.org/works/OL123W")
        XCTAssertEqual(result.coverURL?.host, "covers.openlibrary.org")
    }

    func testGoogleBooksDecoding() throws {
        let data = Data(#"{"items":[{"id":"abc","volumeInfo":{"title":"Book","authors":["Author"],"publishedDate":"2003-06-01","publisher":"Publisher","language":"eng","description":"<p>First &amp; last</p>","categories":["Fiction"],"industryIdentifiers":[{"type":"ISBN_10","identifier":"short"},{"type":"ISBN_13","identifier":"long"}],"imageLinks":{"thumbnail":"http://books.google.com/cover.jpg"}}}]}"#.utf8)
        let result = try XCTUnwrap(MetadataParser.googleBooks(data).first)
        XCTAssertEqual(result.metadata.identifier, "long")
        XCTAssertEqual(result.metadata.description, "First & last")
        XCTAssertEqual(result.metadata.language, "en")
        XCTAssertEqual(result.coverURL?.scheme, "https")
    }

    func testNestedJSONLDBookPreferredOverProductAndCollection() throws {
        let html = #"<script type="application/ld+json">{"@graph":[{"@type":"Product","name":"Shop product"},{"@type":"Book","name":"Correct &amp; title","author":[{"@type":"Person","name":"Writer"}],"isbn":"123","datePublished":"2000-01-02","isPartOf":{"@type":"Collection","name":"Publisher collection"},"image":{"url":"/cover.jpg"}}]}</script>"#
        let result = try MetadataParser.bookPage(html:html,url:URL(string:"https://www.litres.ru/book/writer/book-123/")!)
        XCTAssertEqual(result.metadata.title, "Correct & title")
        XCTAssertEqual(result.metadata.authors, ["Writer"])
        XCTAssertEqual(result.metadata.series, "")
        XCTAssertEqual(result.metadata.publicationYear, "2000")
        XCTAssertEqual(result.coverURL?.absoluteString, "https://www.litres.ru/cover.jpg")
    }

    func testExplicitBookSeriesAndOpenGraphCover() throws {
        let html = #"<script type='application/ld+json'>{"@type":"Book","name":"Book","isPartOf":{"@type":"BookSeries","name":"A cycle"},"position":2}</script><meta content="https://images.example.org/cover.jpg" property='og:image'>"#
        let result = try MetadataParser.bookPage(html:html,url:URL(string:"https://books.example.org/book/123")!)
        XCTAssertEqual(result.metadata.series, "A cycle")
        XCTAssertEqual(result.metadata.seriesIndex, "2")
        XCTAssertEqual(result.coverURL?.host, "images.example.org")
    }

    func testLitresSearchDeduplicatesAndIgnoresReadOnlineLinks() throws {
        let html = #"<a href='/book/writer/my-book-7526447/'>My book</a><a href='/book/writer/my-book-7526447/'>Duplicate</a><a href='/book/writer/my-book-7526447/chitat-onlayn/'>Read</a><a href='https://evil.example/book/writer/my-book-2/'>External</a>"#
        let results = MetadataParser.litresSearch(html: html, baseURL:URL(string:"https://www.litres.ru/search/?q=book")!)
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results.first?.metadata.title, "My book")
        XCTAssertEqual(results.first?.coverURL?.absoluteString, "https://cv4.litres.ru/pub/c/cover_415/7526447.jpg")
    }

    func testRejectsNonBookPageAndMalformedResponse() throws {
        XCTAssertThrowsError(try MetadataParser.bookPage(html:"<h1>Sign in</h1><meta property='og:title' content='Sign in'>", url:URL(string:"https://example.org/login")!))
        XCTAssertThrowsError(try MetadataParser.openLibrary(Data("{}".utf8)))
        XCTAssertThrowsError(try MetadataParser.googleBooks(Data(#"{"error":{"message":"blocked"}}"#.utf8)))
    }

    func testPublicURLValidationAndQueryEncoding() throws {
        for text in ["file:///tmp/book", "https://localhost/a", "https://127.0.0.1/a", "https://192.168.1.10/a", "https://[::1]/a", "https://server.local/a", "https://u:p@example.org/a", "https://example.org:8000/a"] {
            XCTAssertThrowsError(try MetadataService.publicURL(URL(string:text)!), text)
        }
        XCTAssertEqual(try MetadataService.publicURL(URL(string:"http://www.litres.ru/book/a")!).scheme, "https")
        let url = try MetadataService.endpoint("https://openlibrary.org/search.json",["q":"Пространство & Откровения"])
        XCTAssertEqual(URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?.first?.value,"Пространство & Откровения")
    }

    func testNoGoogleKeyProducesActionableErrorBeforeNetwork() async {
        do { _ = try await MetadataService(googleAPIKey: "").search(query: "book", source: .googleBooks); XCTFail("Expected API key error") }
        catch { XCTAssertEqual(error as? MetadataError, .googleAPIKeyRequired) }
    }
}
