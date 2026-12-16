import XCTest

final class AppNavigationTests: XCTestCase {
    private func launchApp() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.navigationBars["IPA GaN"].waitForExistence(timeout: 20), "Home title")
        return app
    }

    private func capture(_ screen: String) {
        let shot = XCTAttachment(data: XCUIScreen.main.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        shot.name = "IPAGaN-" + screen
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testHomeTabsAndAbout() {
        let app = launchApp()
        let tabBar = app.tabBars.firstMatch
        XCTAssertTrue(app.buttons["home.import"].isHittable)
        capture("Home")
        for (tab, title, name) in [("已签应用", "已签应用", "Library"), ("下载", "下载", "Downloads"),
                                   ("证书", "证书管理", "Certificates"), ("设置", "设置", "Settings")] {
            let button = tabBar.buttons[tab]
            XCTAssertTrue(button.waitForExistence(timeout: 5), "Missing tab \(tab)")
            button.tap()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5), "Missing title \(title)")
            if tab == "下载" {
                XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "下载任务"))
                    .firstMatch.waitForExistence(timeout: 5), "Downloads view")
                XCTAssertTrue(app.buttons["downloads.browser"].isHittable)
            } else if tab == "证书" {
                XCTAssertTrue(app.buttons["certificates.import"].isHittable)
            }
            capture(name)
            if tab == "已签应用" {
                checkLibrary(app)
            }
        }
        let about = app.buttons["settings.about"]
        XCTAssertTrue(about.isHittable, "About button")
        XCTAssertTrue(about.label.contains("关于 IPA GaN"), "Unexpected about label \(about.label)")
        about.tap()
        let alert = app.alerts["IPA GaN"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "About alert")
        alert.buttons["确定"].tap()
        tabBar.buttons["首页"].tap()
        XCTAssertTrue(app.navigationBars["IPA GaN"].waitForExistence(timeout: 5))
    }

    private func checkLibrary(_ app: XCUIApplication) {
        let row = app.buttons["library.item"].firstMatch
        guard row.waitForExistence(timeout: 3) else {
            XCTAssertTrue(app.buttons["前往首页"].isHittable)
            return
        }
        row.tap()
        let details = app.navigationBars["应用详情"]
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["detail.sign"].exists)
        let share = app.buttons["detail.share"]
        XCTAssertTrue(share.isHittable && share.isEnabled)
        capture("Detail")
        details.buttons["关闭"].tap()

        app.buttons["selection.begin"].tap()
        let delete = app.buttons["selection.delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        XCTAssertFalse(delete.isEnabled)
        row.tap()
        XCTAssertTrue(delete.isEnabled)
        capture("Selection")
        app.buttons["selection.cancel"].tap()
        app.buttons["selection.clear"].tap()
        let alert = app.alerts["全部清除已签应用？"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["取消"].tap()
        XCTAssertTrue(row.isHittable)
    }

    func testShortcutsBookmarksAndSigningPreferences() throws {
        let app = launchApp()
        let tabBar = app.tabBars.firstMatch
        for (shortcut, title) in [("home.signed", "已签应用"), ("home.certificates", "证书管理")] {
            let button = app.buttons[shortcut]
            XCTAssertTrue(button.isHittable)
            button.tap()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
            tabBar.buttons["首页"].tap()
        }

        tabBar.buttons["下载"].tap()
        app.buttons["downloads.bookmarks"].tap()
        let bookmarks = app.navigationBars["书签"]
        XCTAssertTrue(bookmarks.waitForExistence(timeout: 5))
        bookmarks.buttons["关闭"].tap()
        XCTAssertTrue(app.buttons["downloads.browser"].waitForExistence(timeout: 5))

        tabBar.buttons["设置"].tap()
        let manual = app.switches["settings.manual"].firstMatch
        let automatic = app.switches["settings.auto"].firstMatch
        XCTAssertTrue(manual.waitForExistence(timeout: 5))
        let before = try XCTUnwrap(manual.value as? String)
        let automaticBefore = try XCTUnwrap(automatic.value as? String)
        manual.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
        XCTAssertNotEqual(manual.value as? String, before)
        XCTAssertEqual(automatic.value as? String, automaticBefore)
        manual.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
        XCTAssertEqual(manual.value as? String, before)
        XCTAssertEqual(automatic.value as? String, automaticBefore)
        XCTAssertTrue(app.switches["settings.home"].firstMatch.exists)
        app.buttons["settings.clear"].tap()
        XCTAssertTrue(app.buttons["清除缓存"].waitForExistence(timeout: 5))
        app.buttons["取消"].tap()
        XCTAssertTrue(app.buttons["settings.export"].isHittable)
    }
}
