import SwiftUI
import UniformTypeIdentifiers

struct HomeView: View {
    @Binding var selection: AppTab
    @State private var showBrowser = false
    @EnvironmentObject private var appState: AppState
    @State private var showFileImporter = false
    @State private var showAlert = false
    @State private var alertMessage = ""

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 16) {
                    statusCard
                    functionGrid
                    recentSignings
                }
                .padding()
            }
            .navigationTitle("IPA Manager")
            .sheet(isPresented: $showBrowser) { BrowserView() }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.ipaType, .zip],
                allowsMultipleSelection: true
            ) { result in
                handleImport(result)
            }
            .alert("提示", isPresented: $showAlert) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(alertMessage)
            }
        }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("证书状态")
                .font(.headline)

            if let cert = appState.selectedCertificate {
                Label {
                    Text("\(cert.name) · \(cert.statusDescription)")
                } icon: {
                    Image(systemName: cert.status == .valid ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundColor(cert.status == .valid ? .green : .red)
                }
            } else {
                Label {
                    Text("未选择证书")
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundColor(.orange)
                }
            }

            Divider()

            if let profile = appState.selectedProfile {
                Label {
                    Text("\(profile.name) · \(profile.statusDescription)")
                } icon: {
                    Image(systemName: "doc.badge.gearshape")
                        .foregroundColor(profile.status == .valid ? .green : .red)
                }
            } else {
                Label {
                    Text("未选择描述文件")
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundColor(.orange)
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground))
        .cornerRadius(12)
    }

    private var functionGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
            functionCard(
                title: "下载应用",
                icon: "arrow.down.circle.fill",
                color: .blue
            ) {
                showBrowser = true
            }

            functionCard(
                title: "导入文件",
                icon: "square.and.arrow.down.fill",
                color: .green
            ) {
                showFileImporter = true
            }

            functionCard(
                title: "证书管理",
                icon: "lock.shield.fill",
                color: .orange
            ) {
                selection = .certificates
            }

            functionCard(
                title: "应用库",
                icon: "apps.iphone",
                color: .purple
            ) {
                selection = .apps
            }
        }
    }

    private func functionCard(title: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 28))
                    .foregroundColor(color)
                Text(title)
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .foregroundColor(.primary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
            .background(Color(.secondarySystemBackground))
            .cornerRadius(12)
        }
    }

    private var recentSignings: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("最近签名任务")
                .font(.headline)

            if appState.signingTasks.isEmpty {
                Text("暂无签名任务")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ForEach(Array(appState.signingTasks.suffix(5).reversed())) { task in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(task.sourceAppName.isEmpty ? "未命名" : task.sourceAppName)
                                .font(.subheadline)
                            Text(task.createdAt, style: .date)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Text(task.statusDescription)
                            .font(.caption)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(statusColor(task.status))
                            .cornerRadius(6)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func statusColor(_ status: SigningTask.Status) -> Color {
        switch status {
        case .success: return .green.opacity(0.2)
        case .failed: return .red.opacity(0.2)
        case .processing: return .blue.opacity(0.2)
        case .queued: return .gray.opacity(0.2)
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            var messages: [String] = []
            for url in urls {
                appState.importFile(from: url) { importResult in
                    switch importResult {
                    case .success(let app):
                        messages.append("已导入: \(app.name) (\(app.version))")
                    case .failure(let error):
                        messages.append("\(url.lastPathComponent): \(error.localizedDescription)")
                    }
                    if messages.count == urls.count {
                        alertMessage = messages.joined(separator: "\n")
                        showAlert = true
                    }
                }
            }
        case .failure(let error):
            alertMessage = error.localizedDescription
            Logger.error("导入失败: \(error)")
            showAlert = true
        }
    }
}


