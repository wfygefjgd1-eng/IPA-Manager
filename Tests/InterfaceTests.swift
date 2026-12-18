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

    func testBookmarkPersistence() {
        let defaults = UserDefaults.standard
        let before = defaults.object(forKey: "saved_bookmarks")
        defer { defaults.set(before, forKey: "saved_bookmarks") }
        let url = "https://example.invalid/sample/\(UUID().uuidString)"
        let store = BookmarkStore.shared
        XCTAssertTrue(store.addCurrentPage(url))
        XCTAssertTrue(store.addCurrentPage(url))
        XCTAssertEqual(store.load().filter { $0.url == url }.count, 1)
        XCTAssertEqual(store.load().filter(\.isPreset), BookmarkItem.githubPresets)
    }

    func testLegacy220Bookmarks() throws {
        let defaults = UserDefaults.standard
        let key = "saved_bookmarks"
        let before = defaults.object(forKey: key)
        defer { defaults.set(before, forKey: key) }
        let legacy = BookmarkItem(title: "GitHub", url: "https://github.com", icon: "globe")
        let personal = BookmarkItem(title: "我的项目", url: "https://github.com/example/project", icon: "bookmark")
        let query = BookmarkItem(title: "查询", url: "https://github.com/?q=ios#top", icon: "bookmark")
        try defaults.set(JSONEncoder().encode([legacy, personal, legacy, query]), forKey: key)
        let store = BookmarkStore.shared
        let expected = BookmarkItem.githubPresets + [personal, query]
        XCTAssertEqual(store.load(), expected)
        XCTAssertTrue(store.addCurrentPage("https://github.com/"))
        store.save(store.load())
        XCTAssertEqual(store.load(), expected)
        let data = try XCTUnwrap(defaults.data(forKey: key))
        XCTAssertEqual(try JSONDecoder().decode([BookmarkItem].self, from: data), [personal, query])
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
}
