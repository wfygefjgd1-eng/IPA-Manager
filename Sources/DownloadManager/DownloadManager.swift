import Foundation
import Combine

final class DownloadManager: NSObject, ObservableObject {
    static let shared = DownloadManager()

    private var session: URLSession!
    private var tasks: [UUID: URLSessionDownloadTask] = [:]
    private let store = UserDefaultsStore()
    private var lastProgress: [UUID: TimeInterval] = [:]
    @Published private(set) var taskModels: [UUID: DownloadTask] = [:]
    var onDownloadComplete: ((URL) -> Void)?

    override init() {
        super.init()
        for var model in store.loadDownloadTasks() {
            if [.waiting, .downloading, .paused].contains(model.status) {
                model.status = .failed
                model.error = "下载已中断，可重新下载"
            }
            taskModels[model.id] = model
        }
        let configuration = URLSessionConfiguration.default
        configuration.allowsCellularAccess = true
        configuration.timeoutIntervalForRequest = 60
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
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
            taskModels[task.id] = task
            saveHistory()
            completion(task)
            return
        }

        let fileName = url.lastPathComponent
        task.fileName = fileName.isEmpty || fileName == "." || fileName == ".." || fileName.contains("/")
            ? "download"
            : fileName
        let sessionTask = session.downloadTask(with: url)
        taskModels[task.id] = task
        tasks[task.id] = sessionTask
        sessionTask.taskDescription = task.id.uuidString
        saveHistory()
        sessionTask.resume()
        completion(task)
    }

    func pauseDownload(id: UUID) {
        guard taskModels[id]?.status == .downloading else { return }
        tasks[id]?.suspend()
        taskModels[id]?.status = .paused
        saveHistory()
    }

    func resumeDownload(id: UUID) {
        guard taskModels[id]?.status == .paused else { return }
        tasks[id]?.resume()
        taskModels[id]?.status = .downloading
        saveHistory()
    }

    func cancelDownload(id: UUID) {
        tasks[id]?.cancel()
        tasks.removeValue(forKey: id)
        taskModels.removeValue(forKey: id)
        lastProgress.removeValue(forKey: id)
        saveHistory()
    }

    private func saveHistory() {
        store.saveDownloadTasks(Array(taskModels.values))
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
        guard now - (lastProgress[id] ?? 0) >= 0.25, var model = taskModels[id] else { return }
        lastProgress[id] = now
        model.receivedBytes = totalBytesWritten
        model.totalBytes = totalBytesExpectedToWrite
        taskModels[id] = model
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let id = downloadTask.taskDescription.flatMap(UUID.init(uuidString:)) else { return }

        guard var model = taskModels[id] else { return }
        defer {
            tasks.removeValue(forKey: id)
            taskModels[id] = model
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
        taskModels[id]?.status = .failed
        taskModels[id]?.error = error.localizedDescription
        tasks.removeValue(forKey: id)
        lastProgress.removeValue(forKey: id)
        saveHistory()
    }
}
