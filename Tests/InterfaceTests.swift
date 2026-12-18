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
}
