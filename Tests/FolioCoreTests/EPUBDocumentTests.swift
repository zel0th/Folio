#if canImport(XCTest)
import XCTest
@testable import FolioCore

final class EPUBDocumentTests: XCTestCase {
    func testEPUBRoundtripAndSafety() throws { try runEPUBRegressions() }
}
#endif
