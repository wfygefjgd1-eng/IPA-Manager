import SwiftUI

/// 两个页面共用同一对触点。只让圆形按钮接收点击，空隙仍可滚动列表或网页。
struct BrowserEdgeActions: View {
    enum Page {
        case downloads, browser
    }

    let page: Page
    var bookmarked = false
    let upper: () -> Void
    let lower: () -> Void

    private static let diameter: CGFloat = 54
    private static let edge: CGFloat = 8
    static let contentInset = edge + diameter + 8

    var body: some View {
        VStack(spacing: 18) {
            Button(action: upper) {
                Image(systemName: page == .downloads ? "safari" : "xmark")
                    .font(.system(size: page == .downloads ? 26 : 21, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: Self.diameter, height: Self.diameter)
                    .background((page == .browser ? Color.red : Color.blue).gradient, in: Circle())
                    .contentShape(Circle())
            }
            .accessibilityLabel(page == .downloads ? "浏览器" : "关闭")
            .accessibilityIdentifier(page == .downloads ? "downloads.browser" : "browser.close")

            Button(action: lower) {
                Image(systemName: bookmarked ? "bookmark.fill" : "bookmark")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(Color.blue)
                    .overlay {
                        if page == .browser {
                            Image(systemName: bookmarked ? "checkmark" : "plus")
                                .font(.system(size: 10, weight: .heavy))
                                .foregroundStyle(bookmarked ? Color.white : Color.blue)
                                .offset(y: -2)
                        }
                    }
                    .frame(width: Self.diameter, height: Self.diameter)
                    .background(Color(.secondarySystemGroupedBackground), in: Circle())
                    .overlay { Circle().strokeBorder(Color.primary.opacity(0.08)) }
                    .contentShape(Circle())
            }
            .accessibilityLabel(page == .downloads ? "书签" : "添加书签")
            .accessibilityValue(bookmarked ? "已收藏" : "")
            .accessibilityIdentifier(page == .downloads ? "downloads.bookmarks" : "browser.addBookmark")
        }
        .buttonStyle(.plain)
        .shadow(color: .black.opacity(0.14), radius: 7, y: 3)
        .padding(.leading, Self.edge)
        .frame(maxHeight: .infinity)
        .ignoresSafeArea(.container, edges: .vertical)
    }
}
