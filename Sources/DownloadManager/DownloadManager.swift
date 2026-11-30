import Foundation

final class DownloadManager: NSObject {
    static let shared = DownloadManager()

    private var session: URLSession!
    private var tasks: [UUID: URLSessionDownloadTask] = [:]
    private var taskModels: [UUID: DownloadTask] = [:]
    var onDownloadComplete: ((URL) -> Void)?

    override init() {
        super.init()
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
        sessionTask.resume()
        completion(task)
    }

    func pauseDownload(id: UUID) {
        tasks[id]?.suspend()
        taskModels[id]?.status = .paused
    }

    func resumeDownload(id: UUID) {
        tasks[id]?.resume()
        taskModels[id]?.status = .downloading
    }

    func cancelDownload(id: UUID) {
        tasks[id]?.cancel()
        tasks.removeValue(forKey: id)
        taskModels.removeValue(forKey: id)
    }

    func snapshotTasks() -> [DownloadTask] {
        Array(taskModels.values)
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
        guard let id = tasks.first(where: { $0.value == downloadTask })?.key else { return }
        taskModels[id]?.receivedBytes = totalBytesWritten
        taskModels[id]?.totalBytes = totalBytesExpectedToWrite
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let id = tasks.first(where: { $0.value == downloadTask })?.key else { return }

        guard var model = taskModels[id] else { return }
        defer {
            tasks.removeValue(forKey: id)
            taskModels[id] = model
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

        let destination = AppFileManager.shared.fileURL(in: .downloads, name: model.fileName)

        do {
            try AppFileManager.shared.moveItem(from: location, to: destination)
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
        guard let id = tasks.first(where: { $0.value == task })?.key else { return }
        taskModels[id]?.status = .failed
        taskModels[id]?.error = error.localizedDescription
        tasks.removeValue(forKey: id)
    }
}
