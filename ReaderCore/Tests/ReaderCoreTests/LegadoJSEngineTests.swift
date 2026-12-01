import XCTest
@testable import ReaderCore

final class LegadoJSEngineTests: XCTestCase {

    private let html = """
    <div class="book-list">
      <div class="book-item"><h3><a href="/book/1">书名一</a></h3></div>
    </div>
    """

    private func makeSource() -> LegadoSource {
        LegadoSource(id: "js-test",
                     name: "JS 测试源",
                     url: "https://example.com",
                     searchUrl: "/search?q={{key}}",
                     ruleSearch: SearchRule(bookList: "class.book-item",
                                            name: "tag.h3@tag.a@text",
                                            bookUrl: "tag.a@href"))
    }

    func testReturnScript() async throws {
        let engine = LegadoJSEngine()
        let value = try await engine.evaluateString(script: "return 'hello' + ' world'",
                                                    source: makeSource(),
                                                    html: "")
        XCTAssertEqual(value, "hello world")
    }

    func testJavaGetStringBridge() async throws {
        let engine = LegadoJSEngine()
        let value = try await engine.evaluateString(
            script: "return java.getString('class.book-item@tag.h3@tag.a@text')",
            source: makeSource(),
            html: html
        )
        XCTAssertEqual(value, "书名一")
    }

    func testJavaGetElementsBridge() async throws {
        let engine = LegadoJSEngine()
        let values = try await engine.evaluateElements(
            script: "return java.getElements('class.book-item')",
            source: makeSource(),
            html: html
        )
        XCTAssertEqual(values.count, 1)
        XCTAssertTrue(values[0].contains("书名一"))
    }
}
