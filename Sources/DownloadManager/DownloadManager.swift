import Foundation
import Combine

final class DownloadItem: ObservableObject, Identifiable {
    let id: UUID
    @Published var task: DownloadTask

    init(_ task: DownloadTask) {
        self.id = task.id
        self.task = task
    }
}

final class DownloadManager: NSObject, ObservableObject {
    static let shared = DownloadManager()

    private var session: URLSession!
    private var tasks: [UUID: URLSessionDownloadTask] = [:]
    private let store = UserDefaultsStore()
    private var lastProgress: [UUID: TimeInterval] = [:]
    private var itemsByID: [UUID: DownloadItem] = [:]
    @Published private(set) var items: [DownloadItem] = []
    var onDownloadComplete: ((URL) -> Void)?

    override init() {
        super.init()
        for var model in store.loadDownloadTasks() {
            if [.waiting, .downloading, .paused].contains(model.status) {
                model.status = .failed
                model.error = "下载已中断，可重新下载"
            }
            itemsByID[model.id] = DownloadItem(model)
        }
        items = itemsByID.values.sorted { $0.task.createdAt > $1.task.createdAt }
        let configuration = URLSessionConfiguration.default
        configuration.allowsCellularAccess = true
        configuration.timeoutIntervalForRequest = 60
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
    }

    private func add(_ task: DownloadTask) {
        let item = DownloadItem(task)
        itemsByID[item.id] = item
        items.insert(item, at: 0)
    }

    func startDownload(urlString: String, completion: @escaping (DownloadTask) -> Void) {
        var task = DownloadTask()
        task.url = urlString
        task.status = .downloading

        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty else {
            task.status = .failed
            task.error = "无效 URL"
            add(task)
            saveHistory()
            completion(task)
            return
        }

        let fileName = url.lastPathComponent
        task.fileName = fileName.isEmpty || fileName == "." || fileName == ".." || fileName.contains("/")
            ? "download"
            : fileName
        let sessionTask = session.downloadTask(with: url)
        add(task)
        tasks[task.id] = sessionTask
        sessionTask.taskDescription = task.id.uuidString
        saveHistory()
        sessionTask.resume()
        completion(task)
    }

    func pauseDownload(id: UUID) {
        guard itemsByID[id]?.task.status == .downloading else { return }
        tasks[id]?.suspend()
        itemsByID[id]?.task.status = .paused
        saveHistory()
    }

    func resumeDownload(id: UUID) {
        guard itemsByID[id]?.task.status == .paused else { return }
        tasks[id]?.resume()
        itemsByID[id]?.task.status = .downloading
        saveHistory()
    }

    func cancelDownload(id: UUID) {
        tasks[id]?.cancel()
        tasks.removeValue(forKey: id)
        itemsByID.removeValue(forKey: id)
        items.removeAll { $0.id == id }
        lastProgress.removeValue(forKey: id)
        saveHistory()
    }

    private func saveHistory() {
        store.saveDownloadTasks(items.map(\.task))
    }
}

extension DownloadManager: URLSessionDownloadDelegate {
    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let id = downloadTask.taskDescription.flatMap(UUID.init(uuidString:)) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - (lastProgress[id] ?? 0) >= 0.25, var model = itemsByID[id]?.task else { return }
        lastProgress[id] = now
        model.receivedBytes = totalBytesWritten
        model.totalBytes = totalBytesExpectedToWrite
        itemsByID[id]?.task = model
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let id = downloadTask.taskDescription.flatMap(UUID.init(uuidString:)) else { return }

        guard var model = itemsByID[id]?.task else { return }
        defer {
            tasks.removeValue(forKey: id)
            itemsByID[id]?.task = model
            lastProgress.removeValue(forKey: id)
            saveHistory()
        }

        guard let response = downloadTask.response as? HTTPURLResponse else {
            model.status = .failed
            model.error = "无效的 HTTP 响应"
            return
        }
        guard (200..<300).contains(response.statusCode) else {
            model.status = .failed
            model.error = "下载失败 (HTTP \(response.statusCode))"
            return
        }

        let destination = AppFileManager.shared.availableURL(in: .downloads, name: model.fileName)

        do {
            try FileManager.default.moveItem(at: location, to: destination)
            model.destinationPath = destination.path
            model.receivedBytes = AppFileManager.shared.fileSize(at: destination)
            model.totalBytes = model.receivedBytes
            model.status = .completed
            onDownloadComplete?(destination)
        } catch {
            model.status = .failed
            model.error = error.localizedDescription
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error = error else { return }
        guard let id = task.taskDescription.flatMap(UUID.init(uuidString:)) else { return }
        itemsByID[id]?.task.status = .failed
        itemsByID[id]?.task.error = error.localizedDescription
        tasks.removeValue(forKey: id)
        lastProgress.removeValue(forKey: id)
        saveHistory()
    }
}
