import XCTest

/// 模拟器上的 UI 冒烟测试，不替代真机点按，但至少把「数字编号先弹源选择」
/// 这条链路真实点一遍，避免只靠编译和单元测试。
final class PrivateReaderUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testComicNumberShowsSourcePicker() {
        let app = launch(noIDMatch: false)
        openComicSearch(app, query: "12345")

        XCTAssertTrue(app.staticTexts["选择支持编号的漫画源"].waitForExistence(timeout: 12),
                      "输入数字后应当在搜索框下展开编号源列表，而不是直接搜索")

        // SwiftUI 自定义 label 的按钮有时会把 identifier 落到子元素上，
        // 因此同时按可见文案和 identifier 查找，确保验证的是用户真实看到的入口。
        let allByLabel = app.buttons.matching(
            NSPredicate(format: "label CONTAINS %@", "让全部漫画源试一次")
        ).firstMatch
        let allByID = app.descendants(matching: .any)
            .matching(identifier: "id-source-all").firstMatch
        let allText = app.staticTexts["这些源都不对？让全部漫画源试一次"]
        XCTAssertTrue(allByLabel.waitForExistence(timeout: 5)
                      || allByID.waitForExistence(timeout: 3)
                      || allText.waitForExistence(timeout: 3),
                      "编号源列表里要有「全部漫画源试一次」兜底")

        let sourceRow = app.buttons.matching(
            NSPredicate(format: "label CONTAINS %@", "测试编号源")
        ).firstMatch
        let sourceText = app.staticTexts["测试编号源"]
        XCTAssertTrue(sourceRow.waitForExistence(timeout: 5)
                      || sourceText.waitForExistence(timeout: 3),
                      "应当列出声明了 idMatch 且匹配编号的源")
    }

    func testAllTabsExistAndEmptySearchIsDisabled() {
        let app = launch(noIDMatch: false)

        for id in ["tab.home", "tab.shelf", "tab.discover", "tab.search"] {
            XCTAssertTrue(app.buttons[id].waitForExistence(timeout: 5), "缺少 Tab \(id)")
        }

        app.buttons["tab.search"].tap()
        let field = app.textFields["search.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "找不到搜索框")

        let submit = app.buttons["search.submit"]
        XCTAssertTrue(submit.exists)
        XCTAssertFalse(submit.isEnabled, "空关键词时搜索按钮必须禁用")
        field.tap()
        field.typeText("剑来")
        XCTAssertTrue(submit.isEnabled, "输入关键词后搜索按钮应当可用")
    }

    func testComicNumberWithoutIDMatchShowsAlert() {
        let app = launch(noIDMatch: true)
        openComicSearch(app, query: "12345")

        // 没有可匹配的源时不会展开下拉列表，搜索按钮仍在；点它才会给出
        // “没有匹配的编号源”的明确提示，而不是静默按书名搜全部源。
        let submit = app.buttons["search.submit"]
        XCTAssertTrue(submit.waitForExistence(timeout: 5), "没有源可匹配时搜索按钮应当仍在")
        submit.tap()

        let alert = app.alerts["没有匹配的编号源"]
        XCTAssertTrue(alert.waitForExistence(timeout: 12),
                      "没有可匹配的编号源时不能静默回退全源搜索")
        XCTAssertTrue(alert.buttons["搜索全部源"].exists)
        XCTAssertTrue(alert.buttons["取消"].exists)
    }

    private func launch(noIDMatch: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestSeedComicSource"]
        if noIDMatch { app.launchArguments.append("-UITestNoIDMatch") }
        app.launch()
        return app
    }

    private func openComicSearch(_ app: XCUIApplication, query: String) {
        let searchTab = app.buttons["tab.search"]
        XCTAssertTrue(searchTab.waitForExistence(timeout: 5), "找不到搜索 Tab")
        searchTab.tap()

        let comicKind = app.buttons["search.kind.comic"]
        XCTAssertTrue(comicKind.waitForExistence(timeout: 5), "找不到漫画分类")
        comicKind.tap()

        let field = app.textFields["search.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "找不到搜索框")
        field.tap()
        field.typeText(query)
    }
}
