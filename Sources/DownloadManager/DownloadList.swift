import Combine
import Foundation

/// 主队列上的单个下载。收到的字节数始终是最新值，只有界面通知需要合并。
final class DownloadItem: ObservableObject, Identifiable {
    let objectWillChange = ObservableObjectPublisher()
    let id: UUID
    private(set) var task: DownloadTask
    private var progressPending = false

    init(_ task: DownloadTask) {
        id = task.id
        self.task = task
    }

    fileprivate func replace(with model: DownloadTask) {
        objectWillChange.send()
        task = model
    }

    fileprivate func updateProgress(received: Int64, total: Int64) {
        task.receivedBytes = received
        task.totalBytes = total
        guard !progressPending else { return }
        progressPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.progressPending = false
            self?.objectWillChange.send()
        }
    }
}

/// 只在新增、删除或启动恢复时发布列表。进度、暂停、重试和完成只更新对应行。
final class DownloadList: ObservableObject {
    @Published private(set) var items: [DownloadItem] = []
    private var byID: [UUID: DownloadItem] = [:]

    func restore(_ saved: [DownloadTask]) {
        for task in saved where byID[task.id] == nil {
            byID[task.id] = DownloadItem(task)
        }
        items = byID.values.sorted { $0.task.createdAt > $1.task.createdAt }
    }

    subscript(id: UUID) -> DownloadTask? {
        get { byID[id]?.task }
        set {
            guard let task = newValue else {
                remove([id])
                return
            }
            if let item = byID[id] {
                item.replace(with: task)
            } else {
                let item = DownloadItem(task)
                byID[id] = item
                items.insert(item, at: 0)
            }
        }
    }

    func updateProgress(id: UUID, received: Int64, total: Int64) {
        byID[id]?.updateProgress(received: received, total: total)
    }

    func remove(_ ids: Set<UUID>) {
        for id in ids { byID.removeValue(forKey: id) }
        items.removeAll { ids.contains($0.id) }
    }
}
