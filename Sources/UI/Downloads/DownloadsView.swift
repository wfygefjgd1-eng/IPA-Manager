import SwiftUI

struct DownloadsView: View {
    @State private var showBrowser = false
    @ObservedObject private var manager = DownloadManager.shared

    var body: some View {
        NavigationView {
            Group {
                if manager.items.isEmpty {
                    emptyView
                } else {
                    List(manager.items) { item in
                        DownloadRow(item: item)
                    }
                }
            }
            .navigationTitle("下载")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showBrowser = true
                    } label: {
                        Image(systemName: "safari")
                    }
                }
            }
            .sheet(isPresented: $showBrowser) {
                BrowserView()
            }

        }
    }

    private var emptyView: some View {
        VStack(spacing: 12) {
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 48))
                .foregroundColor(.secondary)
            Text("暂无下载任务")
                .font(.headline)
            Text("点击右上角 Safari 图标，在浏览器中下载 IPA 或 ZIP")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
        }
    }

}

private struct DownloadRow: View {
    @ObservedObject var item: DownloadItem

    var body: some View {
        let task = item.task
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading) {
                    Text(task.fileName.isEmpty ? "未知文件" : task.fileName)
                        .font(.headline)
                    Text(task.error ?? task.statusDescription)
                        .font(.caption)
                        .foregroundColor(statusColor(task.status))
                }
                Spacer()
                Button {
                    togglePause(task)
                } label: {
                    Image(systemName: task.status == .paused ? "play.circle.fill" : "pause.circle.fill")
                        .foregroundColor(.accentColor)
                }
                .disabled(task.status != .downloading && task.status != .paused)
            }

            if task.totalBytes > 0 || task.status == .completed {
                ProgressView(value: task.progress)
            } else if task.status == .downloading {
                ProgressView()
            }

            HStack {
                Text(ByteCountFormatter.string(fromByteCount: task.receivedBytes, countStyle: .file))
                Spacer()
                if task.totalBytes > 0 {
                    Text(String(format: "%.0f%%", task.progress * 100))
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func statusColor(_ status: DownloadTask.Status) -> Color {
        switch status {
        case .completed: return .green
        case .failed: return .red
        case .downloading: return .blue
        default: return .secondary
        }
    }

    private func togglePause(_ task: DownloadTask) {
        if task.status == .paused {
            DownloadManager.shared.resumeDownload(id: task.id)
        } else {
            DownloadManager.shared.pauseDownload(id: task.id)
        }
    }

}
