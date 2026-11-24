import Foundation
#if canImport(XCTest)
import XCTest
@testable import FolioCore

final class EPUBOptimizerTests: XCTestCase {
    func testReadableHTMLCSSAndJavaScript() throws { try runOptimizerRegressions() }
}
#endif
