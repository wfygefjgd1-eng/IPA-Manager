import SwiftUI

struct BrowserHistoryView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.calendar) private var calendar
    @ObservedObject private var store = BrowserHistoryStore.shared
    @State private var query = ""
    @State private var confirmingClear = false
    let onSelect: (URL) -> Void

    init(onSelect: @escaping (URL) -> Void) {
        self.onSelect = onSelect
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.visits.isEmpty {
                    LibraryEmptyState(symbol: "clock.arrow.circlepath", title: "暂无历史记录",
                                      message: "用内置浏览器打开网页后，访问记录会显示在这里。")
                        .scrollableWhenNeeded()
                } else {
                    historyList
                        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                                    prompt: "搜索标题或网址")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground))
            .navigationTitle("历史记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("清空", role: .destructive) { confirmingClear = true }
                        .disabled(store.visits.isEmpty)
                        .accessibilityIdentifier("history.clear")
                        .confirmationDialog("清空所有浏览历史？", isPresented: $confirmingClear,
                                            titleVisibility: .visible) {
                            Button("清空历史记录", role: .destructive) {
                                query = ""
                                store.clear()
                            }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("书签和下载任务会保留。")
                        }
                }
            }
        }
    }

    private var historyList: some View {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let groups = Dictionary(grouping: store.visits.filter { $0.matches(search) }) {
            calendar.startOfDay(for: $0.visitedAt)
        }
        return List {
            ForEach(groups.keys.sorted(by: >), id: \.self) { day in
                let entries = groups[day] ?? []
                Section {
                    ForEach(entries) { visit in
                        row(visit)
                    }
                    .onDelete { offsets in
                        // 以筛选后的分组定位，避免跨日期或搜索时删除错误记录。
                        store.remove(ids: Set(offsets.map { entries[$0].id }))
                    }
                } header: {
                    if calendar.isDateInToday(day) {
                        Text("今天")
                    } else if calendar.isDateInYesterday(day) {
                        Text("昨天")
                    } else {
                        Text(day.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh_CN"))))
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if groups.isEmpty {
                Text("没有匹配的历史记录").foregroundStyle(.secondary)
            }
        }
    }

    private func row(_ visit: BrowserVisit) -> some View {
        let host = visit.url.host ?? visit.url.absoluteString
        let time = visit.visitedAt.formatted(date: .omitted, time: .shortened)
        return Button {
            onSelect(visit.url)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "globe")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(visit.title)
                        .font(.body.weight(.medium))
                        .lineLimit(2)
                    Text(visit.title == host ? visit.url.absoluteString : host)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(time)
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(visit.title))
        .accessibilityValue(Text("\(host)，\(time)"))
        .accessibilityIdentifier("history.visit")
    }
}
