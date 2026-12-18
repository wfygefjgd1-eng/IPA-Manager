import Combine
import Foundation

struct BrowserVisit: Identifiable, Codable, Equatable {
    let id: UUID
    let url: URL
    let title: String
    let visitedAt: Date

    static func canRecord(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty else { return false }
        return url.user == nil && url.password == nil
    }

    func matches(_ query: String) -> Bool {
        query.isEmpty || title.localizedCaseInsensitiveContains(query) ||
            url.absoluteString.localizedCaseInsensitiveContains(query)
    }
}

/// 只在第一次成功访问网页或查看历史时加载，不参与下载进度刷新和书签存储。
@MainActor
final class BrowserHistoryStore: ObservableObject {
    static let shared = BrowserHistoryStore()

    @Published private(set) var visits: [BrowserVisit]
    private let defaults: UserDefaults
    private static let key = "browser_history_v1"
    private let limit: Int

    init(defaults: UserDefaults = .standard, limit: Int = 500) {
        self.defaults = defaults
        self.limit = limit
        let data = defaults.data(forKey: Self.key)
        let saved = data.flatMap { try? JSONDecoder().decode([BrowserVisit].self, from: $0) } ?? []
        visits = Array(saved.lazy.filter { BrowserVisit.canRecord($0.url) }.prefix(limit))
    }

    func record(url: URL, title: String?, at date: Date = Date()) {
        guard BrowserVisit.canRecord(url), let host = url.host else { return }
        let name = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let visit = BrowserVisit(id: UUID(), url: url,
                                 title: name.isEmpty ? host : String(name.prefix(256)), visitedAt: date)
        let calendar = Calendar.current
        let address = BookmarkItem.addressKey(url.absoluteString)
        // 当天反复刷新或重新打开同一网址，只保留最新的时间和标题。不同日期分开保留。
        var updated = visits.filter {
            !calendar.isDate($0.visitedAt, inSameDayAs: date) ||
                BookmarkItem.addressKey($0.url.absoluteString) != address
        }
        updated.insert(visit, at: 0)
        save(Array(updated.prefix(limit)))
    }

    func remove(ids: Set<UUID>) {
        save(visits.filter { !ids.contains($0.id) })
    }

    func clear() {
        save([])
    }

    private func save(_ updated: [BrowserVisit]) {
        if updated.isEmpty {
            defaults.removeObject(forKey: Self.key)
        } else if let data = try? JSONEncoder().encode(updated) {
            defaults.set(data, forKey: Self.key)
        } else {
            return
        }
        visits = updated
    }
}
