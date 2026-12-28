import Foundation
import ZIPFoundation

final class DownloadManager: NSObject {
    static let shared = DownloadManager()

    // 线程约定：`tasks` / `taskModels` 仅在主队列读写（delegateQueue 为 .main，
    // 且 startDownload/pause/resume/cancel 均由 UI 主线程调用）。
    // 注意：didFinishDownloadingTo 的临时文件移动**必须同步**（URLSession 在回调
    // 返回后删除临时文件），同卷 rename 瞬时完成；移动完成后的文件分类/校验
    // （读文件头、可能触发自动重下）放到后台队列执行，完成后回到主队列更新模型。
    // 本文件新增的只读文件头（<4KB）、UserDefaults 持久化均为小 IO，主队列执行即可。
    private var session: URLSession!
    private var tasks: [UUID: URLSessionDownloadTask] = [:]
    let taskModels = DownloadList()
    private let store = UserDefaultsStore()
    /// 任务持久化专用串行队列：JSON 编码整表（暂停任务带数百 KB base64 resumeData）
    /// 旧版在主线程同步执行，每 5 秒进度节流都会重编全部任务，长下载期间主线程
    /// 周期性卡顿。快照在主线程取，编码+写入移到本队列（串行保证写入顺序与调用
    /// 顺序一致，崩溃恢复语义不变；UserDefaults 线程安全）。启动恢复只读一次，
    /// 会话内无"写后立即读"的路径，异步落盘无竞态。
    private let persistQueue = DispatchQueue(label: "ipamanager.download.persist", qos: .utility)

    /// 同一任务自动重试的次数上限：校验失败（HTML 错误页 / 截断）时最多自动重下 1 次，避免死循环。
    /// 重试计数持久化在 DownloadTask.retryCount（跨会话累计，超 24 小时自动重置）。
    /// 旧实现用进程内字典计数——重启即清零，失效链接（返回 HTML 错误页）每个新会话
    /// 都会重新获得一次"整包下载错误页 + 自动重下"的机会，跨会话限制形同虚设。
    private let maxRetryCount = Limits.maxRetryCount

    /// 任务当前生效的重试计数：超过 24 小时未重试则重新计数
    ///（对应 DownloadTask.lastRetryDate "24 小时自动重置" 的设计语义）。
    private func effectiveRetryCount(for task: DownloadTask) -> Int {
        guard task.retryCount > 0 else { return 0 }
        if let last = task.lastRetryDate,
           Date().timeIntervalSince(last) >= 24 * 60 * 60 {
            return 0
        }
        return task.retryCount
    }

    var onDownloadComplete: ((URL) -> Void)?

    /// 总大小已持久化过的任务 id 集合（每个任务仅持久化一次，见 didWriteData）
    private var sizePersistedTasks: Set<UUID> = []
    /// 用户点"暂停"触发了 cancel(byProducingResumeData:) 的任务 id：
    /// didCompleteWithError 收到 NSURLErrorCancelled 时据此按"暂停完成"收尾
    /// （存 resumeData、状态保持 .paused），而不是记成 failed。
    private var pausingTaskIDs: Set<UUID> = []
    /// 暂停收尾窗口内用户点了"继续"的任务 id：cancel(byProducingResumeData:) 已
    /// 发出、didCompleteWithError 尚未到达（同在主队列，仅隔一轮回转）时，tasks[id]
    /// 仍是即将作废的旧任务，此刻 resume() 是 no-op，随后暂停回调把状态定回
    /// .paused——用户的"继续"被静默吞掉（暂停后立刻手滑点继续的常见操作）。
    /// 登记意图后由暂停回调改走重建路径（有断点续传、无断点整包重下）。
    private var resumeRequestedTaskIDs: Set<UUID> = []
    /// 经 resumeData 续传重建的任务 id：didWriteData 首次回调时校验"续传偏移 +
    /// 本次期望字节数"与恢复前持久化的总大小一致，防止服务器端内容变化
    /// （release 重新上传、CDN 换源）把前半旧内容与后半新内容拼成损坏产物。
    private var resumedTaskIDs: Set<UUID> = []
    /// 进度持久化节流：每任务距上次落盘的最小间隔（秒）。进程被杀后恢复的
    /// receivedBytes 足够新，产物认领的 receivedBytes==totalBytes 守卫与续传
    /// 偏移才有意义；又不至于每次进度回调（秒级多次）都全量序列化任务表。
    private var lastProgressPersistDate: [UUID: Date] = [:]

