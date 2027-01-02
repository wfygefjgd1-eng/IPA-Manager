import Foundation
import ZIPFoundation

protocol IPAParsing {
    func parse(fileURL: URL) throws -> ParsedPackage
    func parseAppInfo(fileURL: URL) throws -> AppInfo
}

struct ParsedPackage {
    let appURL: URL
    let infoPlistURL: URL
    let rootURL: URL
}

final class IPAParser {
    private let fileManager = FileManager.default
    private let zipManager = ZipManager.shared
    private let infoParser = InfoPlistParser()

    func parse(fileURL: URL, progress: ((Double) -> Void)? = nil) throws -> ParsedPackage {
        let ext = fileURL.pathExtension.lowercased()
        guard ext == "ipa" || ext == "zip" else {
            throw AppError.operationFailed("不支持的格式: \(ext)")
        }
        guard fileManager.fileExists(atPath: fileURL.path) else {
            throw AppError.fileNotFound(fileURL.path)
        }

        let extractDir = extractedDirectory(for: fileURL)
        do {
            if let progress = progress {
                try zipManager.unzipWithProgress(archiveURL: fileURL, destinationURL: extractDir, progress: progress)
            } else {
                try zipManager.unzip(archiveURL: fileURL, destinationURL: extractDir)
            }
        } catch let error as ZipManager.ZipError {
            // ZipError 的 errorDescription 已经是面向用户的中文
            // （“不是有效的 ZIP / 下载到的是网页 / 已损坏或下载不完整”），直接透传保留全部细节。
            throw error
        } catch {
            // 其它解压失败（如临时目录创建失败）：把底层原因拼进中文错误，便于定位解压哪一步出错。
            throw AppError.operationFailed("解压失败：\(error.localizedDescription)")
        }

        // 解析段自清：解压根目录（数百 MB~数 GB）只对成功路径有意义，抛错路径
        // 若留在原地只能等冷启动孤儿清扫——会话内反复导入坏 zip（坏包/多 IPA/
        // 非 .app 结构）时磁盘占用线性堆积。成功路径绝不能清（调用方还要读取
        // rootURL 里的 .app 与图标）。
        do {
            // 优先级不变：zip 里同时存在 .app 时仍按标准应用包解析
            if let appURL = findAppBundle(in: extractDir) {
                return try makePackage(appURL: appURL, extractDir: extractDir)
            }

            // zip 内嵌 .ipa（GitHub release 常见格式：zip 包着 ipa + 校验 txt）：
            // 没有 .app 时在解压目录里找独立的 .ipa，把其中的 .app 提取到当前解压目录再解析。
            // 多个内嵌 .ipa：绝不静默取第一个（与下载/分享链路 classifyArchivedContent 的
            // 多 IPA 保护口径一致——旧实现文件选择器导入多 IPA zip 时会随机装错应用），
            // 抛错列出全部候选，交上层明确告知用户。
            if ext == "zip" {
                let embeddedIPAs = findEmbeddedIPAs(in: extractDir)
                if embeddedIPAs.count > 1 {
                    let names = embeddedIPAs.map { $0.lastPathComponent }.joined(separator: "、")
                    throw AppError.operationFailed(
                        "该 ZIP 内发现 \(embeddedIPAs.count) 个 IPA 文件：\(names)。为避免装错应用，不会随机选择——请解压后在文件 App 中分享要安装的那个 IPA。"
                    )
                }
                if let ipaURL = embeddedIPAs.first,
                   let appURL = try extractAppFromEmbeddedIPA(ipaURL, into: extractDir) {
                    return try makePackage(appURL: appURL, extractDir: extractDir)
                }
            }

            // 解压成功但既找不到 .app 也找不到 .ipa：列出压缩包顶层实际内容，
            // 让用户/我们一眼看出这是源码包、证书包、空包还是结构异常的 ZIP。
            throw AppError.operationFailed(noAppBundleMessage(for: extractDir))
        } catch {
            try? fileManager.removeItem(at: extractDir)
            throw error
        }
    }

