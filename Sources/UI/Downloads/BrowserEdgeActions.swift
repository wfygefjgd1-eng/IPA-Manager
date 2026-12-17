import SwiftUI

/// 两个页面共用同一对触点。只让圆形按钮接收点击，空隙仍可滚动列表或网页。
struct BrowserEdgeActions: View {
    enum Page {
        case downloads, browser
    }

    let page: Page
    let upper: () -> Void
    let lower: () -> Void

    private static let diameter: CGFloat = 54
    private static let edge: CGFloat = 6
    private static let stagger: CGFloat = 6
    static let contentInset = edge + diameter + stagger + 8

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Button(action: upper) {
                Image(systemName: page == .downloads ? "safari" : "xmark")
                    .font(.system(size: page == .downloads ? 26 : 21, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: Self.diameter, height: Self.diameter)
                    .background(Color.blue.gradient, in: Circle())
                    .contentShape(Circle())
            }
            .accessibilityLabel(page == .downloads ? "浏览器" : "关闭")
            .accessibilityIdentifier(page == .downloads ? "downloads.browser" : "browser.close")

            Button(action: lower) {
                Image(systemName: "bookmark")
                    .font(.system(size: 22, weight: .semibold))
                    .overlay(alignment: .bottomTrailing) {
                        if page == .browser {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 15, weight: .bold))
                                .background(Color(.secondarySystemGroupedBackground), in: Circle())
                                .offset(x: 7, y: 3)
                        }
                    }
                    .foregroundStyle(Color.blue)
                    .frame(width: Self.diameter, height: Self.diameter)
                    .background(Color(.secondarySystemGroupedBackground), in: Circle())
                    .overlay { Circle().strokeBorder(Color.primary.opacity(0.08)) }
                    .contentShape(Circle())
            }
            .accessibilityLabel(page == .downloads ? "书签" : "添加书签")
            .accessibilityIdentifier(page == .downloads ? "downloads.bookmarks" : "browser.addBookmark")
            .padding(.leading, Self.stagger)
        }
        .buttonStyle(.plain)
        .shadow(color: .black.opacity(0.14), radius: 7, y: 3)
        .padding(.leading, Self.edge)
        .frame(maxHeight: .infinity)
        .ignoresSafeArea(.container, edges: .vertical)
    }
}
