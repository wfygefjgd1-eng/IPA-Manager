import Combine
import Foundation

struct BookmarkItem: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var title: String
    var url: String
    var icon: String
    var isPreset: Bool = false

    var addressKey: String { Self.addressKey(url) }

    /// WebKit 会为站点根地址补上斜杠。路径、查询参数和锚点仍按原值区分。
    static func addressKey(_ url: String) -> String {
        guard var parts = URLComponents(string: url), parts.percentEncodedPath == "/" else { return url }
        parts.percentEncodedPath = ""
        return parts.string ?? url
    }

    static let githubPresets: [BookmarkItem] = [
        BookmarkItem(title: "GitHub", url: "https://github.com", icon: "globe", isPreset: true),
        BookmarkItem(title: "GitHub Releases", url: "https://github.com/releases", icon: "tag.fill", isPreset: true)
    ]
}

/// 浏览器与两个书签入口始终观察同一份个人书签。内置入口本身不表示用户已收藏。
@MainActor
final class BookmarkStore: ObservableObject {
    static let shared = BookmarkStore()

    enum Result: Equatable {
        case added, alreadySaved, invalidURL, saveFailed

        var isSaved: Bool { self == .added || self == .alreadySaved }

        var message: String {
            switch self {
            case .added: return "已添加到我的书签"
            case .alreadySaved: return "已在我的书签中"
            case .invalidURL: return "请输入有效的网页地址"
            case .saveFailed: return "书签保存失败，请重试"
            }
        }
    }

    private static let key = "saved_bookmarks"
    private let defaults: UserDefaults
    private var keys = Set<String>()
    private var canWrite = true
    @Published private(set) var personal: [BookmarkItem] = []

    /// 显式收藏内置网址后只在「我的书签」显示。删除个人收藏后恢复内置入口。
    var presets: [BookmarkItem] {
        BookmarkItem.githubPresets.filter { !keys.contains($0.addressKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        guard defaults.object(forKey: Self.key) != nil else { return }
        guard let data = defaults.data(forKey: Self.key),
              let saved = try? JSONDecoder().decode([BookmarkItem].self, from: data) else {
            // 无法识别旧数据时不以空列表覆盖它，也不提示保存成功。
            canWrite = false
            return
        }
        // 220 把内置项连同图标一起写进了个人列表。不能仅凭网址过滤，
        // 否则用户主动收藏的 GitHub 首页也会在下一次打开时消失。
        let items = saved.filter { item in
            !item.isPreset && !BookmarkItem.githubPresets.contains {
                $0.addressKey == item.addressKey && $0.title == item.title && $0.icon == item.icon
            }
        }
        keys = Set(items.map(\.addressKey))
        personal = items
    }

    func contains(_ url: String) -> Bool {
        keys.contains(BookmarkItem.addressKey(url))
    }

    func add(_ address: String, title: String? = nil) -> Result {
        let raw = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", let host = url.host, !host.isEmpty else {
            return .invalidURL
        }
        guard !contains(url.absoluteString) else { return .alreadySaved }
        let pageTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fallback = url.path.isEmpty || url.path == "/" ? host : url.lastPathComponent
        let item = BookmarkItem(title: pageTitle.isEmpty ? fallback : String(pageTitle.prefix(256)),
                                url: url.absoluteString, icon: "bookmark.fill")
        return save([item] + personal) ? .added : .saveFailed
    }

    func remove(ids: Set<UUID>) -> Bool {
        save(personal.filter { !ids.contains($0.id) })
    }

    private func save(_ items: [BookmarkItem]) -> Bool {
        guard canWrite, let data = try? JSONEncoder().encode(items) else { return false }
        defaults.set(data, forKey: Self.key)
        guard defaults.data(forKey: Self.key) == data else { return false }
        keys = Set(items.map(\.addressKey))
        personal = items
        return true
    }
}
