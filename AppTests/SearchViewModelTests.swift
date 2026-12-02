import XCTest
import ReaderCore
@testable import PrivateReader

@MainActor
final class SearchViewModelTests: XCTestCase {
    func testIdentityNormalizesTitleAndAuthor() {
        let first = OnlineBook(sourceId: "s1", name: " 剑来 ", author: " 烽火戏诸侯 ")
        let second = OnlineBook(sourceId: "s2", name: "剑来", author: "烽火戏诸侯")

        XCTAssertEqual(SearchViewModel.identity(of: first), "剑来|烽火戏诸侯")
        XCTAssertEqual(SearchViewModel.identity(of: first),
                       SearchViewModel.identity(of: second),
                       "同名同作者的不同源结果应合并成一本")
    }

    func testIdentityWithoutAuthorUsesTitleOnly() {
        let first = OnlineBook(sourceId: "s1", name: "海贼王", author: "")
        let second = OnlineBook(sourceId: "s2", name: "海贼王", author: "")

        XCTAssertEqual(SearchViewModel.identity(of: first), "海贼王")
        XCTAssertEqual(SearchViewModel.identity(of: first),
                       SearchViewModel.identity(of: second))
    }

    func testIdentityKeepsBooksWithDifferentAuthorsApart() {
        let first = OnlineBook(sourceId: "s1", name: "同名书", author: "作者甲")
        let second = OnlineBook(sourceId: "s2", name: "同名书", author: "作者乙")

        XCTAssertNotEqual(SearchViewModel.identity(of: first),
                          SearchViewModel.identity(of: second),
                          "同名但不同作者不能被误合并")
    }

    func testNumericComicIDDetection() {
        XCTAssertTrue(SearchViewModel.looksLikeComicID("123456"))
        XCTAssertTrue(SearchViewModel.looksLikeComicID("JM123456"),
                      "jm 前缀和大小写都应识别")
        XCTAssertFalse(SearchViewModel.looksLikeComicID("123话"),
                       "带章节字样的输入仍按书名搜索")
        XCTAssertFalse(SearchViewModel.looksLikeComicID("jm"),
                       "只有前缀没有编号不算编号")
    }
}
