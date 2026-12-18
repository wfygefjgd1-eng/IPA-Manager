import SwiftUI

/// 下载页和浏览器共用前两个触点。只有圆形按钮接收点击，间隙仍能滚动网页或列表。
struct BrowserEdgeActions: View {
    enum Page {
        case downloads(history: () -> Void)
        case browser
    }

    let page: Page
    var bookmarked = false
    let upper: () -> Void
    let lower: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.verticalSizeClass) private var heightClass

    private static let diameter: CGFloat = 54
    private static let gap: CGFloat = 18
    private static let edge: CGFloat = 8
    static let contentInset = edge + diameter + 8

    var body: some View {
        let step = Self.diameter + Self.gap
        VStack(spacing: Self.gap) {
            switch page {
            case .downloads(let history):
                downloadButton("safari", "浏览器", "downloads.browser", action: upper)
                downloadButton("bookmark", "书签", "downloads.bookmarks", action: lower)
                downloadButton("clock", "历史记录", "downloads.history", action: history)
            case .browser:
                closeButton
                bookmarkButton
            }
        }
        // 竖屏让历史记录排在原有两键下方。横屏整体上移半格，避开底栏。
        .padding(.top, isDownloads && heightClass != .compact ? step : 0)
        .padding(.bottom, !isDownloads && heightClass == .compact ? step : 0)
        .buttonStyle(.plain)
        .padding(.leading, Self.edge)
        .frame(maxHeight: .infinity)
        .ignoresSafeArea(.container, edges: .vertical)
    }

    private var isDownloads: Bool {
        if case .downloads = page { return true }
        return false
    }

    private var downloadTint: Color {
        if contrast == .increased { return .primary }
        return colorScheme == .dark
            ? Color(red: 0.64, green: 0.72, blue: 0.81)
            : Color(red: 0.29, green: 0.40, blue: 0.51)
    }

    private func downloadButton(_ symbol: String, _ label: String, _ identifier: String,
                                action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 23, weight: .medium))
                .foregroundStyle(downloadTint)
                .frame(width: Self.diameter, height: Self.diameter)
                .background(Color(.secondarySystemGroupedBackground).opacity(0.65), in: Circle())
                .background(.regularMaterial, in: Circle())
                .overlay { Circle().strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06)) }
                .shadow(color: .black.opacity(0.04), radius: 3, y: 1)
                .contentShape(Circle())
        }
        .accessibilityLabel(Text(label))
        .accessibilityIdentifier(identifier)
    }

    private var closeButton: some View {
        Button(action: upper) {
            Image(systemName: "xmark")
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: Self.diameter, height: Self.diameter)
                .background(Color.red.gradient, in: Circle())
                .contentShape(Circle())
        }
        .shadow(color: .black.opacity(0.14), radius: 7, y: 3)
        .accessibilityLabel("关闭")
        .accessibilityIdentifier("browser.close")
    }

    private var bookmarkButton: some View {
        Button(action: lower) {
            Image(systemName: bookmarked ? "bookmark.fill" : "bookmark")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(Color.blue)
                .overlay {
                    Image(systemName: bookmarked ? "checkmark" : "plus")
                        .font(.system(size: 10, weight: .heavy))
                        .foregroundStyle(bookmarked ? Color.white : Color.blue)
                        .offset(y: -2)
                }
                .frame(width: Self.diameter, height: Self.diameter)
                .background(Color(.secondarySystemGroupedBackground), in: Circle())
                .overlay { Circle().strokeBorder(Color.primary.opacity(0.08)) }
                .contentShape(Circle())
        }
        .shadow(color: .black.opacity(0.14), radius: 7, y: 3)
        .accessibilityLabel("添加书签")
        .accessibilityValue(bookmarked ? "已收藏" : "")
        .accessibilityIdentifier("browser.addBookmark")
    }
}