    override init() {
        super.init()
        let configuration = URLSessionConfiguration.default
        configuration.allowsCellularAccess = true
        // GitHub releases 等站点对不带浏览器标识的请求会返回 HTML/错误页或 403，
        // 这就是下载到的"文件损坏"（实际是网页）的根因。补上完整浏览器 UA + 常规请求头。
        configuration.timeoutIntervalForRequest = Timeouts.request
        configuration.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            "Accept-Language": "zh-CN,zh;q=0.9,en;q=0.8"
        ]
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: .main)

        // 启动时恢复上次持久化的下载任务。放到下一 runloop 执行，避免在 init 阶段
        // 做文件存在性检查等 IO（量小，但延迟到主队列更稳）。
        DispatchQueue.main.async { [weak self] in
            self?.restoreSavedTasks()
        }
    }

    /// 无 Referer 版本（保持旧行为）：转发给带 referer 的重载，referer 传 nil，
    /// 供非浏览器入口（外部链接/深链等）调用，不附加 Referer 头。
    func startDownload(urlString: String, completion: @escaping (DownloadTask) -> Void) {
        startDownload(urlString: urlString, referer: nil, completion: completion)
    }

    /// 浏览器入口可携带 Referer，重试和重建任务时复用。
    func startDownload(urlString: String, referer: String?, completion: @escaping (DownloadTask) -> Void) {
        var task = DownloadTask()
        task.url = urlString
        task.referer = referer

        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            task.status = .failed
            task.error = "仅支持 http/https 链接"
            task.fileName = Self.sanitizeFileName(urlString)
            taskModels[task.id] = task
            persistTasks()
            completion(task)
            return
        }
        task.fileName = Self.sanitizeFileName(url.lastPathComponent)
        task.status = .downloading

        let sessionTask = makeDownloadTask(url: url, referer: task.referer)
        // O(1) 回调查找：把任务 id 写入 taskDescription，避免进度回调线性扫描 tasks
        sessionTask.taskDescription = task.id.uuidString
        taskModels[task.id] = task
        tasks[task.id] = sessionTask
        sessionTask.resume()
        persistTasks()
        completion(task)
    }

    private func makeDownloadTask(url: URL, referer: String?) -> URLSessionDownloadTask {
        var request = URLRequest(url: url)
        if let referer, !referer.isEmpty {
            request.setValue(referer, forHTTPHeaderField: "Referer")
        }
        return session.downloadTask(with: request)
    }

    func pauseDownload(id: UUID) {
        guard taskModels[id]?.status == .downloading else { return }
        if let sessionTask = tasks[id] {
            // 产出断点数据：旧实现 suspend() 只停不产 resumeData——进程随后被杀
            // （iOS 随时回收后台 App），重启后"继续"只能整包重下，断点续传对
            // "暂停过夜"的大文件场景实际不存在。cancel(byProducingResumeData:)
            // 让暂停也持有断点；sessionTask 的收尾（存 resumeData、移除 tasks[id]）
            // 统一在 didCompleteWithError 的暂停分支完成。
            pausingTaskIDs.insert(id)
            // resumeData 本身由 didCompleteWithError 的 userInfo 携带，此闭包无需处理
            sessionTask.cancel(byProducingResumeData: { _ in })
            // 立即落状态与列表展示；tasks[id] 保留到 didCompleteWithError 回调——
            // 那里的"当前活跃任务"身份守卫依赖它，提前移除会导致回调被忽略、
            // resumeData 丢失。回调的暂停分支完成收尾（存 resumeData、移除 sessionTask）。
            taskModels[id]?.status = .paused
            persistTasks()
        } else {
            // 无活跃 sessionTask（暂停后重启恢复的任务）：只更新状态
            taskModels[id]?.status = .paused
            persistTasks()
        }
    }

    func resumeDownload(id: UUID) {
        guard taskModels[id]?.status == .paused else { return }
        // 暂停收尾窗口（见 resumeRequestedTaskIDs）：旧任务正在被 cancel 收尾，
        // resume() 是 no-op——登记"继续"意图，由 didCompleteWithError 的暂停分支
        // 重建任务并续传/重下，保证这次"继续"不丢。
        if tasks[id] != nil, pausingTaskIDs.contains(id) {
            resumeRequestedTaskIDs.insert(id)
            return
        }
        // 无活跃 sessionTask（如"暂停后重启"恢复的任务只恢复了模型、未建 sessionTask）：
        // 先按 rebuildTask 重建（有 resumeData 断点续传，否则整包重下），再恢复下载。
        if tasks[id] == nil {
            guard var model = taskModels[id] else { return }
            rebuildTask(&model)
            persistTasks()
            return
        }
        tasks[id]?.resume()
        taskModels[id]?.status = .downloading
        persistTasks()
    }

    func cancelDownload(id: UUID) {
        cancelDownloads(ids: [id])
    }

    /// 多选删除只更新一次列表、写入一次快照。
    func cancelDownloads(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        for id in ids {
            tasks[id]?.cancel()
            tasks.removeValue(forKey: id)
            clearTransientState(for: id)
            if let model = taskModels[id], model.status == .completed, !model.destinationPath.isEmpty {
                try? AppFileManager.shared.deleteItem(at: URL(fileURLWithPath: model.destinationPath))
            }
        }
        taskModels.remove(ids)
        persistTasks()
    }

    /// 任务终态（完成/失败/删除）时清理随任务累积的辅助字典条目：
    /// lastProgressPersistDate / sizePersistedTasks 只在重建整包重下时移除，
    /// 正常完成的任务从不清——长会话多次下载后随任务数无限增长（小泄漏）。
    private func clearTransientState(for id: UUID) {
        lastProgressPersistDate.removeValue(forKey: id)
        sizePersistedTasks.remove(id)
        pausingTaskIDs.remove(id)
        resumeRequestedTaskIDs.remove(id)
        resumedTaskIDs.remove(id)
    }

    /// 更新内存模型并持久化（如自动导入成功后回填 resolvedBundleID）。
    func updateTask(_ task: DownloadTask) {
        guard taskModels[task.id] != nil else { return }
        taskModels[task.id] = task
        persistTasks()
    }

    /// 启动时从 UserDefaults 恢复上次保存的下载任务。
    /// - completed：校验 `destinationPath` 文件是否仍存在；不存在 → 标记 failed「文件已丢失」。
    /// - downloading：重建 sessionTask 续传（有 resumeData 断点续传，否则整包重下）。
    /// - paused：暂停是用户显式意图——只恢复模型展示（status 保持 .paused、不建
    ///   sessionTask），绝不悄悄恢复下载；用户点"继续"时由 resumeDownload 按需重建。
    /// - failed / 其它：原样恢复到 taskModels 展示。
    func restoreSavedTasks() {
        let saved = store.loadDownloadTasks()
        guard !saved.isEmpty else { return }

        taskModels.restore(saved)
        let downloadsFolder = AppFileManager.shared.directoryURL(.downloads)
        // 同名同大小的重复下载，也不能认领已归属其他任务的文件。
        var claimed = Set(saved.filter { $0.status == .completed && !$0.destinationPath.isEmpty }
            .map { URL(fileURLWithPath: $0.destinationPath).lastPathComponent })
        for var task in saved {
            switch task.status {
            case .completed:
                task.restoreCompletedPath(in: downloadsFolder)
                taskModels[task.id] = task
            case .downloading:
                // 上次会话下载可能已完成并落盘，但中断/重试路径把状态残留成 downloading
                // （retryDownload / rebuildTask 都写 .downloading 并持久化）。
                // 若 Downloads 目录已存在该任务的完成产物（同名或唯一化后缀），
                // 直接按「已完成」恢复：不重建下载，否则启动后会整包重新下载，
                // 又触发「下载完成后自动签名并安装」，导致重复签名、已签应用堆重复。
                if let existing = Self.existingCompletedFile(for: task, in: downloadsFolder, excluding: claimed) {
                    claimed.insert(existing.lastPathComponent)
                    var done = task
                    done.status = .completed
                    done.destinationPath = existing.path
                    done.resumeData = nil
                    if let attrs = try? FileManager.default.attributesOfItem(atPath: existing.path),
                       let size = attrs[.size] as? Int64 {
                        done.totalBytes = size
                        done.receivedBytes = size
                    }
                    taskModels[task.id] = done
                    Logger.info("下载任务已有完成产物，按已完成恢复: \(task.fileName)")
                } else {
                    // 无产物：确实未完成，正常重建续传/重下
                    rebuildTask(&task)
                }
            case .paused, .failed, .waiting:
                // restore 已恢复模型，暂停任务在用户点击继续时才重建会话。
                break
            }
        }
        persistTasks()
        Logger.info("恢复下载任务 \(taskModels.items.count) 个")
    }

    /// 在 Downloads 目录查找该任务的已完成产物。
    /// 命中条件：同名文件，或「基础名-8位十六进制.扩展名」（finishDownload 的同名唯一化产物）。
    /// 用于还原被中断/重试残留成 .downloading 但其实已下载完成的任务。
    /// 大小校验：中断前已通过 didWriteData 持久化过总大小时，文件大小必须一致才认领——
    /// 不同任务同名（GitHub release 泛型名极常见）时，旧实现会把别的任务的产物
    /// 错认领为本任务完成态（resumeData 被丢弃、显示的产物内容张冠李戴）。
    static func existingCompletedFile(for task: DownloadTask, in dir: URL, excluding claimed: Set<String>) -> URL? {
        guard !task.fileName.isEmpty,
              let files = try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]
              ) else { return nil }
        let base = (task.fileName as NSString).deletingPathExtension
        let ext = (task.fileName as NSString).pathExtension
        let prefix = base + "-"
        let suffix = "." + ext
        var candidate: URL?
        for file in files {
            let name = file.lastPathComponent
            guard !claimed.contains(name) else { continue }
            if name != task.fileName {
                guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { continue }
                let mid = name.dropFirst(prefix.count).dropLast(suffix.count)
                guard mid.count == 8, mid.allSatisfy({ $0.isHexDigit }) else { continue }
            }
            guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize, size > 0,
                  task.totalBytes <= 0 || Int64(size) == task.totalBytes else { continue }
            // 多个候选无法判定来源，保留断点继续下载。
            guard candidate == nil else { return nil }
            candidate = file
        }
        return candidate
    }

    /// 为恢复的 downloading/paused 任务重建真实 sessionTask：
    /// 有 resumeData 则断点续传，否则从 0 重新下载（登录/Session 过期后旧 resumeData
    /// 可能失效，从 0 重下是兜底）。重建失败（URL 无效等）则降级为 failed。
    private func rebuildTask(_ task: inout DownloadTask) {
        // 重建出来的是全新任务：清掉可能残留的暂停/继续标记——对已被 cancel 的
        // 旧任务再点"暂停"是 no-op 取消（不会产生新回调），过期标记会让新任务
        // 随后的一次失败被误判成"暂停完成"（状态落 .paused 而非 .failed）
        pausingTaskIDs.remove(task.id)
        resumeRequestedTaskIDs.remove(task.id)
        var candidate = task
        guard let url = URL(string: candidate.url),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            candidate.status = .failed
            candidate.error = "无效 URL"
            taskModels[candidate.id] = candidate
            return
        }

        var sessionTask: URLSessionDownloadTask?
        if let resumeData = candidate.resumeData, !resumeData.isEmpty {
            sessionTask = session.downloadTask(withResumeData: resumeData)
            // 标记为续传任务：didWriteData 首次回调校验续传偏移+期望字节数与
            // 原总大小一致（服务器端内容变化防护）
            resumedTaskIDs.insert(candidate.id)
        }
        if sessionTask == nil {
            sessionTask = makeDownloadTask(url: url, referer: candidate.referer)
            candidate.receivedBytes = 0
            candidate.totalBytes = 0
            resumedTaskIDs.remove(candidate.id)
            // 整包重下允许新 totalBytes 重新落盘（旧值作废）
            sizePersistedTasks.remove(candidate.id)
        }
        sessionTask?.taskDescription = candidate.id.uuidString
        candidate.status = .downloading
        candidate.error = nil
        taskModels[candidate.id] = candidate
        tasks[candidate.id] = sessionTask
        sessionTask?.resume()
        Logger.info("已重建下载任务: \(candidate.fileName)")
    }

    // MARK: - 收尾 / 校验 / 重试

    /// 下载完成的收尾：移动到持久位置 → 校验内容真实性 → 更新模型并持久化。
    /// 校验失败且属于"网络类"问题（HTML 错误页 / 截断损坏）时自动重试一次。
    ///
    /// 关键时序约束：URLSession 的 didFinishDownloadingTo 给出的临时文件
    /// （CFNetworkDownload_xxx.tmp）只在回调执行期间有效，**回调返回后系统立即删除**。
    /// 因此 moveItem 必须在回调内同步完成（临时目录与 Documents 同在 App 容器卷内，
    /// moveItem 是同卷 rename，瞬时完成，不会卡主线程）；文件安全落盘后的
    /// 分类/校验/模型更新再放后台队列执行。
    private func finishDownload(id: UUID, model: DownloadTask, location: URL) {
        var updated = model
        // 同名冲突唯一化：多个任务（重复下载/不同来源同名文件）先后完成时，
        // 若目标已存在且非本次任务自己，追加 UUID 后缀，避免后写覆盖先写、
        // 以及前一个任务的 destinationPath 指向被替换文件导致自动导入错乱。
        let baseName = Self.sanitizeFileName(updated.fileName.isEmpty ? "download" : updated.fileName)
        var destination = AppFileManager.shared.directoryURL(.downloads)
            .appendingPathComponent(baseName)
        if FileManager.default.fileExists(atPath: destination.path) {
            let base = destination.deletingPathExtension().lastPathComponent
            let ext = destination.pathExtension
            destination = AppFileManager.shared.directoryURL(.downloads)
                .appendingPathComponent("\(base)-\(UUID().uuidString.prefix(8)).\(ext)")
        }

        // 同步移动（URLSession 临时文件生命周期约束，见上方注释）
        do {
            try AppFileManager.shared.moveItem(from: location, to: destination)
            updated.destinationPath = destination.path
        } catch {
            updated.status = .failed
            updated.error = error.localizedDescription
            Logger.error("下载文件移动失败: \(error.localizedDescription)")
            tasks.removeValue(forKey: id)
            clearTransientState(for: id)
            taskModels[id] = updated
            persistTasks()
            return
        }

        let file = destination
        let snapshot = updated
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let result = Self.validatedDownload(snapshot, at: file)
            if result.status == .failed {
                Logger.error("下载校验失败: \(result.error ?? "")")
                try? AppFileManager.shared.deleteItem(at: file)
            }
            DispatchQueue.main.async {
                // 竞态守卫：用户在后台校验期间取消/删除了任务（taskModels[id] 已移除），
                // 不得把任务"复活"回列表，更不能触发自动导入/自动重试。
                guard self.taskModels[id] != nil else {
                    // 文件已同步移入 Downloads（同卷 rename 已完成），但任务已删除：
                    // 目标文件不再被任何记录引用，清理掉避免堆积。
                    if result.status == .completed {
                        try? AppFileManager.shared.deleteItem(at: file)
                    }
                    return
                }
                self.tasks.removeValue(forKey: id)
                self.clearTransientState(for: id)
                self.taskModels[id] = result
                self.persistTasks()

                if result.status == .completed {
                    self.onDownloadComplete?(file)
                } else if self.effectiveRetryCount(for: result) < self.maxRetryCount {
                    Logger.warning("下载内容校验失败，自动重试一次: \(result.fileName)")
                    self.retryDownload(id: id, model: result)
                }
            }
        }
    }

    /// 用同一个 URL 重新下载：复用同一个任务 id、保留模型（更新状态为下载中），
    /// 移除旧 task、创建新的 sessionTask 并重新关联到同一 id。
    private func retryDownload(id: UUID, model: DownloadTask) {
        // 全新任务：清掉可能残留的暂停/继续标记（过期标记会把新任务的一次失败
        // 误判成"暂停完成"，见 rebuildTask 同源说明）
        pausingTaskIDs.remove(id)
        resumeRequestedTaskIDs.remove(id)
        guard let url = URL(string: model.url) else {
            var failed = model
            failed.status = .failed
            failed.error = "无效 URL"
            taskModels[id] = failed
            tasks.removeValue(forKey: id)
            persistTasks()
            return
        }

        var retrying = model
        // 重试计数持久化在 DownloadTask.retryCount（跨会话累计，超 24 小时自动重置）
        retrying.retryCount = effectiveRetryCount(for: model) + 1
        retrying.lastRetryDate = Date()
        retrying.status = .downloading
        retrying.error = nil
        retrying.receivedBytes = 0
        retrying.totalBytes = 0
        // 重试总是从 0 整包重下：旧 resumeData 已被上一次下载消费或已失效，
        // 保留只会让后续恢复路径误用（重建任务必失败）；同时允许新 totalBytes
        // 重新落盘（服务器可能换了内容，体积与上次不同）。
        retrying.resumeData = nil
        sizePersistedTasks.remove(id)

        let sessionTask = makeDownloadTask(url: url, referer: retrying.referer)
        sessionTask.taskDescription = id.uuidString
        taskModels[id] = retrying
        tasks[id] = sessionTask
        sessionTask.resume()
        persistTasks()
    }

    /// 校验磁盘上的实际内容。没有 Content-Length 的任务也按实际字节数补齐进度。
    static func validatedDownload(_ task: DownloadTask, at url: URL) -> DownloadTask {
        var result = task
        result.resumeData = nil
        let size = AppFileManager.shared.fileSize(at: url)
        func failure(_ message: String) -> DownloadTask {
            result.status = .failed
            result.destinationPath = ""
            result.error = message
            return result
        }
        guard size > 0, let handle = try? FileHandle(forReadingFrom: url) else {
            return failure("下载文件为空或无法读取")
        }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: Limits.downloadProbeLength), !data.isEmpty else {
            return failure("无法读取下载文件")
        }
        if data.starts(with: [0x50, 0x4B, 0x03, 0x04]) || data.starts(with: [0x50, 0x4B, 0x05, 0x06]) {
            // 有 ZIP 文件头、没有可读的中央目录时，不能作为普通文件触发自动导入。
            guard (try? Archive(url: url, accessMode: .read, pathEncoding: nil)) != nil else {
                return failure("压缩包不完整或已损坏，请重新下载")
            }
        } else {
            let text = String(decoding: data, as: UTF8.self).lowercased()
            if ["<!doctype", "<html", "<head", "<body"].contains(where: { text.contains($0) }) {
                return failure("下载到的是网页而非文件（可能链接失效或被拦截），请检查链接后重试")
            }
        }
        guard size >= task.totalBytes else { return failure("下载不完整，文件可能损坏") }
        result.status = .completed
        result.error = nil
        result.totalBytes = size
        result.receivedBytes = size
        return result
    }

    /// 文件名净化：百分号解码、剔除控制字符、拒绝路径穿越与非法字符。
    /// 未净化直接用 URL.lastPathComponent 拼路径时，%20 会落进文件名、
    /// "../.." 会让 appendingPathComponent 上跳一阶（路径穿越写出下载目录）。
    static func sanitizeFileName(_ raw: String) -> String {
        var name = raw.removingPercentEncoding ?? raw
        // 剔除控制字符
        name = name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
            .map { String($0) }.joined()
        // 路径穿越/分隔符防御：显式拒绝含路径分隔符或 ".." 组件的名字，
        // 不依赖 appendingPathComponent 的行为（不同系统版本对内嵌 ".." 解析不同）。
        if name.contains("\\") || name.contains("/")
            || name == "." || name == ".." || name.isEmpty {
            name = "download"
        }
        // 尾部点/斜杠清理（iOS 文件名规则）
        while name.hasSuffix(".") || name.hasSuffix("/") {
            name.removeLast()
            if name.isEmpty { name = "download"; break }
        }
        return name
    }

    private func persistTasks() {
        // 主线程仅做快照（taskModels 线程约定见类头）；编码与写入异步落盘，
        // 详见 persistQueue 注释。
        let snapshot = taskModels.items.map(\.task)
        persistQueue.async { [store] in
            store.saveDownloadTasks(snapshot)
        }
    }
}

