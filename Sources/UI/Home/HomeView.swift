import SwiftUI
import UniformTypeIdentifiers
import Foundation

struct HomeView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showFileImporter = false
    @State private var showAlert = false
    @State private var alertMessage = ""
    @State private var selectedApp: AppInfo?
    /// 多选导入：记录成功/失败数，全部结束后弹汇总（当前 sheet 打开详情页时仍显示）
    @State private var importSuccessCount = 0
    @State private var importFailureCount = 0
    @State private var pendingImportCount = 0
    /// 多选导入且自动签名开启时的前置确认（"顺序自动签名并安装 / 仅导入"），
    /// 避免一连串系统安装确认弹窗措手不及
    @State private var showBatchModeConfirm = false
    @State private var pendingBatchURLs: [URL] = []
    /// 本次批量是否允许自动签名并安装：仅导入时为 false，导入完成后重置为 true
    @State private var batchAutoSignAllowed = true
    /// 首页直接选中证书文件（p12/pfx）时的密码框：证书不走 IPA 导入管线
    ///（解析必然失败，旧实现弹"导入失败"，而证书页选择器此前又选不了文件，
    /// 形成死循环）。mobileprovision 无需密码，直接导入不经过本密码框。
    @State private var showCertPasswordSheet = false
    /// 待弹密码框的证书队列（多选一次选入多个 p12/pfx 时逐个弹，全部导入；
    /// 旧版单槽位在 forEach 里被后一个覆盖，前面的证书无声丢失）
    @State private var pendingCertURLs: [URL] = []

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    importBar
                    shortcuts
                    appsSection
                        .padding(.top, 12)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("IPA GaN")
            .sheet(isPresented: $showFileImporter) {
                DocumentPicker(
                    onPick: { _ in },
                    // 多选导入：串行逐个导入，进度 "正在导入 i/N" 随文件推进；每个文件独立出结果提示
                    onPickMany: { urls in
                        showFileImporter = false
                        // 系统偶发空数组回调（已知 iOS 问题："didPickDocumentURLs
                        // called with nil or 0 URLS"，系统日志点名 "failed to be
                        // prepared and materialized on disk"——文件名含中文/空格/
                        // 特殊字符时高发）：不给提示就等于又一次"点了打开没反应"。
                        guard !urls.isEmpty else {
                            ExternalDeliveryJournal.record("首页选择器回调为空数组（系统代拷 materialize 失败类）", level: .error)
                            // 代拷若已落盘，直接按 tmp 残留恢复导入（与正常选中同一摄取管线）
                            let recovered = AppFileManager.shared.recoverRecentPickerInboxPayloads(maxAge: 180)
                            if !recovered.isEmpty {
                                ExternalDeliveryJournal.record("恢复导入：发现 \(recovered.count) 个代拷残留")
                                pendingImportCount = recovered.count
                                importSuccessCount = 0
                                importFailureCount = 0
                                appState.showToast("检测到系统已拷贝 \(recovered.count) 个文件（回调丢失），正在恢复导入…")
                                importRemaining(recovered, startIndex: 0)
                                return
                            }
                            alertMessage = "文件选择器没有返回可导入的文件。这是 iOS 系统拷贝所选文件时的已知失败，文件名包含中文、空格或特殊字符时更容易发生。\n\n可以尝试：\n· 在来源位置把文件改名为纯英文，再重新选择导入\n· 或到「文件 App」把 IPA 拷入「IPA GaN」文件夹，回到本 App 会自动导入\n\n（若系统稍后才完成拷贝，本 App 会检测到并自动续导，无需重复操作。）"
                            showAlert = true
                            // 系统偶发"回调先空、代拷迟几秒才落盘"的异步 materialize：
                            // 稍后复查一次并自动续导。仍按 mtime 年龄过滤，绝不误吞陈旧残留；
                            // 且仅在本页无进行中/待结算批次时执行——若撞上用户紧接的重新
                            // 操作或上一个大批次仍在排队，宁可放过也不抢跑（避免计数错乱）
                            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [self] in
                                let idle = pendingImportCount == 0
                                    || importSuccessCount + importFailureCount >= pendingImportCount
                                guard idle, !showBatchModeConfirm else { return }
                                let lateRecovery = AppFileManager.shared.recoverRecentPickerInboxPayloads(maxAge: 180)
                                guard !lateRecovery.isEmpty else { return }
                                ExternalDeliveryJournal.record("复查恢复导入：发现 \(lateRecovery.count) 个迟到代拷文件", level: .ok)
                                pendingImportCount = lateRecovery.count
                                importSuccessCount = 0
                                importFailureCount = 0
                                appState.showToast("检测到系统迟到的文件拷贝，正在恢复导入 \(lateRecovery.count) 个文件…")
                                importRemaining(lateRecovery, startIndex: 0)
                            }
                            return
                        }
                        ExternalDeliveryJournal.record("首页选择器回收 \(urls.count) 个文件")
                        // 证书/描述文件不是应用包：先分流独立处理（p12 弹密码框、
                        // mobileprovision 直接导入），不进应用串行批次——计数、批量
                        // 确认、汇总都只针对应用文件，否则含证书文件的批次汇总对不上账
                        let certURLs = urls.filter { Self.isCertificateMaterial($0) }
                        let appURLs = urls.filter { !Self.isCertificateMaterial($0) }
                        ExternalDeliveryJournal.record(
                            "首页导入分流：应用 \(appURLs.count) 个 / 证书 \(certURLs.count) 个"
                        )
                        importSuccessCount = 0
                        importFailureCount = 0
                        pendingImportCount = appURLs.count
                        certURLs.forEach { handleImportedFile($0) }
                        // 多选 + 自动签名开关开启：先问一句，让用户决定是否一条龙
                        if appURLs.count > 1, appState.autoSignAndInstallEnabled() {
                            pendingBatchURLs = appURLs
                            showBatchModeConfirm = true
                        } else {
                            batchAutoSignAllowed = true
                            importRemaining(appURLs, startIndex: 0)
                        }
                    },
                    allowsMultiple: true,
                    // 取消接管：选择器嵌在 sheet 里，系统取消路径不会自己收起 sheet，
                    // 必须显式复位状态，否则该窗口会一直留在页面上
                    onCancel: { showFileImporter = false }
                )
            }
            .alert("批量导入 \(pendingImportCount) 个应用", isPresented: $showBatchModeConfirm) {
                Button("顺序自动签名并安装") {
                    batchAutoSignAllowed = true
                    importRemaining(pendingBatchURLs, startIndex: 0)
                }
                Button("仅导入，不自动安装", role: .cancel) {
                    batchAutoSignAllowed = false
                    importRemaining(pendingBatchURLs, startIndex: 0)
                }
            } message: {
                Text("每个应用将按顺序自动签名并发起安装，iOS 会逐个弹出安装确认。\n若想先导入、之后手动签名，请选择「仅导入」。")
            }
            .alert("提示", isPresented: $showAlert) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(alertMessage)
            }
            // 证书密码框：p12/pfx 在首页直接导入。延迟呈现——本 sheet 的触发点在
            // 文件选择器的回调里（此时选择器 sheet 正在 dismiss），"边 dismiss 边
            // present"会被 UIKit 间歇性丢弃（与 CertificatesView 同源问题），
            // 延迟越过 dismiss 动画后队列仍有待导证书才呈现。
            // 队列链式弹出：一张密码框关闭（导入或取消）后出队一张；队列里还有
            // 证书时同样延迟重弹（密码框→密码框的"边 dismiss 边 present"同理会丢）。
            .sheet(isPresented: $showCertPasswordSheet, onDismiss: {
                guard !pendingCertURLs.isEmpty else { return }
                let finishedURL = pendingCertURLs.removeFirst()
                if AppState.isPickerInboxTmpCopy(finishedURL) {
                    try? FileManager.default.removeItem(at: finishedURL)
                }
                if !pendingCertURLs.isEmpty {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                        if !pendingCertURLs.isEmpty {
                            showCertPasswordSheet = true
                        }
                    }
                }
            }) {
                PasswordPromptView(
                    importURL: pendingCertURLs.first,
                    onImport: { cert in
                        appState.addCertificate(cert)
                        appState.showToast("证书已导入: \(cert.name.isEmpty ? "未命名证书" : cert.name)")
                    },
                    onCancel: nil
                )
            }
            .sheet(item: $selectedApp) { app in
                AppDetailView(app: app)
            }
            // 批量导入全部结束后重置允许标记，避免影响下次导入
            .onChange(of: importFailureCount + importSuccessCount) { _ in
                if pendingImportCount > 1,
                   importFailureCount + importSuccessCount >= pendingImportCount {
                    batchAutoSignAllowed = true
                }
            }
        }
    }

    private var importBar: some View {
        Button {
            AppFileManager.shared.sweepPickerInboxResidue()
            showFileImporter = true
        } label: {
            HStack(spacing: 14) {
                BrandMark(size: 58)
                VStack(alignment: .leading, spacing: 4) {
                    Text("导入文件")
                        .font(.title3.weight(.semibold))
                    Text("IPA、ZIP 或证书，支持多选")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "plus.circle.fill")
                    .font(.title)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
            }
            .padding(16)
            .cardStyle()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("home.import")
        .disabled(appState.isImporting)
    }

    private var shortcuts: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            shortcut("已签应用", icon: "checkmark.seal.fill", tint: .green,
                     count: appState.installedApps.count, identifier: "home.signed") {
                appState.selectedTab = 1
            }
            shortcut("有效证书", icon: "key.fill", tint: .indigo,
                     count: appState.certificates.filter { $0.status == .valid }.count,
                     identifier: "home.certificates", action: appState.openCertificateSettings)
        }
    }

    private func shortcut(_ title: String, icon: String, tint: Color, count: Int,
                          identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: icon)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(tint.gradient, in: Circle())
                    Spacer()
                    Text(count, format: .number)
                        .font(.title2.weight(.bold))
                        .monospacedDigit()
                }
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardStyle()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue("\(count) 个")
        .accessibilityIdentifier(identifier)
    }

    private var appsSection: some View {
        let unsigned = appState.importedApps.filter { !$0.isSigned }
        let hasSigned = !appState.installedApps.isEmpty
        return LazyVStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("待签名")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if !unsigned.isEmpty {
                    Text("\(unsigned.count) 个应用")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 4)

            if unsigned.isEmpty {
                LibraryEmptyState(
                    symbol: hasSigned ? "checkmark.circle.fill" : "square.stack.3d.up.fill",
                    title: hasSigned ? "暂无待签名应用" : "还没有导入应用",
                    message: hasSigned ? "签名后的文件可在已签应用中查看。" : "从「文件」导入 IPA 或 ZIP，也可以在浏览器中下载。",
                    buttonTitle: hasSigned ? "查看已签应用" : "前往下载"
                ) {
                    appState.selectedTab = hasSigned ? 1 : 2
                }
                .padding(.top, 12)
            } else {
                ForEach(unsigned) { app in
                    Button {
                        selectedApp = app
                    } label: {
                        LibraryAppRow(app: app, detail: "\(app.version.isEmpty ? "版本未知" : "v" + app.version) · \(timeText(for: app))")
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .cardStyle()
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private static let fileDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    /// 时间文案缓存（文件路径+体积+状态 → "导入于 …"）：避免列表重绘时逐行 stat 磁盘 + 格式化日期。
    /// "时间未知"不写入缓存，且键包含文件大小，重导入原位替换同名文件时也能更新显示。
    private static let timeTextCache = NSCache<NSString, NSString>()

    // 时间信息：已签名应用显示"签名于"（优先取签名产物文件时间），未签名显示"导入于"；文件不存在则显示"时间未知"
    private func timeText(for app: AppInfo) -> String {
        let path = app.isSigned ? (app.signedPath ?? app.path) : app.path
        guard !path.isEmpty else { return "时间未知" }
        let cacheKey = NSString(string: "\(path)#\(app.size)#\(app.isSigned)")
        if let cached = Self.timeTextCache.object(forKey: cacheKey) {
            return cached as String
        }
        if let attributes = try? FileManager.default.attributesOfItem(atPath: path),
           let date = (attributes[.modificationDate] as? Date) ?? (attributes[.creationDate] as? Date) {
            let prefix = app.isSigned ? "签名于" : "导入于"
            let result = "\(prefix) \(Self.fileDateFormatter.string(from: date))"
            Self.timeTextCache.setObject(result as NSString, forKey: cacheKey)
            return result
        }
        return "时间未知"
    }

    /// 证书材料（p12/pfx/mobileprovision）：不是应用包，导入时与应用文件分流
    private static func isCertificateMaterial(_ url: URL) -> Bool {
        switch url.pathExtension.lowercased() {
        case "p12", "pfx", "mobileprovision":
            return true
        default:
            return false
        }
    }

    private func handleImportedFile(
        _ url: URL,
        index: Int = 1,
        total: Int = 1,
        completion: (() -> Void)? = nil
    ) {
        // 证书/描述文件路由：走 IPA 导入管线必然解析失败（旧实现弹"导入失败"，
        // 用户感知"导入不进去"）。分流后不打断应用文件的串行批次链。
        switch url.pathExtension.lowercased() {
        case "p12", "pfx":
            // 需要密码：入队待导 URL，延迟弹本页密码框。触发点在文件选择器回调
            // 里（选择器 sheet 正在 dismiss），"边 dismiss 边 present"会被 UIKit
            // 间歇性丢弃（CertificatesView 同源问题），延迟越过 dismiss 动画再呈现。
            // 多选多个证书时全部入队，由 onDismiss 链式逐个弹出（旧版单槽位被
            // forEach 后一个覆盖，前面的证书无声丢失）。
            pendingCertURLs.append(url)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                if !pendingCertURLs.isEmpty, !showCertPasswordSheet {
                    showCertPasswordSheet = true
                }
            }
            completion?()
            return
        case "mobileprovision":
            // 无需密码：直接导入
            importProfileFile(url)
            completion?()
            return
        default:
            break
        }
        let isZip = (url.pathExtension.lowercased() == "zip")
        // autoSign 统一由下方 completion 在校验 bundleID 非空并参考 batchAutoSignAllowed 后单次触发，
        // 避免 importFile 内部与视图回调重复入队、或在空 bundleID 弹窗报错后仍错误触发自动签名。
        appState.importFile(from: url, progressContext: (index: index, total: total), autoSign: false) { importResult in
            // 无论成功/失败/提前 return 都通知串行导入器继续下一个文件
            defer { completion?() }
            switch importResult {
            case .success(let app):
                // 无法识别 Bundle ID 的坏包：多选模式计入失败并走汇总（与其它失败
                // 一致，不逐个弹 alert 打断）；单文件模式单独说明
                guard !app.bundleID.isEmpty else {
                    importFailureCount += 1
                    if pendingImportCount > 1 {
                        if importSuccessCount + importFailureCount >= pendingImportCount {
                            showImportSummary()
                        }
                    } else {
                        alertMessage = "导入成功，但无法识别该应用的 Bundle ID"
                        showAlert = true
                    }
                    return
                }
                importSuccessCount += 1
                // 自动签名接管（设置开启 + 默认证书有效 + 本次批量允许）：不再打开签名详情页，
                // 直接后台签名并安装，完成后自动回桌面等 iOS 弹安装提示。
                // 批量选「仅导入」时 batchAutoSignAllowed=false，跳过自动签名，仅入未签名列表。
                if batchAutoSignAllowed, appState.enqueueAutoSignAndInstall(app) {
                    appState.showToast("「\(app.name)」已导入，正在自动签名并安装…")
                    // 多选：全部完成时仍显示汇总（不逐个打开详情页打断）
                    if pendingImportCount > 1, importSuccessCount + importFailureCount >= pendingImportCount {
                        showImportSummary()
                    }
                    return
                }
                // 单个导入：立即打开签名详情页；多选：全部完成后弹汇总
                if pendingImportCount <= 1 {
                    selectedApp = app
                } else if importSuccessCount + importFailureCount >= pendingImportCount {
                    showImportSummary()
                }
            case .failure(let error):
                importFailureCount += 1
                if pendingImportCount > 1, importSuccessCount + importFailureCount >= pendingImportCount {
                    // 多选：错误并入汇总，不逐一弹窗打断
                    showImportSummary()
                } else {
                    alertMessage = isZip
                        ? zipImportFailureMessage(error.localizedDescription)
                        : error.localizedDescription
                    showAlert = true
                }
            }
        }
    }

    /// 串行导入剩余文件：每个文件完成后再导入下一个，
    /// 保证进度卡片上的 "正在导入 i/N" 随文件逐个推进（多选导入）。
    private func importRemaining(_ urls: [URL], startIndex: Int) {
        guard startIndex < urls.count else { return }
        handleImportedFile(urls[startIndex], index: startIndex + 1, total: urls.count) {
            importRemaining(urls, startIndex: startIndex + 1)
        }
    }

    /// 描述文件直接导入（无需密码）：解析 + 归档到 Documents/Profiles + 按 uuid 去重，
    /// 与证书页同口径；成功用 toast 轻提示，失败弹 alert。
    private func importProfileFile(_ url: URL) {
        defer {
            if AppState.isPickerInboxTmpCopy(url) {
                try? FileManager.default.removeItem(at: url)
            }
        }
        do {
            let profile = try ProvisioningManager.shared.importProfile(from: url)
            if let index = appState.profiles.firstIndex(where: { $0.uuid == profile.uuid }) {
                appState.profiles[index].path = profile.path
                if appState.selectedProfile?.uuid == profile.uuid {
                    appState.selectedProfile?.path = profile.path
                }
                appState.saveState()
                appState.showToast("描述文件已更新: \(profile.name)")
            } else {
                appState.addProfile(profile)
                appState.showToast("描述文件已导入: \(profile.name)")
            }
        } catch {
            alertMessage = error.localizedDescription
            showAlert = true
        }
    }

    /// 多选导入结束后的汇总提示（成功/失败个数）；批量选「仅导入」时附加说明，
    /// 提示用户去首页/已签应用页手动签名
    private func showImportSummary() {
        let total = importSuccessCount + importFailureCount
        guard total > 1 else { return }
        let summary: String
        if importFailureCount > 0 {
            summary = "已导入 \(importSuccessCount)/\(total) 个应用，\(importFailureCount) 个失败（详见具体提示）。"
        } else {
            summary = "已成功导入 \(importSuccessCount) 个应用。"
        }
        if !batchAutoSignAllowed {
            alertMessage = summary + " 本次未自动签名，可到首页点开对应应用手动签名。"
        } else {
            alertMessage = summary
        }
        showAlert = true
    }

    /// zip 导入失败时给出更贴合用户的中文提示：含 .app/.ipa 才是应用包；
    /// 否则（如证书包 zip）提示去证书页导入，而不是把底层解析错误直接抛给用户。
    private func zipImportFailureMessage(_ detail: String) -> String {
        if detail.contains("未找到 .app") {
            return "该 ZIP 不含应用（无 .app/.ipa），可能是证书包，请到「设置 → 证书管理」导入。\n\(detail)"
        }
        return detail
    }
}


