import XCTest

final class AppNavigationTests: XCTestCase {
    private func launchApp(title: String = "下载与导入 · IPA GaN") -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["IPA_GAN_TEST_DOCUMENT"] = """
        <!doctype html><html lang="zh"><meta charset="UTF-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(title)</title>
        <style>
        :root { color-scheme: light dark; font: 17px/1.6 -apple-system,sans-serif }
        body { margin: 0 auto; padding: 32px 26px; max-width: 36rem }
        small { color: #1672d4; font-weight: 600 } h1 { font-size: 29px; margin: 12px 0 }
        p { margin: 0; opacity: 0.75 } @media(prefers-color-scheme:dark){small{color:#68afff}}
        </style>
        <body><small>IPA GaN · 本地示例网页</small>
        <h1>下载与导入</h1>
        <p>打开 IPA 或 ZIP 链接即可开始下载。已存到「文件」的安装包也能直接从首页导入。</p>
        </body></html>
        """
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
        XCTAssertEqual(tabBar.buttons.count, 4)
        XCTAssertFalse(tabBar.buttons["证书"].exists)
        XCTAssertTrue(app.buttons["home.import"].isHittable)
        capture("Home")
        var populated = false
        for (tab, title, name) in [("已签应用", "已签应用", "Library"), ("下载", "下载", "Downloads"),
                                   ("设置", "设置", "Settings")] {
            let button = tabBar.buttons[tab]
            XCTAssertTrue(button.waitForExistence(timeout: 5), "Missing tab \(tab)")
            button.tap()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5), "Missing title \(title)")
            if tab == "下载" {
                XCTAssertTrue(app.buttons["downloads.browser"].isHittable)
                if populated {
                    XCTAssertTrue(app.buttons["继续下载"].firstMatch.waitForExistence(timeout: 8))
                    let size = app.staticTexts["downloads.size"].firstMatch
                    XCTAssertTrue(size.waitForExistence(timeout: 5) && size.label.contains("/"))
                    // 只在任务自身的文件图标后留间距，不能再为悬浮栏整列缩进。
                    let edge = app.buttons["downloads.history"].frame.maxX
                    print("Download size frame: \(size.frame), screen: \(app.frame)")
                    XCTAssertGreaterThan(size.frame.minX, edge)
                    XCTAssertLessThan(size.frame.minX - edge, 42)
                } else {
                    XCTAssertTrue(app.staticTexts["下载任务为空"].waitForExistence(timeout: 5))
                }
            }
            capture(name)
            if tab == "已签应用" {
                populated = app.buttons["library.item"].firstMatch.waitForExistence(timeout: 3)
                checkLibrary(app)
            } else if tab == "下载" {
                checkBrowser(app, populated: populated)
            }
        }
        let about = app.buttons["settings.about"]
        XCTAssertTrue(about.isHittable, "About button")
        XCTAssertTrue(about.label.contains("关于 IPA GaN"), "Unexpected about label \(about.label)")
        about.tap()
        let alert = app.alerts["IPA GaN"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "About alert")
        alert.buttons["确定"].tap()
        checkCertificates(app, hasValid: populated)
        tabBar.buttons["首页"].tap()
        XCTAssertTrue(app.navigationBars["IPA GaN"].waitForExistence(timeout: 5))
    }

    private func checkCertificates(_ app: XCUIApplication, hasValid: Bool) {
        let disclosure = app.buttons["settings.certificates"]
        // 底部一行的命中区域可能只露出几像素，截图前滚动到完整显示。
        if hasValid || !disclosure.isHittable { app.swipeUp() }
        XCTAssertTrue(disclosure.isHittable)
        XCTAssertEqual(disclosure.value as? String, hasValid ? "已收起" : "已展开")
        if hasValid {
            XCTAssertLessThanOrEqual(disclosure.frame.maxY, app.tabBars.firstMatch.frame.minY + 1)
            capture("Collapsed")
            disclosure.tap()
        } else {
            disclosure.tap()
            XCTAssertEqual(disclosure.value as? String, "已收起")
            disclosure.tap()
        }
        XCTAssertEqual(disclosure.value as? String, "已展开")
        let importButton = app.buttons["certificates.import"]
        if !importButton.isHittable { app.swipeUp() }
        XCTAssertTrue(importButton.isHittable)
        XCTAssertTrue(app.buttons["certificates.profile"].isHittable)
        if !hasValid { XCTAssertTrue(app.buttons["certificates.add"].isHittable) }
        capture("Certificates")
    }

    private func checkBrowser(_ app: XCUIApplication, populated: Bool) {
        let browser = app.buttons["downloads.browser"]
        let bookmarks = app.buttons["downloads.bookmarks"]
        let history = app.buttons["downloads.history"]
        XCTAssertTrue(browser.isHittable && bookmarks.isHittable && history.isHittable)
        let upper = browser.frame
        let lower = bookmarks.frame
        let third = history.frame
        XCTAssertEqual(upper.size, lower.size)
        XCTAssertEqual(upper.size, third.size)
        XCTAssertGreaterThanOrEqual(min(upper.height, lower.height), 50)
        XCTAssertGreaterThanOrEqual(lower.minY - upper.maxY, 14)
        XCTAssertEqual(third.minY - lower.maxY, lower.minY - upper.maxY, accuracy: 0.5)
        XCTAssertLessThanOrEqual(upper.minX, 12)
        XCTAssertEqual(lower.midX, upper.midX, accuracy: 0.5)
        XCTAssertEqual(third.midX, upper.midX, accuracy: 0.5)
        XCTAssertEqual((upper.midY + lower.midY) / 2, app.frame.midY, accuracy: 2)
        if populated {
            app.swipeUp()
            let resume = app.buttons["继续下载"].firstMatch
            XCTAssertGreaterThan(resume.frame.minX, lower.maxX)
            XCTAssertEqual(browser.frame, upper)
            XCTAssertEqual(bookmarks.frame, lower)
            XCTAssertEqual(history.frame, third)
            capture("DownloadsScrolled")
        }
        browser.tap()
        let close = app.buttons["browser.close"].firstMatch
        let save = app.buttons["browser.addBookmark"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 30))
        XCTAssertTrue(close.isHittable && save.isHittable)
        let address = app.textFields["browser.address"].firstMatch
        let loaded = expectation(for: NSPredicate(format: "value == %@", "example.invalid"),
                                 evaluatedWith: address)
        wait(for: [loaded], timeout: 60)
        XCTAssertTrue(app.buttons["重新加载"].waitForExistence(timeout: 30))
        capture("Browser")
        let closeFrame = close.frame
        let saveFrame = save.frame
        print("Edge actions: \(upper) \(lower) \(third), browser: \(closeFrame) \(saveFrame)")
        XCTAssertEqual(closeFrame.midX, saveFrame.midX, accuracy: 0.5)
        for (original, current) in [(upper, closeFrame), (lower, saveFrame)] {
            XCTAssertEqual(original.midY, current.midY, accuracy: 2)
            XCTAssertEqual(original.midX, current.midX, accuracy: 0.5)
            XCTAssertEqual(original.size, current.size)
        }
        save.tap()
        // 先检查限时提示，再核对持久状态。
        checkBookmarkNotice(in: app, message: "已添加到我的书签")
        XCTAssertEqual(save.value as? String, "已收藏")
        XCTAssertTrue(app.buttons["browser.viewBookmarks"].firstMatch.isHittable)
        capture("Bookmarked")
        close.tap()
        XCTAssertTrue(browser.waitForExistence(timeout: 10))
        XCTAssertTrue(bookmarks.isHittable)
        bookmarks.tap()
        let saved = app.buttons["bookmarks.personal"].firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        XCTAssertTrue(saved.label.contains("example.invalid/guide"), saved.label)
        capture("Bookmarks")
        app.navigationBars["书签"].buttons["关闭"].tap()
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        history.tap()
        let visit = app.buttons["history.visit"].firstMatch
        XCTAssertTrue(visit.waitForExistence(timeout: 10))
        XCTAssertEqual(visit.label, "下载与导入 · IPA GaN")
        let details = visit.value as? String ?? ""
        XCTAssertTrue(details.contains("example.invalid") && details.contains(":"), details)
        if populated {
            XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label == %@", "如何导入本地安装包"))
                .firstMatch.waitForExistence(timeout: 5))
        }
        capture("History")
        visit.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 15))
        let reopened = expectation(for: NSPredicate(format: "value == %@", "example.invalid"),
                                   evaluatedWith: address)
        wait(for: [reopened], timeout: 60)
        close.tap()
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        history.tap()
        XCTAssertTrue(visit.waitForExistence(timeout: 10))
        app.buttons["history.clear"].tap()
        app.buttons["清空历史记录"].tap()
        XCTAssertTrue(app.staticTexts["暂无历史记录"].waitForExistence(timeout: 10))
        app.navigationBars["历史记录"].buttons["关闭"].tap()
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        XCTAssertFalse(close.exists)
    }

    private func checkBookmarkNotice(in app: XCUIApplication, message: String) {
        let notice = app.staticTexts.matching(NSPredicate(
            format: "identifier == %@ AND label == %@", "browser.notice", message
        )).firstMatch
        XCTAssertTrue(notice.exists || notice.waitForExistence(timeout: 5), "缺少提示「\(message)」")
    }

    func testManualBookmarkFromPlus() {
        let app = launchApp()
        app.tabBars.firstMatch.buttons["下载"].tap()
        let bookmarks = app.buttons["downloads.bookmarks"]
        bookmarks.tap()
        let add = app.buttons["bookmarks.add"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        let dialog = app.alerts["添加书签"]
        let address = dialog.textFields.firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        address.tap()
        address.typeText("example.invalid/manual")
        dialog.buttons["添加"].tap()

        let saved = app.buttons.matching(NSPredicate(
            format: "identifier == %@ AND label ENDSWITH %@", "bookmarks.personal", "https://example.invalid/manual"
        ))
        XCTAssertTrue(saved.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(saved.count, 1)
        app.navigationBars["书签"].buttons["关闭"].tap()
        XCTAssertTrue(bookmarks.waitForExistence(timeout: 10))
        bookmarks.tap()
        XCTAssertTrue(saved.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(saved.count, 1)
        app.navigationBars["书签"].buttons["关闭"].tap()
    }

    func testSaveBuiltInBookmarkAndRelaunch() {
        let app = launchApp(title: "GitHub")
        let downloads = app.tabBars.firstMatch.buttons["下载"]
        let bookmarks = app.buttons["downloads.bookmarks"]
        let personal = app.buttons.matching(NSPredicate(
            format: "identifier == %@ AND label CONTAINS %@", "bookmarks.personal", "https://github.com"
        ))
        downloads.tap()
        bookmarks.tap()
        let preset = app.buttons["bookmarks.preset"].firstMatch
        XCTAssertTrue(preset.waitForExistence(timeout: 10))
        XCTAssertTrue(preset.label.hasSuffix("https://github.com"), preset.label)
        preset.tap()
        let save = app.buttons["browser.addBookmark"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["重新加载"].waitForExistence(timeout: 30))
        let address = app.textFields["browser.address"].firstMatch
        XCTAssertEqual(address.value as? String, "github.com")
        XCTAssertNotEqual(save.value as? String, "已收藏")
        save.tap()
        XCTAssertEqual(save.value as? String, "已收藏")
        save.tap()
        checkBookmarkNotice(in: app, message: "已在我的书签中")
        let review = app.buttons["browser.viewBookmarks"]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        review.tap()
        XCTAssertTrue(personal.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(personal.count, 1)
        app.navigationBars["书签"].buttons["关闭"].tap()
        app.buttons["browser.close"].tap()
        XCTAssertTrue(bookmarks.waitForExistence(timeout: 10))

        app.terminate()
        app.launch()
        XCTAssertTrue(downloads.waitForExistence(timeout: 20))
        downloads.tap()
        bookmarks.tap()
        XCTAssertTrue(personal.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(personal.count, 1)
        personal.firstMatch.tap()
        XCTAssertTrue(save.waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["重新加载"].waitForExistence(timeout: 30))
        XCTAssertEqual(address.value as? String, "github.com")
        XCTAssertEqual(save.value as? String, "已收藏")
        app.buttons["browser.close"].tap()
    }

    private func checkLibrary(_ app: XCUIApplication) {
        let row = app.buttons["library.item"].firstMatch
        guard row.exists else {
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
        for (shortcut, title) in [("home.signed", "已签应用"), ("home.certificates", "设置")] {
            let button = app.buttons[shortcut]
            XCTAssertTrue(button.isHittable)
            button.tap()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
            if shortcut == "home.certificates" {
                let disclosure = app.buttons["settings.certificates"]
                XCTAssertTrue(disclosure.waitForExistence(timeout: 5))
                XCTAssertEqual(disclosure.value as? String, "已展开")
                XCTAssertTrue(disclosure.isHittable)
                XCTAssertTrue(app.buttons["certificates.import"].isHittable)
            }
            tabBar.buttons["首页"].tap()
        }

        tabBar.buttons["下载"].tap()
        app.buttons["downloads.bookmarks"].tap()
        let bookmarks = app.navigationBars["书签"]
        XCTAssertTrue(bookmarks.waitForExistence(timeout: 5))
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "GitHub")).firstMatch.tap()
        let close = app.buttons["browser.close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 30))
        close.tap()
        app.buttons["downloads.bookmarks"].tap()
        XCTAssertTrue(bookmarks.waitForExistence(timeout: 5))
        bookmarks.buttons["关闭"].tap()
        XCTAssertTrue(app.buttons["downloads.browser"].waitForExistence(timeout: 5))
        XCTAssertFalse(close.exists)

        tabBar.buttons["设置"].tap()
        let manual = app.switches["settings.manual"].firstMatch
        let automatic = app.switches["settings.auto"].firstMatch
        if !manual.isHittable { app.swipeDown() }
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
        let local = app.switches["settings.localOnly"].firstMatch
        XCTAssertEqual(local.value as? String, "0")
        let toggle = local.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5))
        toggle.tap()
        XCTAssertEqual(local.value as? String, "1")
        XCTAssertTrue(app.buttons["settings.exportTLS"].waitForExistence(timeout: 3))
        let dns = app.switches["settings.independentDNS"].firstMatch
        XCTAssertEqual(dns.value as? String, "0")
        dns.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
        XCTAssertEqual(dns.value as? String, "1")
        let check = app.buttons["settings.checkProfiles"]
        XCTAssertTrue(check.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "settings.checkProfiles").count, 1)
        if !check.isHittable { app.swipeUp() }
        XCTAssertTrue((check.value as? String)?.contains("独立 DNS · 待检查") == true, check.debugDescription)
        check.tap()
        let completed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS %@ AND NOT (value CONTAINS %@)", "独立 DNS", "待检查"),
            object: check)
        let result = XCTWaiter.wait(for: [completed], timeout: 25)
        capture("LocalInstall")
        let status = try XCTUnwrap(check.value as? String)
        print("Profile check result: \(status)")
        XCTAssertEqual(result, .completed, status)
        XCTAssertTrue(status.contains("HTTPS · 请导出并信任 Local Test CA"), status)
        XCTAssertTrue(status.contains("独立 DNS · 已验证 .local 注册和本机解析"), status)
        XCTAssertTrue(check.isEnabled)
        if !local.isHittable { app.swipeDown() }
        toggle.tap()
        XCTAssertEqual(local.value as? String, "0")
        if !app.buttons["settings.clear"].isHittable { app.swipeUp() }
        app.buttons["settings.clear"].tap()
        XCTAssertTrue(app.buttons["清除缓存"].waitForExistence(timeout: 5))
        app.buttons["取消"].tap()
        XCTAssertTrue(app.buttons["settings.export"].isHittable)
    }
}