    /// 从 zip 内嵌的 .ipa 中提取 .app，移入当前解压目录：
    /// - 内嵌 .ipa 解压到独立命名（UUID）的临时目录，避免与当前 extractDir 重名冲突
    ///   （典型场景是 zip 与内嵌 ipa 同名：如 "EPICKLE-VR.6.19-IOS.zip" 内含
    ///   "EPICKLE-VR.6.19-IOS.ipa"，若复用同名目录会互相覆盖）；
    /// - 找到 .app 后移动到 extractDir：返回的 ParsedPackage 必须指向持久位置，
    ///   与普通解析的生命周期一致（调用方在 parse 返回后仍会立即读取 appURL）；
    /// - defer 清理临时目录，只保留移出的 .app。
    /// 返回 nil 表示内嵌 .ipa 不是有效的 IPA 结构（解压后无 .app），由调用方回落错误处理。
    private func extractAppFromEmbeddedIPA(_ ipaURL: URL, into extractDir: URL) throws -> URL? {
        let tempDir = AppFileManager.shared.directoryURL(.extracted)
            .appendingPathComponent("IPA-Embedded-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: tempDir) }

        do {
            try zipManager.unzip(archiveURL: ipaURL, destinationURL: tempDir)
        } catch {
            // 外层 zip 正常，但内嵌的 .ipa 本身损坏/截断（如 release 未上传完整）：
            // 单独给出“内嵌 .ipa”提示，避免误报为外层 zip 损坏。
            throw AppError.operationFailed(
                "压缩包内嵌的 .ipa 无法解压（\(ipaURL.lastPathComponent)）：\(error.localizedDescription)"
            )
        }

        guard let innerApp = findAppBundle(in: tempDir) else { return nil }

        let movedAppURL = extractDir.appendingPathComponent(innerApp.lastPathComponent)
        if fileManager.fileExists(atPath: movedAppURL.path) {
            try? fileManager.removeItem(at: movedAppURL)
        }
        try fileManager.moveItem(at: innerApp, to: movedAppURL)
        return movedAppURL
    }

    /// 在解压目录中查找全部独立的 .ipa 文件（顶层或任意子目录，排除 .app 内部的），
    /// 用于 zip 内嵌 .ipa 的解析。单个时调用方直接解析；多个时调用方必须拒绝
    /// 随机选择并明确告知用户（与 AppState.classifyArchivedContent 口径一致）。
    private func findEmbeddedIPAs(in rootURL: URL) -> [URL] {
        guard let enumerator = fileManager.enumerator(at: rootURL, includingPropertiesForKeys: nil) else {
            return []
        }
        var result: [URL] = []
        while let element = enumerator.nextObject() as? URL {
            guard element.pathExtension.lowercased() == "ipa",
                  !isInsideAppBundle(element) else { continue }
            let isDirectory = (try? element.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            guard !isDirectory else { continue }
            result.append(element)
        }
        return result
    }

    private func isInsideAppBundle(_ url: URL) -> Bool {
        // 小写比较：与 findEmbeddedIPAs / AppState.classifyArchivedContent 一致，
        // 兼容 Payload/MyApp.APP 大写扩展名
        url.pathComponents.contains { $0.lowercased().hasSuffix(".app") }
    }

    /// 校验 .app 内 Info.plist 存在并构造 ParsedPackage（普通 .app 与内嵌 .ipa 解析共用统一出口）。
    private func makePackage(appURL: URL, extractDir: URL) throws -> ParsedPackage {
        let infoPlistURL = appURL.appendingPathComponent("Info.plist")
        guard fileManager.fileExists(atPath: infoPlistURL.path) else {
            throw AppError.operationFailed("未找到 Info.plist: \(appURL.lastPathComponent)")
        }
        return ParsedPackage(appURL: appURL, infoPlistURL: infoPlistURL, rootURL: extractDir)
    }

    /// 生成“未找到 .app”的详细中文原因：列出解压目录顶层的实际内容（最多 5 个 +
    /// 总数），帮助区分压缩包是源码包、证书包、空包还是结构异常的 ZIP。
    private func noAppBundleMessage(for extractDir: URL) -> String {
        var message = "未找到 .app 应用包"
        guard let items = try? fileManager.contentsOfDirectory(
            at: extractDir,
            includingPropertiesForKeys: nil
        ) else {
            // 解压目录不存在或不可读 → 视为空
            return message + "。解压目录为空或无法读取"
        }
        if items.isEmpty {
            return message + "。解压目录为空（压缩包内没有任何内容）"
        }
        let names = items.map { $0.lastPathComponent }
        let shown = names.prefix(5).joined(separator: "、")
        if names.count > 5 {
            message += "。压缩包内包含：\(shown) 等 \(names.count) 个条目"
        } else {
            message += "。压缩包内包含：\(shown)"
        }
        return message
    }

    /// 与 parseAppInfoWithRoot 相同，但解压根目录（Extracted/<base>-<uuid>，可达
    /// 数百 MB~数 GB）在本函数内用后即清：调用方（安装元数据、bundleID 比对等）
    /// 只读 info、不持有目录，留着只能等下次冷启动且 mtime 超 10 分钟的孤儿清扫，
    /// 会话内每次调用泄漏一个目录、磁盘线性堆积。清理不能下沉到 parse /
    /// parseAppInfoWithRoot——convertToIPAIfNeeded 仍要移动其中的 .app，
    /// parseAppInfoWithRoot 须把 rootURL 交给调用方决定清理时机（图标持久化后才删）。
    func parseAppInfo(fileURL: URL, progress: ((Double) -> Void)? = nil) throws -> AppInfo {
        let (info, rootURL) = try parseAppInfoWithRoot(fileURL: fileURL, progress: progress)
        // info（含图标，已持久化到 Extracted/Icons/）到手即清，与 parseAppInfoWithRoot
        // 调用方（AppState 导入路径）的既有清理行为一致。
        try? fileManager.removeItem(at: rootURL)
        return info
    }

    /// 与 parseAppInfo 相同，但额外返回本次解析的解压根目录（Extracted/<base>-<uuid>）。
    /// 调用方在图标持久化到稳定位置（Extracted/Icons/）后应立即清理该目录——
    /// 完整解压副本可达数百 MB~数 GB，旧实现要留到下次冷启动孤儿清扫才释放，
    /// 一次会话连续解析多个包时磁盘占用线性堆积。
    func parseAppInfoWithRoot(fileURL: URL, progress: ((Double) -> Void)? = nil) throws -> (info: AppInfo, rootURL: URL) {
        let package = try parse(fileURL: fileURL, progress: progress)
        let plist: [String: Any]
        do {
            plist = try infoParser.dictionary(at: package.infoPlistURL)
        } catch {
            try? fileManager.removeItem(at: package.rootURL)
            throw error
        }
        var info = infoParser.appInfo(from: plist)
        info.path = package.appURL.path
        info.size = AppFileManager.shared.fileSize(at: fileURL)
        info.iconPath = infoParser.extractIcon(from: plist, appURL: package.appURL)
        return (info, package.rootURL)
    }

    /// 顶层应用 Info.plist 的路径优先级：0 = Payload/*.app，1 = Archive/Products/Applications/*.app，2 = *.app。
    /// 嵌套应用（如 Payload/Main.app/PlugIns/Embedded.app）不命中任何一级，返回 nil。
    private static func mainPlistRank(for path: String) -> Int? {
        guard path.hasSuffix("/Info.plist"), !path.hasPrefix("/") else { return nil }
        let parts = path.components(separatedBy: "/")
        guard parts.count >= 2, parts[parts.count - 2].lowercased().hasSuffix(".app") else { return nil }
        let parent = parts.dropLast(2).joined(separator: "/")
        return ["Payload", "Archive/Products/Applications", ""].firstIndex(of: parent)
    }

    /// 优先级与 findAppBundle 一致。只接受顶层应用，不把嵌套应用当成主程序。
    func mainPlist(in archive: Archive) throws -> (entry: Entry, plist: [String: Any]) {
        var best: (entry: Entry, rank: Int)?
        for entry in archive where entry.type == .file {
            guard let rank = Self.mainPlistRank(for: entry.path),
                  rank < (best?.rank ?? Int.max) else { continue }
            best = (entry, rank)
            if rank == 0 { break }
        }
        guard let entry = best?.entry else { throw AppError.operationFailed("未找到应用的 Info.plist") }
        return (entry, try Self.readPlist(entry, in: archive))
    }

    /// 主应用和扩展的元数据都在内存中限量读取，校验通过后才交给解析器。
    static func readMetadata(_ entry: Entry, in archive: Archive) throws -> Data {
        let limit = 16 * 1024 * 1024
        guard entry.type == .file, entry.uncompressedSize <= UInt64(limit) else {
            throw AppError.operationFailed("应用元数据格式不正确或过大")
        }
        var data = Data()
        let checksum = try archive.extract(entry) { chunk in
            guard chunk.count <= limit - data.count else {
                throw AppError.operationFailed("应用元数据过大")
            }
            data.append(chunk)
        }
        guard checksum == entry.checksum, UInt64(data.count) == entry.uncompressedSize else {
            throw AppError.operationFailed("应用元数据校验失败")
        }
        return data
    }

    static func readPlist(_ entry: Entry, in archive: Archive) throws -> [String: Any] {
        let data = try readMetadata(entry, in: archive)
        guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { throw AppError.operationFailed("Info.plist 校验失败") }
        return plist
    }

    /// 安装和同名判断只读元数据，不为图标遍历所有文件。
    func lightweightAppInfo(from ipaURL: URL) -> (bundleID: String, version: String, name: String)? {
        guard let archive = try? Archive(url: ipaURL, accessMode: .read, pathEncoding: nil),
              let dict = try? mainPlist(in: archive).plist else { return nil }
        return (
            bundleID: dict["CFBundleIdentifier"] as? String ?? "",
            version: (dict["CFBundleShortVersionString"] as? String) ?? (dict["CFBundleVersion"] as? String) ?? "",
            name: (dict["CFBundleDisplayName"] as? String) ?? (dict["CFBundleName"] as? String) ?? ""
        )
    }

    /// 只解出选中的图标，在同一次中央目录安全校验中顺带定位主 Info.plist，
    /// 随后单趟扫描匹配图标候选与兜底图标（大包免去按候选数重复遍历中央目录）。
    /// 调用方负责在持久化图标后清理 workDir。特殊归档仍可回退整包解析。
    func lightweightParsedAppInfo(from ipaURL: URL, fileSize: Int64? = nil) -> (info: AppInfo, workDir: URL)? {
        var bestPlist: (entry: Entry, rank: Int)?
        guard let archive = try? zipManager.validatedArchive(at: ipaURL, collect: { entry in
            guard entry.type == .file,
                  let rank = Self.mainPlistRank(for: entry.path),
                  rank < (bestPlist?.rank ?? Int.max) else { return }
            bestPlist = (entry, rank)
        }),
        let plistEntry = bestPlist?.entry,
        let plist = try? Self.readPlist(plistEntry, in: archive) else { return nil }
        var info = infoParser.appInfo(from: plist)
        info.path = ipaURL.path
        info.size = fileSize ?? AppFileManager.shared.fileSize(at: ipaURL)
        let appDir = String(plistEntry.path.dropLast("/Info.plist".count))
        let workDir = fileManager.temporaryDirectory.appendingPathComponent("lwi-\(UUID().uuidString)", isDirectory: true)
        if let entry = Self.lightweightIconEntry(in: archive, appDir: appDir, plist: plist) {
            let ext = (entry.path as NSString).pathExtension.lowercased()
            let iconURL = workDir.appendingPathComponent("icon.\(ext)")
            do {
                try fileManager.createDirectory(at: workDir, withIntermediateDirectories: true)
                let checksum = try archive.extract(entry, to: iconURL)
                guard checksum == entry.checksum else { throw Archive.ArchiveError.invalidCRC32 }
                info.iconPath = iconURL.path
            } catch {
                try? fileManager.removeItem(at: workDir)
            }
        }
        return (info, workDir)
    }

    /// 中央目录图标条目单趟匹配（与 InfoPlistParser.searchIcon / fallbackIcon 同口径）：
    /// 单次遍历收集 .app 根目录位图并同步计算启发式兜底最佳条目，再对根目录位图集合
    /// 按候选前缀匹配（高分屏降序、同档名长者优先），避免对上万条目的大包按候选数重复扫盘。
    private static func lightweightIconEntry(in archive: Archive, appDir: String, plist: [String: Any]) -> Entry? {
        let allowed = Set(["png", "jpg", "jpeg"])
        let prefix = appDir + "/"
        var rootBitmaps: [(entry: Entry, lowerFileName: String)] = []
        var bestFallbackScore = -1
        var bestFallbackEntry: Entry?

        for entry in archive {
            guard entry.type == .file, entry.path.hasPrefix(prefix) else { continue }
            let relative = String(entry.path.dropFirst(prefix.count))
            let ext = (relative as NSString).pathExtension.lowercased()
            guard allowed.contains(ext) else { continue }
            if !relative.contains("/") {
                rootBitmaps.append((entry, relative.lowercased()))
            }
            let lowerRelative = relative.lowercased()
            if lowerRelative.contains("icon") {
                var score = 0
                if lowerRelative.hasPrefix("appicon") || lowerRelative.hasPrefix("icon") { score += 100 }
                score += 10
                score += InfoPlistParser.scaleRank(lowerRelative) * 10
                let depth = relative.components(separatedBy: "/").count - 1
                score += max(0, 10 - depth)
                let size = Int(min(entry.uncompressedSize, UInt64(Int.max)))
                score += size > 0 ? min(size / 10_000, 100) : 0
                if score > bestFallbackScore {
                    bestFallbackScore = score
                    bestFallbackEntry = entry
                }
            }
        }

        for candidate in InfoPlistParser.iconCandidates(from: plist) {
            let base = candidate
                .replacingOccurrences(of: ".png", with: "")
                .replacingOccurrences(of: ".jpg", with: "")
                .replacingOccurrences(of: ".jpeg", with: "")
                .lowercased()
            guard !base.isEmpty else { continue }
            var best: Entry?
            var bestRank = 0
            var bestNameLength = 0
            for item in rootBitmaps where item.lowerFileName.hasPrefix(base) {
                let rank = InfoPlistParser.scaleRank(item.lowerFileName)
                if best == nil || rank > bestRank || (rank == bestRank && item.lowerFileName.count > bestNameLength) {
                    best = item.entry
                    bestRank = rank
                    bestNameLength = item.lowerFileName.count
                }
            }
            if let best { return best }
        }

        return bestFallbackEntry
    }

    func convertToIPAIfNeeded(fileURL: URL, progress: ((Double) -> Void)? = nil) throws -> URL {
        let ext = fileURL.pathExtension.lowercased()
        if ext == "ipa" { return fileURL }

        // 解压源压缩包并定位 .app（找不到会抛出“未找到 .app 应用包”）。
        // 进度回传裸值（0~1 解压字节进度），由调用方统一映射整体权重——
        // 旧实现在这里乘一次 0.6、调用方（AppState.importFile）又乘一次 0.6，
        // zip 导入的解压阶段最多只显示到 36% 就长期停滞。
        let package = try parse(fileURL: fileURL, progress: progress)

        defer { try? fileManager.removeItem(at: package.rootURL) }
        // 构造干净的临时目录，只包含 Payload/<应用名>.app，
        // 保证打包出的 .ipa 无论源结构（Payload/、Archive/ 或裸 .app）都合法
        let stagingRoot = AppFileManager.shared.directoryURL(.extracted)
            .appendingPathComponent("IPA-Build-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: stagingRoot) }
        let payloadDir = stagingRoot.appendingPathComponent("Payload", isDirectory: true)
        try fileManager.createDirectory(at: payloadDir, withIntermediateDirectories: true)
        try fileManager.moveItem(
            at: package.appURL,
            to: payloadDir.appendingPathComponent(package.appURL.lastPathComponent)
        )

        // 输出到 .ipa 目录。目标已存在时追加唯一后缀（-<UUID 8位>），绝不覆盖可能仍被
        // 其它记录引用的旧文件——同名不同 bundleID 的 zip 二次导入若复用固定输出名，
        // 会静默覆盖旧 IPA，且旧记录 path 会指向被替换的文件（元数据与磁盘内容错配）。
        let baseName = fileURL.deletingPathExtension().lastPathComponent
        let ipaDir = AppFileManager.shared.directoryURL(.ipa)
        var outputURL = ipaDir.appendingPathComponent("\(baseName).ipa")
        if FileManager.default.fileExists(atPath: outputURL.path) {
            outputURL = ipaDir.appendingPathComponent("\(baseName)-\(UUID().uuidString.prefix(8)).ipa")
            // 二次保险：唯一后缀仍可能碰撞（理论上不可能），存在则继续加随机
            while FileManager.default.fileExists(atPath: outputURL.path) {
                outputURL = ipaDir.appendingPathComponent("\(baseName)-\(UUID().uuidString.prefix(8)).ipa")
            }
        }
        // 打包中途失败（磁盘写满/被杀）会残留部分写成的 .ipa：就地清理半成品。
        // IPA 目录没有任何孤儿清扫，且失败后再次导入会因 exists 检查改用唯一
        // 后缀名，旧半成品永远不会被覆盖或引用。
        do {
            try zipManager.zip(folderURL: stagingRoot, outputURL: outputURL)
        } catch {
            try? fileManager.removeItem(at: outputURL)
            throw error
        }
        return outputURL
    }

    func findAppBundle(in rootURL: URL) -> URL? {
        let candidates = [
            rootURL.appendingPathComponent("Payload", isDirectory: true),
            rootURL.appendingPathComponent("Archive/Products/Applications", isDirectory: true),
            rootURL
        ]

        for candidate in candidates {
            guard let items = try? fileManager.contentsOfDirectory(at: candidate, includingPropertiesForKeys: nil) else {
                continue
            }
            // 统一小写比较：部分 Windows 打包工具产出 Payload/MyApp.APP 大写扩展名，
            // 大小写敏感匹配会与分类器（lowercased）结果自相矛盾，报"未找到 .app"
            if let app = items.first(where: { $0.pathExtension.lowercased() == "app" }) {
                return app
            }
        }
        return nil
    }

    private func extractedDirectory(for fileURL: URL) -> URL {
        // 解压目录加 UUID 后缀：同名归档（如 App.ipa 与 App.zip，或不同目录下的同名文件）
        // 不再撞进同一目录（第二次解析时整体删除重建会令第一次解析产出的 .app / 图标 /
        // 调用方持有的路径全部失效）。目录生命周期由 AppState 启动时的孤儿清扫负责
        // （Extracted/ 下非 Icons/ 的解析目录均可安全清理）。
        let baseName = fileURL.deletingPathExtension().lastPathComponent
        let uniqueName = "\(baseName)-\(UUID().uuidString.prefix(8))"
        return AppFileManager.shared.directoryURL(.extracted).appendingPathComponent(uniqueName, isDirectory: true)
    }
}
