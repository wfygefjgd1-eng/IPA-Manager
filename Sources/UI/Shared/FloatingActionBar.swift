import SwiftUI

/// 两个文件列表共用相同的选择操作。删除的内容和确认流程仍由对应页面管理。
struct FloatingActionBar: View {
    let isSelecting: Bool
    let selectedCount: Int
    let allSelected: Bool
    let select: () -> Void
    let cancel: () -> Void
    let toggleAll: () -> Void
    let invert: () -> Void
    let delete: () -> Void
    let confirmClear: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            if isSelecting {
                Button(action: cancel) {
                    Text("取消").frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityIdentifier("selection.cancel")
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        Button(action: toggleAll) {
                            Text(allSelected ? "取消全选" : "全选").frame(minWidth: 44, minHeight: 44)
                        }
                        Button(action: invert) {
                            Text("反选").frame(minWidth: 44, minHeight: 44)
                        }
                    }
                    .fixedSize()
                    Menu {
                        Button(allSelected ? "取消全选" : "全选", action: toggleAll)
                        Button("反选", action: invert)
                    } label: {
                        Label("选择范围", systemImage: "checklist")
                            .labelStyle(.iconOnly)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                }
                Spacer(minLength: 0)
                Button(role: .destructive, action: delete) {
                    Label("删除 (\(selectedCount))", systemImage: "trash")
                        .monospacedDigit()
                        .frame(minHeight: 44)
                }
                .accessibilityIdentifier("selection.delete")
                .disabled(selectedCount == 0)
                .layoutPriority(1)
            } else {
                Button(role: .destructive, action: confirmClear) {
                    Label("全部清除", systemImage: "trash").frame(minHeight: 44)
                }
                .accessibilityIdentifier("selection.clear")
                Spacer(minLength: 0)
                Button(action: select) {
                    Label("选择", systemImage: "checkmark.circle")
                        .fontWeight(.semibold)
                        .frame(minHeight: 44)
                }
                .accessibilityIdentifier("selection.begin")
            }
        }
        .font(.body)
        .buttonStyle(.borderless)
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }
}
