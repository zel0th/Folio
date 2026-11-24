#if FOLIO_METADATA_SMOKE
import Foundation
import FolioCore

/// Runs without XCTest on Macs with Command Line Tools only.
@main struct MetadataSmoke {
    static var count = 0
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        count += 1
        guard condition() else { fatalError("FAIL: \(message)") }
    }
    static func main() async throws {
        let open = try MetadataParser.openLibrary(Data(#"{"docs":[{"key":"/works/OL1W","title":"Book","author_name":["Writer"],"first_publish_year":2000,"cover_i":100,"language":["eng","rus"]}]}"#.utf8))
        check(open.count == 1, "Open Library result")
        check(open[0].metadata.publicationYear == "2000", "Open Library year")
        check(open[0].metadata.language.isEmpty, "Unknown language stays empty")
        check(open[0].sourceURL?.absoluteString == "https://openlibrary.org/works/OL1W", "Open Library source")
        let google = try MetadataParser.googleBooks(Data(#"{"items":[{"id":"id","volumeInfo":{"title":"Book","authors":["Writer"],"publishedDate":"2004-01-01","description":"<p>Text &amp; more</p>","industryIdentifiers":[{"type":"ISBN_13","identifier":"123"}],"imageLinks":{"thumbnail":"http://books.google.com/cover.jpg"}}}]}"#.utf8))
        check(google[0].metadata.description == "Text & more", "HTML description")
        check(google[0].metadata.identifier == "123", "ISBN parsing")
        check(google[0].coverURL?.scheme == "https", "HTTPS cover")
        let url = URL(string:"https://www.litres.ru/book/writer/book-7526447/")!
        let html = #"<script type="application/ld+json">{"@graph":[{"@type":"Product","name":"Wrong"},{"@type":"Book","name":"Correct","author":{"name":"Writer"},"isPartOf":{"@type":"Collection","name":"Publisher collection"}}]}</script><meta content="/cover.jpg" property="og:image">"#
        let book = try MetadataParser.bookPage(html:html,url:url)
        check(book.metadata.title == "Correct", "Book preferred over Product")
        check(book.metadata.series.isEmpty, "Publisher collections not imported as literary cycles")
        check(book.metadata.language.isEmpty, "Missing page language stays empty")
        check(book.coverURL?.absoluteString == "https://www.litres.ru/cover.jpg", "Relative OG cover")
        let explicit = try MetadataParser.bookPage(html:#"<script type='application/ld+json'>{"@type":"Book","name":"Title","position":2,"isPartOf":{"@type":"BookSeries","name":"Cycle"}}</script>"#,url:url)
        check(explicit.metadata.series == "Cycle", "Explicit BookSeries")
        check(explicit.metadata.seriesIndex == "2", "Series order")
        let found = MetadataParser.litresSearch(html:#"<a href='/book/writer/book-7526447/'>Book</a><a href='/book/writer/book-7526447/'>Duplicate</a><a href='/book/writer/book-7526447/chitat-onlayn/'>Read</a>"#,baseURL:URL(string:"https://www.litres.ru/search/")!)
        check(found.count == 1, "Litres deduplication and book-only paths")
        check(found[0].coverURL?.absoluteString == "https://cv4.litres.ru/pub/c/cover_415/7526447.jpg", "Documented Litres cover URL")
        for bad in ["file:///tmp/a","https://localhost/a","https://127.0.0.1/a","https://[::1]/a","https://host.local/a","https://u:p@example.org/a","https://example.org:8080/a"] {
            do { _ = try MetadataService.publicURL(URL(string:bad)!); fatalError("Accepted invalid URL \(bad)") }
            catch { count += 1 }
        }
        do { _ = try MetadataParser.bookPage(html:"<h1>CAPTCHA</h1>",url:url); fatalError("Accepted CAPTCHA") }
        catch { count += 1 }
        do { _ = try await MetadataService(googleAPIKey:"").search(query:"Book",source:.googleBooks); fatalError("Missing API key accepted") }
        catch { check(error as? MetadataError == .googleAPIKeyRequired, "Missing API key error") }
        print("PASS: \(count) metadata checks")
        if ProcessInfo.processInfo.environment["FOLIO_NETWORK_TESTS"] == "1" {
            for source in [MetadataSource.openLibrary, .litres] {
                do {
                    let result = try await MetadataService().search(query:"Revelation Space",source:source)
                    print("NETWORK \(source.title): \(result.count) results; \(result.first?.metadata.title ?? "none")")
                } catch { print("NETWORK \(source.title): \(error.localizedDescription)") }
            }
        }
    }
}
#endif
