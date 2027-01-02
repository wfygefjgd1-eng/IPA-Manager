import SwiftUI

struct AppsView: View {
    @EnvironmentObject private var appState: AppState
    @State private var selectedApp: AppInfo?
    @State private var showClearAllAlert = false
    /// 多选删除模式：true 时行变为勾选交互，操作按钮移到底部悬浮条
    @State private var isSelecting = false
    /// 多选模式下已勾选的应用 id
    @State private var selectedIDs: Set<UUID> = []

    var body: some View {
        NavigationStack {
            Group {
                if appState.isRefreshingInstalledApps && appState.installedApps.isEmpty {
                    // 启动/删除后的扫描期：显示加载态而非"暂无应用"空态，避免误认为没有应用
                    ProgressView("正在扫描已签应用...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if appState.installedApps.isEmpty {
                    LibraryEmptyState(
                        symbol: "checkmark.seal.fill",
                        title: "暂无已签名应用",
                        message: "在首页导入并签名后，应用会显示在这里。",
                        buttonTitle: "前往首页"
                    ) { appState.selectedTab = 0 }
                    .scrollableWhenNeeded()
                } else {
                    List {
                        ForEach(appState.installedApps) { app in
                            Button {
                                if isSelecting {
                                    toggleSelection(app.id)
                                } else {
                                    selectedApp = app
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    // 多选模式：行首勾选圈（点击切换选中，由 Button 统一处理）
                                    if isSelecting {
                                        Image(systemName: selectedIDs.contains(app.id) ? "checkmark.circle.fill" : "circle")
                                            .font(.title3)
                                            .foregroundColor(selectedIDs.contains(app.id) ? .accentColor : .secondary)
                                    }
                                    LibraryAppRow(
                                        app: app,
                                        detail: "\(app.version) · \(app.sizeDescription)",
                                        showsDisclosure: !isSelecting
                                    )
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("library.item")
                            .accessibilityAddTraits(selectedIDs.contains(app.id) ? .isSelected : [])
                            .deleteDisabled(isSelecting)
                        }
                        .onDelete(perform: deleteApps)
                    }
                    .listStyle(.insetGrouped)
                    // 刷新会经 makeInstalledAppInfo 重建全部 AppInfo（每个条目都拿到
                    // 新 UUID）：及时剪掉已失效的 id，否则勾选计数虚报、"删除选中"
                    // 匹配不到任何条目静默失效、全选/反选判定错乱
                    .onChange(of: appState.installedApps) { apps in
                        if apps.isEmpty && isSelecting {
                            exitSelection()
                        } else {
                            selectedIDs.formIntersection(Set(apps.map(\.id)))
                        }
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        floatingActionBar
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground))
            .navigationTitle("已签应用")
            .sheet(item: $selectedApp) { app in
                AppDetailView(app: app)
            }
            .alert("全部清除已签应用？", isPresented: $showClearAllAlert) {
                Button("全部清除", role: .destructive) {
                    clearAllSignedApps()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将删除全部 \(appState.installedApps.count) 个已签应用及对应文件，此操作不可撤销。")
            }
        }
    }

    private var floatingActionBar: some View {
        FloatingActionBar(
            isSelecting: isSelecting,
            selectedCount: selectedCount,
            allSelected: allSelected,
            select: enterSelection,
            cancel: exitSelection,
            toggleAll: toggleSelectAll,
            invert: invertSelection,
            delete: deleteSelectedApps,
            confirmClear: { showClearAllAlert = true }
        )
    }

    /// 滑动删除：移除指定索引的已签应用（批量删除只触发一次全量重扫）
    private func deleteApps(at offsets: IndexSet) {
        guard offsets.allSatisfy({ $0 < appState.installedApps.count }) else { return }
        let appsToRemove = offsets.map { appState.installedApps[$0] }
        appState.removeSignedApps(appsToRemove)
    }

    /// 全部清除：移除所有已签应用及其文件（批量删除只触发一次全量重扫）
    private func clearAllSignedApps() {
        let all = appState.installedApps
        appState.removeSignedApps(all)
    }

    // MARK: - 多选删除

    /// 实际可删除的勾选数（勾选集合与当前列表的交集大小）：onChange 剪枝之外的
    /// 双保险，保证按钮计数与真实删除数一致
    private var selectedCount: Int {
        guard !selectedIDs.isEmpty else { return 0 }
        return appState.installedApps.lazy.filter { selectedIDs.contains($0.id) }.count
    }

    /// 是否已全选当前列表（用于"全选 / 取消全选"切换）
    private var allSelected: Bool {
        !appState.installedApps.isEmpty && selectedCount == appState.installedApps.count
    }

    /// 全选 / 取消全选：已全选时清空勾选，否则选中全部应用
    private func toggleSelectAll() {
        if allSelected {
            selectedIDs.removeAll()
        } else {
            selectedIDs = Set(appState.installedApps.map { $0.id })
        }
    }

    /// 反选：勾选当前未选中的、取消当前已选中的
    private func invertSelection() {
        let allIDs = Set(appState.installedApps.map { $0.id })
        selectedIDs = allIDs.subtracting(selectedIDs)
    }

    private func enterSelection() {
        selectedIDs.removeAll()
        isSelecting = true
    }

    private func exitSelection() {
        isSelecting = false
        selectedIDs.removeAll()
    }

    private func toggleSelection(_ id: UUID) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    /// 删除勾选中的应用（只删本次勾选的，保留其余文件），删除后退出多选模式。
    /// 若期间列表被外部改动（应用被删/重扫），以当前 installedApps 为准重新匹配。
    private func deleteSelectedApps() {
        let selected = appState.installedApps.filter { selectedIDs.contains($0.id) }
        guard !selected.isEmpty else { return }
        appState.removeSignedApps(selected)
        exitSelection()
    }
}
