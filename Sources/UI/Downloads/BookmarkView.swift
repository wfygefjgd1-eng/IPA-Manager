import SwiftUI

struct BookmarkView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = BookmarkStore.shared
    @State private var newBookmarkURL = ""
    @State private var isAdding = false
    @State private var notice: String?
    @State private var noticeWorkItem: DispatchWorkItem?
    let onSelect: (URL) -> Void

    init(onSelect: @escaping (URL) -> Void) {
        self.onSelect = onSelect
    }

    var body: some View {
        NavigationStack {
            List {
                if !store.personal.isEmpty {
                    Section("我的书签") {
                        ForEach(store.personal) { item in
                            bookmarkRow(item)
                        }
                        .onDelete { offsets in
                            let ids = Set(offsets.map { store.personal[$0].id })
                            if !store.remove(ids: ids) { showNotice("书签删除失败，请重试") }
                        }
                    }
                }
                if !store.presets.isEmpty {
                    Section("内置书签") {
                        ForEach(store.presets) { item in
                            bookmarkRow(item)
                        }
                    }
                }
            }
            .navigationTitle("书签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        newBookmarkURL = ""
                        isAdding = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("添加书签")
                    .accessibilityIdentifier("bookmarks.add")
                }
            }
            .alert("添加书签", isPresented: $isAdding) {
                TextField("https://...", text: $newBookmarkURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("取消", role: .cancel) {}
                Button("添加", action: addFromTextField)
            } message: {
                Text("请输入网址")
            }
            .overlay(alignment: .bottom) {
                if let notice {
                    Text(notice)
                        .font(.subheadline.weight(.medium))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .background(.thickMaterial, in: Capsule())
                        .shadow(color: .black.opacity(0.12), radius: 7, y: 3)
                        .padding(16)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("bookmarks.notice")
                }
            }
            .onDisappear { noticeWorkItem?.cancel() }
        }
    }

    private func bookmarkRow(_ item: BookmarkItem) -> some View {
        Button {
            if let url = URL(string: item.url) {
                onSelect(url)
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: item.icon)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Text(item.url)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("\(item.title)，\(item.url)"))
        .accessibilityIdentifier(item.isPreset ? "bookmarks.preset" : "bookmarks.personal")
    }

    private func addFromTextField() {
        let trimmed = newBookmarkURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = trimmed.contains("://") ? trimmed : "https://" + trimmed
        showNotice(store.add(address).message)
    }

    private func showNotice(_ message: String) {
        noticeWorkItem?.cancel()
        notice = message
        UIAccessibility.post(notification: .announcement, argument: message)
        let task = DispatchWorkItem { notice = nil }
        noticeWorkItem = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: task)
    }
}