extension DownloadManager: URLSessionDownloadDelegate {
    /// O(1) 回调查找：任务创建时已写 sessionTask.taskDescription = id.uuidString
    private func taskID(for sessionTask: URLSessionTask) -> UUID? {
        guard let desc = sessionTask.taskDescription, let id = UUID(uuidString: desc) else { return nil }
        return id
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let id = taskID(for: downloadTask), tasks[id] === downloadTask else { return }

        // 续传一致性校验（仅续传任务的首次进度回调执行）：URLSession 只发
        // Range: bytes=N-，不校验服务器内容是否变化——release 重新上传 / CDN
        // 换源时会把"前半旧内容 + 后半新内容"拼成损坏产物（zip 场景导入时报
        // "已损坏"，其它格式静默落盘）。偏移 + 本次期望字节数 ≠ 恢复前持久化的
        // 总大小 → 断点作废，取消后整包重下。
        //
        // 兼容 URLSession 续传的两种上报语义（不同系统版本/响应形态下
        // totalBytesExpectedToWrite 的含义不一致，旧实现只认前者）：
        // - 剩余量语义：expected = 剩余字节，未换内容 ⇒ offset + expected == total；
        // - 全量语义：expected = 全文件大小且 totalBytesWritten 自续传偏移起累计，
        //   未换内容 ⇒ expected == total 且首个回调的 written ≥ offset。
        // 两种语义都不满足 ⇒ 服务器内容确实变了（总大小对不上 / 全量语义下
        // written 落后于断点偏移，服务器忽略了 Range 从 0 重发）⇒ 整包重下。
        // 旧实现在全量语义下每次续传都误判重下（断点续传形同虚设）；新判定在
        // 两种语义下都只拦截真正的换源/重传，绝不误伤正常续传。
        if resumedTaskIDs.remove(id) != nil,
           let model = taskModels[id],
           model.totalBytes > 0, totalBytesExpectedToWrite > 0,
           model.receivedBytes > 0 {
            let remainingSemantics = model.totalBytes - model.receivedBytes == totalBytesExpectedToWrite
            let fullTotalSemantics = totalBytesExpectedToWrite == model.totalBytes
                && totalBytesWritten >= model.receivedBytes
            if !(remainingSemantics || fullTotalSemantics) {
                Logger.warning("续传内容与原文件不一致（偏移 \(model.receivedBytes) + 期望 \(totalBytesExpectedToWrite) ≠ 原总大小 \(model.totalBytes)），放弃断点整包重下: \(model.fileName)")
                // 与 retryDownload 同一套重下序列（旧版此处内联一份逐字段相同的
                // 拷贝，两处脆弱的崩溃恢复语义会各自漂移）：先取消移除旧任务，
                // 旧任务残留回调由 didCompleteWithError 的身份守卫忽略。
                tasks[id]?.cancel()
                tasks.removeValue(forKey: id)
                retryDownload(id: id, model: model)
                return
            }
        }

        taskModels.updateProgress(id: id, received: totalBytesWritten, total: totalBytesExpectedToWrite)
        // 总大小首次已知（>0；未知 Content-Length 为 -1）时持久化一次：崩溃恢复的
        // "产物认领"大小校验依赖持久化的 totalBytes——进度本身由内存模型承载
        // （行级通知），但 didWriteData 从不落盘的话，恢复出来的任务
        // totalBytes 恒为 0，校验在最需要它的崩溃恢复场景形同虚设。
        // 之后按每任务 5 秒节流周期性落盘 receivedBytes：进程被杀后恢复的偏移
        // 才足够新（产物认领的 receivedBytes==totalBytes 守卫、续传偏移都依赖它）。
        if totalBytesExpectedToWrite > 0 {
            if !sizePersistedTasks.contains(id) {
                sizePersistedTasks.insert(id)
                lastProgressPersistDate[id] = Date()
                persistTasks()
            } else {
                let now = Date()
                if (lastProgressPersistDate[id].map { now.timeIntervalSince($0) >= 5 }) ?? true {
                    lastProgressPersistDate[id] = now
                    persistTasks()
                }
            }
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let id = taskID(for: downloadTask), tasks[id] === downloadTask else { return }
        // 幽灵任务守卫（与 didCompleteWithError 的守卫对称）：任务已被主动删除时
        // 忽略回调，避免用占位模型（fileName 为空）把临时文件移动成 Downloads/download
        // 垃圾文件（临时文件由 URLSession 回收）。
        guard let model = taskModels[id] else { return }
        // URLSession 也会把 4xx/5xx 的响应体作为临时文件交给这里。
        if let http = downloadTask.response as? HTTPURLResponse,
           !(200..<300).contains(http.statusCode) || [204, 205].contains(http.statusCode) {
            tasks.removeValue(forKey: id)
            clearTransientState(for: id)
            if (http.statusCode == 416 && model.resumeData != nil || (500...599).contains(http.statusCode)),
               effectiveRetryCount(for: model) < maxRetryCount {
                retryDownload(id: id, model: model)
                return
            }
            var failed = model
            failed.status = .failed
            failed.destinationPath = ""
            failed.resumeData = nil
            failed.error = "服务器未返回文件（HTTP \(http.statusCode)）"
            Logger.error("下载失败（HTTP \(http.statusCode)）")
            taskModels[id] = failed
            persistTasks()
            return
        }
        finishDownload(id: id, model: model, location: location)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error = error else { return }
        guard let id = taskID(for: task) else { return }

        // 守卫：任务已被主动取消/删除时（cancelDownload 已移除模型），
        // 忽略该回调——否则会以「新 UUID 的占位模型」写回旧 id 键，
        // 产生列表里永久删不掉的"未知文件/失败"幽灵任务（重启前无法消除）。
        // NSURLErrorCancelled 是 cancel() 的必然回调，模型不存在时直接丢弃。
        guard taskModels[id] != nil else { return }

        // 关键修复：检查 task 身份。retryDownload 会重建 sessionTask
        // 并替换 tasks[id]。如果到达的 task 对象不是当前活跃的 tasks[id]，
        // 说明这是旧任务的残留回调，必须直接忽略以防止旧回调覆盖新重试状态。
        guard tasks[id] === (task as? URLSessionDownloadTask) else {
            Logger.debug("忽略旧任务 didCompleteWithError 回调: id=\(id)")
            return
        }

        let nsError = error as NSError
        var updated = taskModels[id] ?? DownloadTask()
        if let resumeData = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
            updated.resumeData = resumeData
        }

        // 用户"暂停"触发的 cancel(byProducingResumeData:)：按暂停完成收尾，
        // 状态保持 .paused、存好断点、移除 sessionTask——绝不能记成 failed。
        if pausingTaskIDs.remove(id) != nil {
            if (updated.resumeData ?? Data()).isEmpty {
                // 没产出断点（如刚起步就暂停）：清掉，恢复时按整包重下
                updated.resumeData = nil
            }
            // 暂停收尾窗口内用户已点"继续"（resumeDownload 登记）：不落 .paused，
            // 直接按断点重建任务续传（无断点则整包重下），保住用户的"继续"操作
            if resumeRequestedTaskIDs.remove(id) != nil {
                tasks.removeValue(forKey: id)
                rebuildTask(&updated)
                persistTasks()
                return
            }
            updated.status = .paused
            updated.error = nil
            taskModels[id] = updated
            tasks.removeValue(forKey: id)
            persistTasks()
            return
        }

        // 断点续传失败整包兜底：续传最常见的失败是服务器不支持 Range / 会话失效 /
        // resumeData 损坏，此时旧 resumeData 已"毒化"，恢复时必然再次失败。
        // 未超重试上限时清空 resumeData 并整包重下（复用 retryDownload，计数持久化
        // 在 DownloadTask.retryCount），防止死循环；超限则按普通失败收尾。
        // 注意：NSURLErrorCannotConnectToHost(-3004) / NSURLErrorTimedOut(-1001) /
        // NSURLErrorNetworkConnectionLost(-1005) 等都是网络瞬态错误，**不代表**
        // resumeData 无效——直接重试 URLSession 即可，盲目整包重下会浪费时间/流量。
        let resumeRelatedCodes: [Int] = [
            NSURLErrorCannotWriteToFile,      // -3000  文件系统异常，resumeData 可疑
            NSURLErrorDataNotAllowed,         // -1020  策略禁止读取数据
            NSURLErrorFileDoesNotExist        // -1100  resumeData 引用的 tmp 断点文件已被系统清理
        ]
        if let resumeData = updated.resumeData, !resumeData.isEmpty,
           resumeRelatedCodes.contains(nsError.code),
           effectiveRetryCount(for: updated) < maxRetryCount {
            updated.resumeData = nil
            Logger.warning("断点续传失败(\(nsError.code))，整包重新下载: \(updated.fileName)")
            taskModels[id] = updated
            tasks.removeValue(forKey: id)
            retryDownload(id: id, model: updated)
            return
        }

        // 文件类失败的 resumeData 已毒化（tmp 断点文件丢失/不可读），即便重试上限
        // 已到也要清除：否则用户每次点"继续"都重建同一个必失败的任务，永远轮不到
        // 整包重下的兜底。
        if updated.resumeData != nil,
           resumeRelatedCodes.contains(nsError.code) {
            updated.resumeData = nil
        }

        updated.status = .failed
        updated.error = error.localizedDescription
        Logger.error("下载失败: \(error.localizedDescription)")
        tasks.removeValue(forKey: id)
        clearTransientState(for: id)
        taskModels[id] = updated
        persistTasks()
    }
}
