import XCTest

final class AppNavigationTests: XCTestCase {
    func testHomeTabsAndAbout() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.navigationBars["IPA GaN"].waitForExistence(timeout: 20), "Home title")
        let tabBar = app.tabBars.firstMatch
        for (tab, title) in [("已签应用", "已签应用"), ("下载", ""), ("证书", "证书管理"), ("设置", "设置")] {
            let button = tabBar.buttons[tab]
            XCTAssertTrue(button.waitForExistence(timeout: 5), "Missing tab \(tab)")
            button.tap()
            if title.isEmpty {
                XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "下载任务"))
                    .firstMatch.waitForExistence(timeout: 5), "Downloads view")
            } else {
                XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5), "Missing title \(title)")
            }
        }
        let about = app.buttons["settings.about"]
        for _ in 0..<3 {
            if about.exists && about.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(about.isHittable, "About button")
        XCTAssertTrue(about.label.contains("关于 IPA GaN"), "Unexpected about label \(about.label)")
        about.tap()
        let alert = app.alerts["IPA GaN"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "About alert")
        alert.buttons["确定"].tap()
        tabBar.buttons["首页"].tap()
        XCTAssertTrue(app.navigationBars["IPA GaN"].waitForExistence(timeout: 5))
    }
}
