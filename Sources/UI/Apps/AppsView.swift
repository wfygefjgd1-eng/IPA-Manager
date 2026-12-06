import SwiftUI

struct AppsView: View {
    @EnvironmentObject private var appState: AppState
    @State private var selectedApp: AppInfo?

    var body: some View {
        NavigationView {
            Group {
                if appState.installedApps.isEmpty && appState.importedApps.isEmpty {
                    emptyView
                } else {
                    List {
                        appSection("已导入", apps: appState.importedApps)
                        appSection("已签名", apps: appState.installedApps)
                    }
                }
            }
            .navigationTitle("应用库")
            .sheet(item: $selectedApp) { app in
                AppDetailView(app: app)
            }
        }
    }

    private var emptyView: some View {
        VStack(spacing: 12) {
            Image(systemName: "apps.iphone")
                .font(.system(size: 48))
                .foregroundColor(.secondary)
            Text("暂无应用")
                .font(.headline)
            Text("从首页导入 IPA 或 ZIP 文件")
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
    }

    @ViewBuilder
    private func appSection(_ title: String, apps: [AppInfo]) -> some View {
        if !apps.isEmpty {
            Section(title) {
                ForEach(apps) { app in
                    Button { selectedApp = app } label: { appRow(app) }
                }
            }
        }
    }

    private func appRow(_ app: AppInfo) -> some View {
        HStack(spacing: 12) {
            AppIconView(iconPath: app.iconPath)
            VStack(alignment: .leading, spacing: 4) {
                Text(app.name.isEmpty ? "未命名" : app.name)
                    .font(.headline)
                Text(app.bundleID.isEmpty ? "未知 Bundle ID" : app.bundleID)
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text("\(app.version) · \(app.sizeDescription)")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(.vertical, 4)
    }
}