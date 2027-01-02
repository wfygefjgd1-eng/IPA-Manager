import XCTest
@testable import IPA_GaN

final class InterfaceTests: XCTestCase {
    func testCertificateExpansionAtExpiry() {
        let expiry = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var certificate = CertificateInfo()
        certificate.expireDate = expiry
        XCTAssertTrue(CertificateAvailability([], at: expiry).needsAttention)
        let active = CertificateAvailability([certificate], at: expiry.addingTimeInterval(-1))
        XCTAssertFalse(active.needsAttention)
        XCTAssertEqual(active.nextExpiry, expiry)
        let expired = CertificateAvailability([certificate], at: expiry)
        XCTAssertTrue(expired.needsAttention)
        XCTAssertNil(expired.nextExpiry)
    }

    func testCertificateRenewalAndUnknownExpiry() {
        let date = Date()
        var old = CertificateInfo()
        old.expireDate = date.addingTimeInterval(-1)
        var renewed = CertificateInfo()
        renewed.expireDate = date.addingTimeInterval(86400)
        let unknown = CertificateInfo()
        XCTAssertTrue(CertificateAvailability([unknown, old], at: date).needsAttention)
        let mixed = CertificateAvailability([old, renewed], at: date)
        XCTAssertFalse(mixed.needsAttention)
        XCTAssertEqual(mixed.validCount, 1)
        XCTAssertEqual(mixed.nextExpiry, renewed.expireDate)
        XCTAssertTrue(CertificateAvailability([old], at: date).needsAttention)
    }

    @MainActor
    func testBookmarkPersistence() async throws {
        let suite = "BookmarkTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let url = "https://example.invalid/sample/\(UUID().uuidString)?page=2#notes"
        let store = BookmarkStore(defaults: defaults)
        XCTAssertEqual(store.add(url, title: "指南"), .added)
        XCTAssertEqual(store.add(url), .alreadySaved)
        XCTAssertEqual(store.personal.map(\.url), [url])
        XCTAssertEqual(store.personal.first?.title, "指南")
        XCTAssertEqual(store.presets, BookmarkItem.githubPresets)
        XCTAssertEqual(BookmarkStore(defaults: defaults).personal, store.personal)
    }

    @MainActor
    func testLegacy220Bookmarks() async throws {
        let suite = "BookmarkTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "saved_bookmarks"
        let legacy = BookmarkItem(title: "GitHub", url: "https://github.com", icon: "globe")
        let personal = BookmarkItem(title: "我的项目", url: "https://github.com/example/project", icon: "bookmark")
        let query = BookmarkItem(title: "查询", url: "https://github.com/?q=ios#top", icon: "bookmark")
        let explicit = BookmarkItem(title: "GitHub", url: "https://github.com/", icon: "bookmark.fill")
        try defaults.set(JSONEncoder().encode([legacy, personal, legacy, query, explicit]), forKey: key)
        let store = BookmarkStore(defaults: defaults)
        XCTAssertEqual(store.personal, [personal, query, explicit])
        XCTAssertEqual(store.add("https://github.com"), .alreadySaved)
        XCTAssertTrue(store.remove(ids: [explicit.id]))
        XCTAssertEqual(store.presets, BookmarkItem.githubPresets)
        let data = try XCTUnwrap(defaults.data(forKey: key))
        XCTAssertEqual(try JSONDecoder().decode([BookmarkItem].self, from: data), [personal, query])
    }

    @MainActor
    func testSavePresetToPersonalBookmarksAfter221Upgrade() async throws {
        let suite = "BookmarkTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let personal = BookmarkItem(title: "原来的书签", url: "https://example.invalid/guide", icon: "bookmark.fill")
        try defaults.set(JSONEncoder().encode([personal]), forKey: "saved_bookmarks")
        let store = BookmarkStore(defaults: defaults)
        XCTAssertFalse(store.contains("https://github.com/"))
        for item in BookmarkItem.githubPresets {
            XCTAssertEqual(store.add(item.url, title: item.title), .added)
            XCTAssertTrue(store.contains(item.url))
            XCTAssertEqual(store.add(item.url), .alreadySaved)
        }
        XCTAssertEqual(store.add("https://github.com/"), .alreadySaved)
        XCTAssertTrue(store.presets.isEmpty)
        let restored = BookmarkStore(defaults: defaults)
        XCTAssertEqual(restored.personal.count, 3)
        XCTAssertEqual(restored.personal.last, personal)
        XCTAssertEqual(restored.personal, store.personal)
        XCTAssertTrue(restored.remove(ids: Set(restored.personal.prefix(2).map(\.id))))
        XCTAssertEqual(restored.presets, BookmarkItem.githubPresets)
        XCTAssertFalse(restored.contains("https://github.com"))
        XCTAssertEqual(BookmarkStore(defaults: defaults).personal, [personal])
    }

