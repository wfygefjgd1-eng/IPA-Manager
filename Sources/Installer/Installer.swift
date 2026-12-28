import Foundation
import UIKit
import ZIPFoundation

protocol Installing {
    func install(ipaPath: String, certificate: CertificateInfo, onInstallOpened: (() -> Void)?) throws
}

final class Installer: Installing {
    static let shared = Installer()
    static let localOnlyKey = "setting_install_local_only"

    static func useExternalManifest(localOnly: Bool, probe: () -> Bool) -> Bool {
        !localOnly && probe()
    }

    func install(ipaPath: String, certificate: CertificateInfo, onInstallOpened: (() -> Void)? = nil) throws {
        Logger.info("开始本地安装: \(ipaPath)")

        // 轻量同步校验（快速失败，错误可直接同步抛给调用方弹窗展示）：
        // 源文件是否存在、证书是否带 Keychain 标识。
        guard FileManager.default.fileExists(atPath: ipaPath) else {
            throw AppError.fileNotFound(ipaPath)
        }
        guard certificate.keychainIdentifier != nil else {
            throw AppError.installFailed("证书缺少 Keychain 标识")
        }

        // 重活全部移入后台队列：LocalInstallServer.start 内部有 readyGroup.wait(5s)
        // + 逐接口同步探测（各 4s+），IPA 元数据解析涉及整包解压（数百 MB），
        // 若留在 UI 主线程同步执行会卡死数秒~数分钟，有被看门狗杀进程的风险。
        // 完成后回主线程执行 UIApplication.shared.open。
        let localOnly = UserDefaults.standard.bool(forKey: Self.localOnlyKey)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.performInstall(localOnly: localOnly, ipaPath: ipaPath, certificate: certificate, onInstallOpened: onInstallOpened)
        }
    }

    /// 后台执行完整安装流程（服务器启动/探测 + IPA 元数据解析 + manifest 生成），
    /// 出错时记录错误日志（若本次安装已成功启动服务器则一并停掉）；成功后再切回
    /// 主线程打开 itms-services 链接。
    private func performInstall(localOnly: Bool, ipaPath: String, certificate: CertificateInfo, onInstallOpened: (() -> Void)?) {
        // 只有 start() 成功返回，本次安装才"拥有"了本地服务器。start 抛错（等待
        // 上一个安装空闲超时、监听器就绪失败）时，服务器要么仍属于上一个可能正在
        // 向 SpringBoard 传输 IPA 的会话，要么已被 startOnce 的失败路径自行清理——
        // 此时兜底 stop() 会连上一个安装一起杀掉（批量签名时表现为上一个安装静默失败）。
        var serverStarted = false
        do {
            let ipaURL = URL(fileURLWithPath: ipaPath)
            // 安装全生命周期持久化留痕（跨启动可查）："弹不出安装界面"这类问题
            // 只能靠这条链路定位——open 是否受理、SpringBoard 是否来拉取、传输
            // 是否完成，任何一环断了报告直接可见
            ExternalDeliveryJournal.record("安装流程开始: \(ipaURL.lastPathComponent)")
            let independent = localOnly && InstallDNS.enabled
            ExternalDeliveryJournal.record(independent ? "独立 .local 安装" : localOnly ? "公网域名回环 HTTPS 安装" : "联网优先安装")
            let identity = localOnly ? try LoopbackTLS.load(local: independent).identity() : nil
            if localOnly && !independent {
                try LoopbackDomain.checkResolution()
            }
            // 解析安装元数据（bundle-identifier / 名称 / 版本）。
            // 优先轻量读取 zip 中央目录里的 Payload/<App>.app/Info.plist 单个条目
            // （ZIPFoundation 不解压实体，几百 MB 的 IPA 也只要毫秒级）；
            // 读取失败（异常结构）才回退完整解析（整包解压，在后台执行不阻塞 UI）。
            var bundleID = "com.ipamanager.installed"
            var appName = ipaURL.deletingPathExtension().lastPathComponent
            var version = "1.0"
            if let info = IPAParser().lightweightAppInfo(from: ipaURL), !info.bundleID.isEmpty {
                bundleID = info.bundleID
                if !info.version.isEmpty { version = info.version }
                if !info.name.isEmpty { appName = info.name }
            } else if let appInfo = try? IPAParser().parseAppInfo(fileURL: ipaURL) {
                if !appInfo.bundleID.isEmpty { bundleID = appInfo.bundleID }
                if !appInfo.version.isEmpty { version = appInfo.version }
                if !appInfo.name.isEmpty { appName = appInfo.name }
            }

            let updatingSelf = bundleID == Bundle.main.bundleIdentifier
            let baseURL = try LocalInstallServer.shared.start(ipaLocalURL: ipaURL, tlsIdentity: identity, updatingSelf: updatingSelf, independent: independent)
            serverStarted = true
            if updatingSelf {
                ExternalDeliveryJournal.record("IPA GaN 自更新，传输完成后将释放后台保活")
            }
            guard let payloadURL = LoopbackDomain.payloadURL(base: baseURL, filename: ipaURL.lastPathComponent,
                                                          independent: independent) else {
                throw AppError.installFailed("无法生成本机 IPA 地址")
            }
            if independent { ExternalDeliveryJournal.record("清单和 IPA 共用 " + LoopbackDomain.localHost + " HTTPS 端口") }

            // 公网 manifest（api.palera.in /genPlist）可用性预检：URL 构造本身恒成功，
            // 真正的失败发生在 SpringBoard 拉 manifest 时（无外网 / DNS 污染 / 服务
            // 故障），那时已无法纠正。这里先做一次同步预检（后台线程，请求超时 2 秒、
            // 信号量等待上限 3 秒），失败直接走本地 manifest（cacheManifest +
            // 127.0.0.1 URL），由系统决定是否接受本机 HTTP 清单。
            var manifestURL: URL?
            var usesLocalManifest = false
            if Self.useExternalManifest(localOnly: localOnly, probe: Self.isExternalManifestServiceReachable) {
                manifestURL = try generateExternalManifestURL(
                    bundleID: bundleID, name: appName, version: version,
                    payloadURL: payloadURL
                )
                if manifestURL == nil {
                    throw AppError.installFailed("公网 manifest 生成返回 nil")
                }
            } else if !localOnly {
                Logger.warning("api.palera.in 预检不可达（2 秒超时），直接使用本地 manifest")
            }

            if manifestURL == nil {
                // 本地 fallback：生成 plist Data 并通过 LocalInstallServer.cacheManifest 缓存，
                // 返回同一监听器上的本地清单 URL，确保打开 itms-services 前已缓存
                guard let localURL = try generateLocalManifestURL(
                    verify: localOnly, independent: independent,
                    bundleID: bundleID, name: appName, version: version,
                    payloadURL: payloadURL, baseURL: baseURL
                ) else {
                    throw AppError.installFailed("本地 manifest 生成失败")
                }
                manifestURL = localURL
                usesLocalManifest = true
                Logger.info("使用本地 manifest: \(localURL.absoluteString)")
            }

            guard let finalManifestURL = manifestURL else {
                throw AppError.installFailed("manifest 生成失败")
            }
            if usesLocalManifest {
                Logger.info("本地 manifest 已缓存，准备打开 itms-services")
            }

            // itms-services 链接的 url 参数编码，照抄 Feather 同款双重编码：
            // 第一次按 urlQueryAllowed 编码完整 manifest URL，第二次按 alphanumerics
            // 编码（作为 itms-services 的查询参数值），系统解码后得到原始 URL。
            let encodedBase = finalManifestURL.absoluteString
                .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            let finalEncoded = encodedBase
                .addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
            let installURLStr = "itms-services://?action=download-manifest&url=\(finalEncoded)"
            guard let installURL = URL(string: installURLStr) else {
                throw AppError.installFailed("安装链接生成失败")
            }

            DispatchQueue.main.async { [weak self] in
                if usesLocalManifest {
                    Logger.info("打开安装链接: itms-services://?action=download-manifest&url=<本地 manifest>")
                    Logger.info("本地 manifest: \(finalManifestURL.absoluteString)")
                } else {
                    Logger.info("打开安装链接: itms-services://?action=download-manifest&url=<公网HTTPS manifest>")
                    Logger.info("公网 manifest: \(finalManifestURL.absoluteString)")
                }
                UIApplication.shared.open(installURL) { success in
                    if success {
                        // 记录"安装已发起"活动：回前台/保活超时据此识别安装仍在进行，
                        // 不停服务器（用户在系统安装弹窗停留时切回 App 是常见操作）
                        LocalInstallServer.shared.noteInstallOpened()
                        ExternalDeliveryJournal.record("安装链接已打开（itms），等待系统安装弹窗", level: .ok)
                        // open 成功后才通知调用方（如"自动回桌面"的调度锚点）：
                        // 主线程回调
                        onInstallOpened?()
                    } else {
                        Logger.error("无法打开 itms-services 链接")
                        ExternalDeliveryJournal.record("安装链接打开失败（itms open 被系统拒绝）", level: .error)
                        // 后台失败同步抛不回去，补一条用户可见反馈
                        AppState.shared.showToast("安装失败：无法打开安装链接")
                        self?.stopServer()
                    }
                }
            }
        } catch {
            // 后台失败无法在此时同步抛给调用方（调用方在异步完成前已显示"安装请求已发出"），
            // 记录详细错误并用全局 toast 补一条用户可见反馈，避免"点了安装毫无反应"。
            // 仅当本次安装曾成功启动服务器才兜底 stop（避免 NWListener/音频保活残留）：
            // start 抛错说明服务器从未归本会话所有，停它只会掐死上一个仍在进行的安装。
            if serverStarted {
                LocalInstallServer.shared.stop()
            }
            ExternalDeliveryJournal.record("安装准备失败：\(error.localizedDescription)", level: .error)
            Logger.error("本地安装失败: \(error.localizedDescription)")
            AppState.shared.showToast("安装失败：\(error.localizedDescription)")
        }
    }

    /// api.palera.in 可达性预检：2 秒超时 HEAD，在后台线程同步执行
    /// （调用方 performInstall 已在后台队列）。状态码 <500 视为服务可达
    /// （4xx 说明服务器在正常应答，genPlist 端点的问题不是网络问题）。
    private static func isExternalManifestServiceReachable() -> Bool {
        guard let url = URL(string: "https://api.palera.in/") else { return false }
        var request = URLRequest(url: url, timeoutInterval: 2)
        request.httpMethod = "HEAD"
        // @Sendable 闭包不能直接捕获可变局部变量：用盒子承载结果
        final class ReachBox: @unchecked Sendable { var value = false }
        let box = ReachBox()
        let semaphore = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { _, response, error in
            if let http = response as? HTTPURLResponse, error == nil {
                box.value = (200..<500).contains(http.statusCode)
            }
            semaphore.signal()
        }.resume()
        _ = semaphore.wait(timeout: .now() + 3)
        return box.value
    }

    /// 用公网 HTTPS 服务生成 manifest（Feather 同款：api.palera.in/genPlist）。
    /// manifest 由公网托管 → 系统安装进程可正常 HTTPS 获取（不依赖本地服务器、
    /// 不被 VPN/代理拦截）；manifest 内的 software-package 指向本地服务器
    /// 的 IPA URL（AltStore/Esign 标准做法）。
    func generateExternalManifestURL(
        bundleID: String, name: String, version: String, payloadURL: URL
    ) throws -> URL? {
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = "api.palera.in"
        comps.path = "/genPlist"
        comps.queryItems = [
            URLQueryItem(name: "bundleid", value: bundleID),
            URLQueryItem(name: "name", value: name),
            URLQueryItem(name: "version", value: version),
            // fetchurl 必须是百分号编码后的完整 IPA URL
            URLQueryItem(name: "fetchurl", value: payloadURL.absoluteString),
        ]
        return comps.url
    }

    /// 本地 manifest Data 生成：使用 PropertyListSerialization 本地构建 OTA plist（XML），
    /// 不依赖外部网络。结构与 Apple OTA 标准一致，包含 software-package asset 与 metadata。
    func generateLocalManifestData(
        bundleID: String, name: String, version: String, payloadURL: URL
    ) -> Data {
        let plist: [String: Any] = [
            "items": [
                [
                    "assets": [
                        ["kind": "software-package", "url": payloadURL.absoluteString]
                    ],
                    "metadata": [
                        "bundle-identifier": bundleID,
                        "bundle-version": version,
                        "kind": "software",
                        "title": name
                    ]
                ]
            ]
        ]
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            return data
        } catch {
            Logger.error("本地 manifest 序列化失败: \(error.localizedDescription)")
            return Data()
        }
    }

    /// 本地 manifest URL 生成并缓存：先生成 Data 调用 LocalInstallServer.cacheManifest，
    /// 再返回同一监听器上的本地清单 URL，确保 itms-services 打开前已缓存。
    /// - Parameters: baseURL 为 LocalInstallServer.start 返回的 http baseURL（含端口）
    private func generateLocalManifestURL(
        verify: Bool, independent: Bool, bundleID: String, name: String, version: String, payloadURL: URL, baseURL: URL
    ) throws -> URL? {
        let data = generateLocalManifestData(bundleID: bundleID, name: name, version: version, payloadURL: payloadURL)
        guard !data.isEmpty else { return nil }
        LocalInstallServer.shared.cacheManifest(data)
        // Independent mode shares the manifest origin. Loon keeps localhost for IPA.
        let manifestURL: URL
        if verify {
            guard let url = LoopbackDomain.manifestURL(base: baseURL, independent: independent) else { return nil }
            manifestURL = url
        } else {
            manifestURL = baseURL.appendingPathComponent("manifest.plist")
        }
        Logger.info("本地 manifest 已生成并缓存: \(data.count) 字节 -> \(manifestURL.absoluteString)")
        if verify {
            guard Self.verifyManifest(manifestURL, expected: data) else {
                throw AppError.installFailed("域名回环自检失败，请重新检查当前模式的解析和证书信任")
            }
            ExternalDeliveryJournal.record("回环 HTTPS 清单自检通过，等待 iOS 请求清单", level: .ok)
        }
        return manifestURL
    }

    // 在安装后台队列读回完整清单，自检请求与系统请求分开记录。
    static func verifyManifest(_ url: URL, expected: Data) -> Bool {
        guard !expected.isEmpty, url.user == nil, url.password == nil,
              (url.scheme == "https" && (url.host == LoopbackDomain.host || url.host == LoopbackDomain.localHost)) ||
              (url.scheme == "http" && url.host == "127.0.0.1") else { return false }
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.urlCache = nil
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, timeoutInterval: 3)
        request.setValue("1", forHTTPHeaderField: "X-IPA-Self-Test")
        let success = DispatchSemaphore(value: 0)
        session.dataTask(with: request) { data, response, error in
            if let error {
                ExternalDeliveryJournal.record("本机清单自检错误（\((error as NSError).code)）\(error.localizedDescription)", level: .error)
            }
            if error == nil, (response as? HTTPURLResponse)?.statusCode == 200, data == expected {
                success.signal()
            }
        }.resume()
        return success.wait(timeout: .now() + 3.5) == .success
    }

    private func stopServer() {
        LocalInstallServer.shared.stop()
    }
}