    @MainActor
    func testBookmarkFailurePreservesSavedData() async throws {
        let suite = "BookmarkTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let unreadable = Data("unknown schema".utf8)
        defaults.set(unreadable, forKey: "saved_bookmarks")
        let store = BookmarkStore(defaults: defaults)
        for address in ["", "https://", "file:///tmp/a", "about:blank", "javascript:void(0)"] {
            XCTAssertEqual(store.add(address), .invalidURL)
        }
        XCTAssertEqual(store.add("https://example.invalid"), .saveFailed)
        XCTAssertEqual(defaults.data(forKey: "saved_bookmarks"), unreadable)
        XCTAssertTrue(store.personal.isEmpty)
    }

    @MainActor
    func testBrowserHistoryVisitsAndSearch() async throws {
        let suite = "BrowserHistoryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = BrowserHistoryStore(defaults: defaults)
        let root = try XCTUnwrap(URL(string: "https://example.invalid"))
        let slash = try XCTUnwrap(URL(string: "https://example.invalid/"))
        let detail = try XCTUnwrap(URL(string: "https://example.invalid/guide?q=ios#ipa"))
        let noon = Calendar.current.startOfDay(for: Date()).addingTimeInterval(12 * 3600)
        let yesterday = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -1, to: noon))
        store.record(url: root, title: "昨天的首页", at: yesterday)
        store.record(url: root, title: "旧标题", at: noon)
        store.record(url: detail, title: "  IPA 指南\n", at: noon.addingTimeInterval(60))
        store.record(url: slash, title: "新版首页", at: noon.addingTimeInterval(120))
        let restored = BrowserHistoryStore(defaults: defaults)
        XCTAssertEqual(restored.visits, store.visits)
        XCTAssertEqual(restored.visits.map(\.title), ["新版首页", "IPA 指南", "昨天的首页"])
        XCTAssertEqual(restored.visits.first?.visitedAt, noon.addingTimeInterval(120))
        XCTAssertEqual(restored.visits.filter { $0.matches("ipa 指") }.map(\.url), [detail])
        XCTAssertEqual(restored.visits.filter { $0.matches("GUIDE?q=ios") }.map(\.url), [detail])
        restored.remove(ids: [restored.visits[1].id])
        XCTAssertEqual(BrowserHistoryStore(defaults: defaults).visits.map(\.url), [slash, root])
    }

    @MainActor
    func testBrowserHistoryLimitsAndClearing() async throws {
        let suite = "BrowserHistoryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("bookmark", forKey: "saved_bookmarks")
        defaults.set("downloads", forKey: "stored_download_tasks")
        let store = BrowserHistoryStore(defaults: defaults, limit: 2)
        for invalid in ["about:blank", "file:///tmp/example", "https://name:secret@example.invalid/"] {
            store.record(url: try XCTUnwrap(URL(string: invalid)), title: "跳过")
        }
        XCTAssertTrue(store.visits.isEmpty)
        for i in 1...3 {
            let url = try XCTUnwrap(URL(string: "https://example.invalid/\(i)"))
            store.record(url: url, title: i == 3 ? " \n" : nil)
        }
        XCTAssertEqual(store.visits.map(\.title), ["example.invalid", "example.invalid"])
        XCTAssertEqual(store.visits.map(\.url.path), ["/3", "/2"])
        store.clear()
        XCTAssertTrue(BrowserHistoryStore(defaults: defaults).visits.isEmpty)
        XCTAssertEqual(defaults.string(forKey: "saved_bookmarks"), "bookmark")
        XCTAssertEqual(defaults.string(forKey: "stored_download_tasks"), "downloads")
    }

    @MainActor
    func testDelayedHistoryTitle() async throws {
        let suite = "BrowserHistoryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = BrowserHistoryStore(defaults: defaults)
        let url = try XCTUnwrap(URL(string: "https://example.invalid/document"))
        let date = Calendar.current.startOfDay(for: Date()).addingTimeInterval(3600)
        let original = try XCTUnwrap(store.record(url: url, title: nil, at: date))
        store.updateTitle("  使用指南\n", for: original)
        store.updateTitle("   ", for: original)
        XCTAssertEqual(store.visits.map(\.title), ["使用指南"])
        XCTAssertEqual(store.visits.first?.visitedAt, date)
        XCTAssertEqual(BrowserHistoryStore(defaults: defaults).visits, store.visits)
        let refreshed = try XCTUnwrap(store.record(url: url, title: "新标题", at: date.addingTimeInterval(5)))
        store.updateTitle("过期的标题", for: original)
        XCTAssertEqual(store.visits.map(\.title), ["新标题"])
        store.clear()
        store.updateTitle("清空后的回调", for: refreshed)
        XCTAssertTrue(BrowserHistoryStore(defaults: defaults).visits.isEmpty)
    }

    func testBrowserDownloadResponseAndCancellationRules() throws {
        XCTAssertTrue(BrowserView.shouldInterceptDownloadResponse(
            mimeType: "application/octet-stream", contentDisposition: nil,
            canShowMIMEType: false, isForMainFrame: false))
        XCTAssertTrue(BrowserView.shouldInterceptDownloadResponse(
            mimeType: "application/zip", contentDisposition: nil,
            canShowMIMEType: false, isForMainFrame: true))
        XCTAssertTrue(BrowserView.shouldInterceptDownloadResponse(
            mimeType: "application/x-custom", contentDisposition: "attachment; filename=\"demo.ipa\"",
            canShowMIMEType: false, isForMainFrame: false))
        XCTAssertTrue(BrowserView.shouldInterceptDownloadResponse(
            mimeType: "application/x-custom", contentDisposition: nil,
            canShowMIMEType: false, isForMainFrame: true))
        // 非主框架的未知非附件响应不应误判为下载（防止第三方 iframe 意外关闭浏览器）
        XCTAssertFalse(BrowserView.shouldInterceptDownloadResponse(
            mimeType: "application/x-custom", contentDisposition: nil,
            canShowMIMEType: false, isForMainFrame: false))
        XCTAssertFalse(BrowserView.shouldInterceptDownloadResponse(
            mimeType: "application/json", contentDisposition: nil,
            canShowMIMEType: false, isForMainFrame: true))
        XCTAssertFalse(BrowserView.shouldInterceptDownloadResponse(
            mimeType: "text/html", contentDisposition: nil,
            canShowMIMEType: true, isForMainFrame: true))

        XCTAssertTrue(BrowserView.isExpectedNavigationCancellation(
            NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)))
        XCTAssertTrue(BrowserView.isExpectedNavigationCancellation(
            NSError(domain: "WebKitErrorDomain", code: 102)))
        XCTAssertFalse(BrowserView.isExpectedNavigationCancellation(
            NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)))

        // 损坏图标负缓存与有效覆盖后的自动恢复
        let iconURL = FileManager.default.temporaryDirectory.appendingPathComponent("neg-icon-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: iconURL) }
        XCTAssertNil(AppIconView.loadIcon(at: iconURL.path, targetSize: 48, scale: 2))
        try Data("not-a-png".utf8).write(to: iconURL)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(10)], ofItemAtPath: iconURL.path)
        XCTAssertNil(AppIconView.loadIcon(at: iconURL.path, targetSize: 48, scale: 2))
        XCTAssertNil(AppIconView.loadIcon(at: iconURL.path, targetSize: 48, scale: 2))
        let validPNG = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAEklEQVR4nGMQMgmrmLWHAUIBAB00BNV1bk+wAAAAAElFTkSuQmCC"))
        let nextURL = FileManager.default.temporaryDirectory.appendingPathComponent("valid-icon-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: nextURL) }
        try validPNG.write(to: nextURL)
        XCTAssertNotNil(AppIconView.loadIcon(at: nextURL.path, targetSize: 48, scale: 2))
    }
}
