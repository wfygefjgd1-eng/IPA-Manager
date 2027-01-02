import SwiftUI

struct AppDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appState: AppState
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var heightClass
    let app: AppInfo

    @State private var showShareSheet = false
    @State private var showSignOptions = false
    @State private var showInstallCertificatePicker = false
    @State private var showAlert = false
    @State private var alertMessage = ""
    @State private var isSigning = false
    @State private var signProgress: Double = 0
    /// 本次会话中签名完成后的输出路径，用于在详情页实时反映“已签名”状态
    @State private var signedOutputPath: String?
    /// 签名完成弹窗：true 表示签名已成功并已发起安装
    @State private var showSignedAlert = false
    /// 签名完成后是否已自动安装（决定弹窗文案与“返回”行为）
    @State private var signedDidInstall = false
    /// 本次签名产物的实际主 App Bundle ID：签名完成弹窗直接展示，让“改名是否
    /// 真的写进包里”当场可见（不再靠猜或重新导入核对）
    @State private var signedBundleID: String?
    /// 删除二次确认
    @State private var showDeleteConfirm = false
    /// 进度节流：仅当变化 ≥1% 或距离上次更新 ≥0.1s 才写入 @State
    @State private var lastProgressUpdate = Date.distantPast
    /// 签名中禁止关闭详情页
    @State private var closeLocked = false
    /// 当前签名阶段文字（"正在解压…/正在签名主程序…/正在重新打包…"），
    /// 由 SigningEngine 回调透传，与进度条同步刷新。
    @State private var signPhase = ""
    /// 签名开始时间：用于计算"已用/预计剩余"时间显示。
    @State private var signStartTime: Date?
    /// 刷新时间显示的定时器（已用/剩余秒数需要独立于进度回调持续更新；
    /// 进度数值由 smoother 推进，但时间也要随真实时钟走）。
    @State private var signTimer: Timer?
    /// 当前已用秒数（显示用，随 signTimer 刷新）
    @State private var elapsedSeconds: Int = 0
    /// 预计剩余秒数（阶段感知估算，见 estimatedRemainingSeconds）
    @State private var etaSeconds: Int = 0
    /// 真实 85% 锚点时刻：zsign 只在 85% 回调"重新打包开始"，此后无中间进度；
    /// 展示进度由 smoother 蠕动（假值），ETA 必须基于此锚点而非假进度线性外推。
    @State private var repackStartTime: Date?
    /// 源文件是否缺失：仅在 onAppear/签名产物变化时检查一次。
    /// 旧实现把 FileManager.fileExists 直接写进 body 表达式，签名进度高频回调
    /// 期间 body 每次重算都 stat 磁盘。
    @State private var sourceFileMissing = false
    /// 手动签名模式（设置开关，默认关）：开启后 Bundle ID 行变为可点击进入编辑，
    /// 修改在本机记录，签名时经 zsign 重写包内 CFBundleIdentifier 生效
    @AppStorage("setting_manual_signing_mode") private var manualSigningMode = false
    /// Bundle ID 手动编辑弹窗（手动签名模式下出现）
    @State private var showBundleIDEditor = false

    /// 展示层使用的“实时”AppInfo：
    /// - 编辑后的 Bundle ID 直接落在 importedApps 记录里（updateImportedAppBundleID），
    ///   这里必须优先取最新记录（id 优先，其次按源文件 path）。否则展示/签名拿到的是
    ///   进入详情页时的旧快照——实测症状：改完名点签名，签出的包仍是改名前的名字；
    /// - 签名刚完成 → 以签名输出为准（元数据仍取最新记录，path 指向签名产物）；
    /// - 否则优先 importedApps 最新副本，其次 installedApps 中 path 相同的条目；
    /// - 兜底使用传入快照。
    private var liveApp: AppInfo {
        let fresh = appState.importedApps.first(where: { $0.id == app.id })
            ?? appState.importedApps.first(where: { $0.path == app.path })
            ?? appState.importedApps.first(where: { $0.signedPath == app.path })
        // 本次会话刚签名完成：立即以签名产物为准。不能等 refreshInstalledApps
        // 异步完成后才切换——中间窗口里 isSigned 已为 true 而 path 仍指向源
        // （未签名）IPA，此时点「安装」会把未签名包发出去。
        if let signedPath = signedOutputPath {
            var merged = fresh ?? app
            merged.isSigned = true
            merged.path = signedPath
            merged.signedPath = signedPath
            if let installed = appState.installedApps.first(where: { $0.path == signedPath }) {
                merged.size = installed.size
            }
            return merged
        }
        // 从「已签应用」列表进入（app.path 即签名产物）：路径/图标/大小以产物
        // 为准，Bundle ID 等元数据取最新导入记录（按 signedPath 关联）——否则
        // 改完名后详情页仍显示旧值，签名也会继续用旧名字。
        if let installed = appState.installedApps.first(where: { $0.path == app.path }),
           installed.isSigned {
            var merged = fresh ?? installed
            merged.isSigned = true
            merged.path = installed.path
            merged.signedPath = installed.path
            merged.size = installed.size
            return merged
        }
        if let fresh = fresh {
            return fresh
        }
        if let installed = appState.installedApps.first(where: { $0.path == app.path }) {
            return installed
        }
        return app
    }

    private var scrollActions: Bool {
        typeSize.isAccessibilitySize || heightClass == .compact
    }

    var body: some View {
        NavigationStack {
            infoList
                .navigationTitle("应用详情")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("关闭") { dismiss() }
                            .disabled(closeLocked)
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if !scrollActions {
                        actions
                            .padding(.horizontal, 20)
                            .padding(.vertical, 12)
                            .background(.regularMaterial)
                    }
                }
        }
        .sheet(isPresented: $showSignOptions) {
            SignOptionsView { cert, profile, installAfter in
                startSigning(certificate: cert, profile: profile, installAfter: installAfter)
            }
        }
        // 手动签名模式：Bundle ID 编辑弹窗（修改落库，签名时经 zsign 重写生效）
        .sheet(isPresented: $showBundleIDEditor) {
            BundleIDEditorView(app: liveApp)
        }
        .sheet(isPresented: $showInstallCertificatePicker) {
            InstallCertificatePicker { cert in
                do {
                    try appState.installApp(liveApp, certificate: cert) { result in
                        if case .failure(let error) = result {
                            appState.showToast(error.localizedDescription)
                        }
                    }
                    appState.showToast("正在准备安装，请保持前台")
                } catch {
                    alertMessage = error.localizedDescription
                    showAlert = true
                }
            }
        }
        .sheet(isPresented: $showShareSheet) {
            // 用 fileURLWithPath 构造 URL，避免路径含空格/中文时分享失效
            ShareSheet(items: [URL(fileURLWithPath: liveApp.path)])
        }
        .alert("提示", isPresented: $showAlert) {
            Button("确定", role: .cancel) {}
        } message: {
            Text(alertMessage)
        }
        /// 签名完成弹窗：内容“签名完成，已发起安装”，旁边“确定”和“返回”两个按钮。
        // “返回”：关闭当前详情界面、切回首页 Tab，并挂起 App 直接回到 iOS 桌面（主屏幕）。
        // 若设置“签名完成自动返回桌面”开启（默认开），自动执行“返回”：已发起安装时
        // 锚定 itms-services open 成功后约 1.5 秒（见 startSigning 里的 安装结果回调），
        // 未发起安装时从弹窗出现起约 1.5 秒；用户在此期间手动点了“确定”或“返回”则取消自动返回。
        .alert("签名完成", isPresented: $showSignedAlert) {
            Button("确定", role: .cancel) {
                cancelAutoReturnIfNeeded()
            }
            Button("返回") {
                cancelAutoReturnIfNeeded()
                performReturnHome()
            }
        } message: {
            Text(signedAlertMessage)
        }
        .confirmationDialog(
            "删除后文件不可恢复，确定删除吗？",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                appState.removeSignedApp(liveApp)
                dismiss()
            }
            Button("取消", role: .cancel) {}
        }
        // 签名进行中禁止下滑手势关闭详情页
        .interactiveDismissDisabled(isSigning)
        // 源文件存在性：出现时与签名产物变化时各检查一次（不在 body 内 stat 磁盘）
        .onAppear {
            refreshSourceFileExists()
        }
        .onChange(of: signedOutputPath) { _ in
            refreshSourceFileExists()
        }
        // 视图消失时停止签名时间显示定时器（切页/关闭后不得残留空转）
        .onDisappear {
            stopSignTimer()
            cancelAutoReturnIfNeeded()
        }
    }

    private func refreshSourceFileExists() {
        sourceFileMissing = !FileManager.default.fileExists(atPath: liveApp.path)
    }

    private var headerSection: some View {
        VStack(spacing: 12) {
            AppIconView(iconPath: liveApp.iconPath, size: 80)
                .accessibilityHidden(true)

            Text(liveApp.name.isEmpty ? "未命名" : liveApp.name)
                .font(.title2)
                .fontWeight(.semibold)
                .multilineTextAlignment(.center)

            if liveApp.isSigned {
                Label("已签名", systemImage: "checkmark.seal.fill")
                    .font(.subheadline)
                    .foregroundColor(.green)
            } else {
                Label("未签名", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundColor(.orange)
            }
        }
    }

    private var actions: some View {
        VStack(spacing: 8) {
            if isSigning {
                signingProgressView
            }
            actionButtons
        }
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
    }

    private var infoList: some View {
        List {
            Section {
                headerSection
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            }
            Section {
                bundleIDRow
                infoRow("版本", liveApp.version.isEmpty ? "未知" : liveApp.version)
                infoRow("构建号", liveApp.build.isEmpty ? "未知" : liveApp.build)
                infoRow("文件大小", liveApp.sizeDescription)
                infoRow("最低系统", liveApp.minimumOSVersion ?? "未知")
            }
            if scrollActions {
                Section {
                    actions
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    /// Bundle ID 行：手动签名模式下可点击进入编辑（铅笔图标示意），
    /// 其余情况保持纯展示行。
    @ViewBuilder
    private var bundleIDRow: some View {
        if manualSigningMode {
            Button {
                showBundleIDEditor = true
            } label: {
                HStack {
                    Text("Bundle ID")
                        .foregroundColor(.secondary)
                    Spacer()
                    Text(liveApp.bundleID.isEmpty ? "未知" : liveApp.bundleID)
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "pencil")
                        .font(.caption)
                        .foregroundColor(.accentColor)
                }
            }
        } else {
            infoRow("Bundle ID", liveApp.bundleID.isEmpty ? "未知" : liveApp.bundleID)
        }
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        LabeledContent(title, value: value)
            .textSelection(.enabled)
    }

    private var signingProgressView: some View {
        VStack(spacing: 6) {
            ProgressView(value: signProgress)
            HStack {
                // 阶段文字（"正在解压…/正在签名主程序…/正在重新打包…"）
                Text(signPhase.isEmpty ? "签名中…" : signPhase)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Text(String(format: "%.0f%%", signProgress * 100))
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(.secondary)
            }
            // 时间显示：已用 Xs · 预计剩余 Ys（进度 >0 才预估；完成即显示总用时）
            if signProgress >= 1.0 {
                Text("总用时 \(elapsedSeconds) 秒")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .opacity(0.7)
            } else {
                Text("已用 \(elapsedSeconds) 秒 · 预计剩余 \(etaSeconds) 秒")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .opacity(0.7)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private var actionButtons: some View {
        VStack(spacing: 12) {
            // 该应用正在自动签名队列中（导入/下载完成的一条龙）：显示状态并禁用所有操作，
            // 避免用户手动点击与后台自动签名并发（zsign 并发不安全）。
            if appState.autoSigningAppIDs.contains(liveApp.id) {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在自动签名并安装，请稍候…")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.accentColor.opacity(0.1))
                )
            } else {
                // 签名主操作：直接使用默认选中的有效证书 + 描述文件 + “签名后自动安装”开关一键签名并安装；
                // 默认证书/描述文件缺失或无效时才退回可选面板（SignOptionsView）。
                Button {
                    startSigningWithDefaults()
                } label: {
                    Label(liveApp.isSigned ? "重新签名并安装" : "开始签名并安装", systemImage: "pencil.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .buttonBorderShape(.capsule)
                .accessibilityIdentifier("detail.sign")
                .disabled(isSigning
                          || appState.certificates.isEmpty
                          || appState.profiles.isEmpty
                          || sourceFileMissing)

                let layout = typeSize >= .xxLarge
                    ? AnyLayout(VStackLayout(spacing: 10))
                    : AnyLayout(HStackLayout(spacing: 10))
                layout {
                    if liveApp.isSigned {
                        Button {
                            showInstallCertificatePicker = true
                        } label: {
                            Label("安装", systemImage: "arrow.down.circle.fill")
                                .frame(maxWidth: .infinity, minHeight: 32)
                        }
                        .buttonStyle(.bordered)
                        .disabled(isSigning)
                    }

                    Button {
                        showShareSheet = true
                    } label: {
                        Label("分享", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("detail.share")
                    // 源文件缺失时分享面板拿到的是不存在的 URL：各 activity 静默失败
                    // 或产出空内容，与签名按钮禁用所暗示的"文件不可用"状态保持一致
                    .disabled(isSigning || sourceFileMissing)

                    Button(role: .destructive) {
                        // 删除是永久性磁盘操作，加二次确认，与全部清除一致的交互风格
                        showDeleteConfirm = true
                    } label: {
                        Label("删除", systemImage: "trash")
                            .frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(.bordered)
                    .foregroundColor(.red)
                    .disabled(isSigning)
                }
                .buttonBorderShape(.capsule)
            }
        }
    }

    /// Bundle ID 覆盖（手动签名模式）在 startSigning 内取自
    /// AppState.manualSigningBundleIDOverride：开关开启且记录非空时原样传给
    /// 引擎重写包内 CFBundleIdentifier——无兼容性校验、无改写兜底、不自动换
    /// profile（与自动模式同源直出，名字由用户全权决定）。

    /// 一键签名并安装：默认选中的有效证书 + 描述文件（且仍在证书/描述文件列表中）+ AppStorage
    /// installAfterSigning（默认 true，未设置过时按 true 处理）直接签名并安装；
    /// 默认证书/描述文件缺失或无效时退回 SignOptionsView 让用户手动选择。
    /// Bundle ID 覆盖（手动签名模式）在 startSigning 内原样下传——无兼容性
    /// 校验、无改写兜底、不自动换 profile（与自动模式同源，名字由用户全权
    /// 决定；描述文件本身就是用户在「签名选项」里指定的）。
    private func startSigningWithDefaults() {
        // 一键签名前校正默认组合：过期/被删除/Team 不匹配时自动切到最新有效项，
        // 避免用户被退回“签名选项”面板手动挑选（旧证书续期后的常见卡点）。
        _ = appState.ensureValidSigningDefaults(notify: true)
        guard let cert = appState.selectedCertificate, cert.status == .valid,
              let profile = appState.selectedProfile, profile.status == .valid,
              appState.certificates.contains(where: { $0.id == cert.id }),
              appState.profiles.contains(where: { $0.id == profile.id }) else {
            showSignOptions = true
            return
        }
        let installAfter = (UserDefaults.standard.object(forKey: "installAfterSigning") as? Bool) ?? true
        startSigning(certificate: cert, profile: profile, installAfter: installAfter)
    }

    private func startSigning(certificate: CertificateInfo, profile: ProvisioningInfo, installAfter: Bool) {
        isSigning = true
        closeLocked = true
        signProgress = 0
        signPhase = "准备中…"
        elapsedSeconds = 0
        etaSeconds = 0
        lastProgressUpdate = Date.distantPast
        // 重打包里程碑锚点：真实 85%（zsign 回调）到达时刻，用于阶段感知 ETA
        repackStartTime = nil
        // 启动时间显示：每 0.5s 刷新"已用/预计剩余"（进度由 smoother 推进，
        // 时间必须随真实时钟走，不能只依赖进度回调）
        signStartTime = Date()
        startSignTimer()
        signedBundleID = nil
        // Bundle ID 覆盖（手动签名模式）：开关开启且记录非空时原样传给引擎
        // 重写包内 CFBundleIdentifier（主程序与扩展一并）。无兼容性校验、无
        // 兜底改写——与自动模式同源直出；仅字符格式（空格/中文等任何证书都
        // 救不回的非法名）在引擎内 fail-fast 秒级报错，便于用户"改到成功为止"。
        // 覆盖值必须取最新导入记录（id → 源 path → signedPath）：详情页是快照
        // 进入的，直接传 `app` 会拿到编辑前的旧 bundleID（实测：改完名签名，
        // 包里仍是原名）。签名源文件仍用详情页当前指向的那份（从「已签应用」
        // 进入时即签名产物），不强行改回导入源文件——源文件被清理后仍可重签。
        var signingApp = app
        if let fresh = appState.importedApps.first(where: { $0.id == app.id })
            ?? appState.importedApps.first(where: { $0.path == app.path })
            ?? appState.importedApps.first(where: { $0.signedPath == app.path }) {
            signingApp.bundleID = fresh.bundleID
        }
        appState.signApp(signingApp, certificate: certificate, profile: profile,
                         bundleIDOverride: appState.manualSigningBundleIDOverride(signingApp),
                         progress: { progress, phase in
            // 进度节流：变化 ≥1% 或间隔 ≥0.1s 才更新 @State，避免详情页频繁重算
            let now = Date()
            if abs(progress - signProgress) >= 0.01 || now.timeIntervalSince(lastProgressUpdate) >= 0.1 {
                signProgress = progress
                lastProgressUpdate = now
            }
            if !phase.isEmpty {
                signPhase = phase
            }
            // 记录真实 85% 锚点：zsign 只在 85% 回调"重新打包开始"，此后无中间进度。
            // 展示进度由 smoother 蠕动（假值），ETA 不能基于它线性外推，必须用此锚点。
            if progress >= 0.85 && repackStartTime == nil {
                repackStartTime = now
            }
            // 阶段感知 ETA：委托给 ETACalculator
            if progress > 0 {
                if let start = signStartTime {
                    let elapsed = now.timeIntervalSince(start)
                    elapsedSeconds = Int(elapsed)
                    etaSeconds = estimatedRemainingSeconds(progress: progress, elapsed: elapsed, now: now)
                }
            }
        }, completion: { [self] result in
            stopSignTimer()
            switch result {
            case .success(let signedPath):
                isSigning = false
                closeLocked = false
                // 记录签名产物路径，供 liveApp 实时反映“已签名”状态（installedApps 会在回调前由 refreshInstalledApps 刷新）
                signedOutputPath = signedPath
                signedDidInstall = installAfter
                // 直接读签名产物的主 App Bundle ID（轻量：zip 中央目录单条目，毫秒级），
                // 在完成弹窗里展示——改名是否生效当场可见，避免“签完还要自己解包核对”。
                signedBundleID = IPAParser()
                    .lightweightAppInfo(from: URL(fileURLWithPath: signedPath))?
                    .bundleID
                // 归正显示：进度 100% + 阶段"签名完成"（smoother 已归正，但兜底再设一次）
                signProgress = 1.0
                signPhase = "签名完成"
                if let start = signStartTime {
                    elapsedSeconds = Int(Date().timeIntervalSince(start))
                }
                etaSeconds = 0
                if installAfter {
                    do {
                        // “自动回桌面”锚定在 itms-services open 成功之后（主线程回调）：Installer 在后台要先完成服务器 ready 等待（≤5s）+
                        // 0.8s 探测 + manifest 预检才真正 open，若沿用“发起安装即起 1.5s”
                        // 的固定计时，App 会被先到的回桌面动作挂起，后台态 open 被系统忽略，
                        // 表现为“签名完成自动安装”静默失败（与自动一条龙路径
                        // autoSignAndInstallSucceeded 的修法一致）。
                        try appState.installSignedPath(signedPath, certificate: certificate) { [self] result in
                            if case .failure(let error) = result {
                                signedDidInstall = false
                                alertMessage = "签名完成，\(error.localizedDescription)"
                                showAlert = true
                                return
                            }
                            // “未开启自动返回开关不回桌面”“用户手动点确定/返回取消”
                            // 的判断都在 scheduleAutoReturnIfNeeded 内保留
                            showSignedAlert = true
                            scheduleAutoReturnIfNeeded()
                        }
                        // 等系统受理后再显示带“返回”的弹窗，避免准备阶段挂起 DNS-SD。
                        appState.showToast("签名完成，正在准备安装，请保持前台")
                    } catch {
                        signedDidInstall = false
                        alertMessage = "签名完成，\(error.localizedDescription)"
                        showAlert = true
                    }
                } else {
                    // 未自动安装也给出明确反馈（否则静默成功用户不确定是否完成）
                    showSignedAlert = true
                    // 未发起安装时也遵守开关：返回桌面让用户看到已完成的结果
                    scheduleAutoReturnIfNeeded()
                }
            case .failure(let error):
                isSigning = false
                closeLocked = false
                alertMessage = signingFailureMessage(for: error)
                showAlert = true
            }
        })
    }

    /// 启动时间显示定时器：每 0.5s 更新"已用秒数"，并在进度>0 时重算"预计剩余"。
    /// 与 smoother 的进度推进解耦——进度回调只负责推进百分比，这里负责真实时钟。
    private func startSignTimer() {
        stopSignTimer()
        signTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [self] _ in
            guard let start = signStartTime else { return }
            let elapsed = Date().timeIntervalSince(start)
            elapsedSeconds = Int(elapsed)
            // 进度未达 100% 时按阶段感知估算剩余；到达后归零（由 completion 兜底）
            if signProgress > 0 && signProgress < 1.0 {
                etaSeconds = estimatedRemainingSeconds(progress: signProgress, elapsed: elapsed, now: Date())
            } else if signProgress >= 1.0 {
                etaSeconds = 0
            }
        }
    }

    private func stopSignTimer() {
        signTimer?.invalidate()
        signTimer = nil
    }

    /// 阶段感知的预计剩余秒数估算。已抽取到 ETACalculator，保留方法做委托兼容
    private func estimatedRemainingSeconds(progress: Double, elapsed: TimeInterval, now: Date) -> Int {
        ETACalculator.estimatedRemainingSeconds(
            progress: progress,
            elapsed: elapsed,
            now: now,
            repackStartTime: repackStartTime,
            signStartTime: signStartTime
        )
    }

    // MARK: - 签名完成自动返回桌面（设置开关，默认开）

    /// 自动执行“返回”的延迟任务：已发起安装时在 itms-services open 成功回调里调度
    /// （App 此刻仍在前台，open 已被系统受理，延迟的只是回桌面动作），未发起安装时
    /// 在弹窗出现后调度；用户手动点了“确定/返回”即取消。
    /// 防止自动返回与用户手动操作重复触发（返回动作里会重新触发 dismiss，重复执行无害
    /// 但会闪跳，因此用标志位保证只执行一次）。
    @State private var autoReturnWorkItem: DispatchWorkItem?

    private func scheduleAutoReturnIfNeeded() {
        guard appState.autoReturnHomeAfterSigningEnabled() else { return }
        cancelAutoReturnIfNeeded()
        // SwiftUI View 是 struct：不能用 [weak self]（仅适用于 class）。DispatchWorkItem
        // 被 cancel 后不会执行（cancelAutoReturnIfNeeded 已保证），值捕获 self 安全，
        // 且闭包内只读写 @State（nonmutating set），不会产生循环引用。
        let work = DispatchWorkItem { [self] in
            // 弹窗仍在展示且用户未手动操作时自动“返回”
            if showSignedAlert {
                self.performReturnHome()
            }
        }
        autoReturnWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    /// 用户手动点了“确定/返回”（含弹窗消失），取消待执行的自动返回。
    private func cancelAutoReturnIfNeeded() {
        autoReturnWorkItem?.cancel()
        autoReturnWorkItem = nil
    }

    /// 统一“返回”动作：关闭详情页、切回首页 Tab、挂起 App 回桌面（iOS 弹安装确认）。
    private func performReturnHome() {
        cancelAutoReturnIfNeeded()
        showSignedAlert = false
        dismiss()
        appState.selectedTab = 0
        // 挂起 App 回到 iOS 桌面（主屏幕）；App 保留在后台，点图标可恢复
        appState.minimizeToHomeScreen()
    }

    /// 签名完成弹窗文案：附加签名包实际主 App Bundle ID，让改名结果当场可见。
    private var signedAlertMessage: String {
        let base = signedDidInstall ? "签名完成，已发起安装" : "签名完成，未自动安装"
        guard let signedBundleID, !signedBundleID.isEmpty else { return base }
        return base + "\n\n签名包 Bundle ID：\(signedBundleID)"
    }

    /// 当失败原因是“源文件丢失”时，在错误信息后附加一行恢复指引，
    /// 避免用户只看到 zsign 桥接层返回的 "Input file not found" 英文错误。
    /// AppError.signFailed 的 errorDescription 自带"签名失败: "前缀，这里
    /// 识别后不再叠加，避免出现"签名失败: 签名失败: …"的重复读感。
    private func signingFailureMessage(for error: Error) -> String {
        let description = error.localizedDescription
        let base = description.hasPrefix("签名失败: ") ? description : "签名失败: \(description)"
        if description.contains("文件已被删除") || description.contains("Input file not found") || description.contains("源文件") {
            return base + "\n\n该应用的源文件已丢失（可能被清理），请在首页重新导入后再签名。"
        }
        return base
    }
}

struct InstallCertificatePicker: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appState: AppState
    let onConfirm: (CertificateInfo) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section("选择用于安装的证书") {
                    ForEach(appState.certificates) { cert in
                        // 过期证书置灰禁用但不从列表隐藏：用户需要看到“为什么不能选”，
                        // 隐藏会让人误以为证书丢了；选中过期证书发起安装必然被 iOS 拒绝。
                        Button {
                            onConfirm(cert)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading) {
                                HStack(spacing: 6) {
                                    Text(cert.name)
                                        .foregroundColor(cert.status == .expired ? .secondary : .primary)
                                    if cert.status == .expired {
                                        Text("已过期")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundColor(.red)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Capsule().fill(Color.red.opacity(0.12)))
                                    }
                                }
                                // 副标题补充禁用原因（status 由 expireDate 与当前时间比较得出）
                                Text(cert.status == .expired
                                     ? "到期: \(cert.expireDateDescription) · 已过期，无法用于安装"
                                     : "到期: \(cert.expireDateDescription)")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .disabled(cert.status == .expired)
                    }
                }
            }
            .navigationTitle("安装")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") {
                        dismiss()
                    }
                }
            }
        }
    }
}

/// 手动签名模式的 Bundle ID 编辑弹窗（默认关，入口仅在该模式开启时出现）。
/// 名字由用户全权决定：保存门槛只有"非空"；输入是否装得上的裁决完全不设卡
/// （自动模式零改写保持原包名照样装机成功，证明签名层预判无意义），非法
/// 字符（空格/中文等必然连不了机的名字）在签名时由引擎 fail-fast 秒级报错。
/// 修改只落本机记录，包内重写在下次签名时发生（主程序与扩展一并）。
struct BundleIDEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appState: AppState
    let app: AppInfo

    @State private var draft = ""
    @State private var saveError: String?
    /// 磁盘上该 IPA 文件内真实的 CFBundleIdentifier（包内当前值）。
    /// 与记录值分开：手动改名只改记录，包内值要等下次签名才重写；编辑器必须
    /// 展示真实包内值，否则改过一次后「原值」会变成用户自己改的名字（误导）。
    /// nil = 读取失败（仅省略展示，不阻断编辑）。
    @State private var packageBundleID: String?

    private var trimmedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 字符白名单提示（纯信息展示，不拦截保存：非法字符由签名环节的引擎
    /// fail-fast 校验给出精确原因；放这里仅让用户提前看到"这样改签不成"）
    private var formatWarning: String? {
        ProvisioningInfo.bundleIDFormatError(trimmedDraft)
    }

    /// 允许保存的条件：输入非空即可直接保存（空 = 等效取消）
    private var canSave: Bool {
        !trimmedDraft.isEmpty
    }

    /// 说明文案：包内真实值与本机记录分开标注。包内值读取失败时只省略该行，
    /// 不阻断编辑（轻量解析失败不影响保存/签名链路）。
    private var footerText: String {
        var lines = [
            "仅修改本机记录；包内 Bundle ID 在下次点击「开始签名」时被重写（主程序与扩展一并修改）。签名包会以新 ID 安装为独立应用，不会覆盖已安装的原应用。"
        ]
        if let packageBundleID, !packageBundleID.isEmpty {
            lines.append("包内当前 Bundle ID：\(packageBundleID)")
        }
        if !app.bundleID.isEmpty {
            lines.append("本机记录：\(app.bundleID)")
        }
        return lines.joined(separator: "\n")
    }

    /// 轻量读取包内真实 Bundle ID（zip 中央目录单条目，毫秒级）。放后台队列
    /// 避免个别情况下中央目录扫描阻塞弹窗首帧；失败保持 nil，仅少一行展示。
    private func loadPackageBundleID() {
        guard packageBundleID == nil else { return }
        let path = app.path
        DispatchQueue.global(qos: .userInitiated).async {
            let bundleID = IPAParser()
                .lightweightAppInfo(from: URL(fileURLWithPath: path))?
                .bundleID
            DispatchQueue.main.async {
                packageBundleID = bundleID
            }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("com.example.myapp", text: $draft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.asciiCapable)
                        // 弹窗再次出现时草稿始终对齐当前记录值（保存失败重开兜底）
                        .onAppear { if draft.isEmpty { draft = app.bundleID } }
                } header: {
                    Text("新的 Bundle ID")
                } footer: {
                    Text(footerText)
                }

                // 记录值与包内真实值不一致时提供一键恢复：改过多次后「原值」
                // 已不可追溯，包内 Info.plist 才是签名真正会基于的那份文件。
                if let packageBundleID, !packageBundleID.isEmpty,
                   packageBundleID != trimmedDraft {
                    Section {
                        Button {
                            draft = packageBundleID
                        } label: {
                            Label("恢复为包内当前值", systemImage: "arrow.uturn.backward")
                                .font(.subheadline)
                        }
                    } footer: {
                        Text("将输入框改回该 IPA 文件内真实的 Bundle ID（\(packageBundleID)），保存后本机记录同步恢复一致。")
                    }
                }

                if let formatWarning {
                    Section {
                        Label(formatWarning, systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .foregroundColor(.red)
                        Text("此提示不拦保存；非法字符的名字在签名时会被拦下并说明原因")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .navigationTitle("修改 Bundle ID")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear(perform: loadPackageBundleID)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("保存") {
                        save()
                    }
                    .disabled(!canSave)
                }
            }
            .alert("保存失败", isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(saveError ?? "")
            }
        }
    }

    private func save() {
        let newID = trimmedDraft
        // 未发生变化：视为无操作，直接关闭（避免记一条无意义的修改日志）
        guard newID != app.bundleID else {
            dismiss()
            return
        }
        if appState.updateImportedAppBundleID(id: app.id, path: app.path, newBundleID: newID) {
            AppState.shared.showToast("Bundle ID 已更新，签名时按这个名字重写包名")
            dismiss()
        } else {
            saveError = "未找到对应的导入记录，无法保存修改（请从首页/待签名列表进入该应用后重试）"
        }
    }
}

struct SignOptionsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appState: AppState
    let onConfirm: (CertificateInfo, ProvisioningInfo, Bool) -> Void

    @State private var selectedCert: CertificateInfo?
    @State private var selectedProfile: ProvisioningInfo?
    @AppStorage("installAfterSigning") private var installAfterSigning = true

    private var hasTeamMismatch: Bool {
        guard let cert = selectedCert, let profile = selectedProfile,
              !cert.teamID.isEmpty, !profile.teamID.isEmpty else { return false }
        return cert.teamID != profile.teamID
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("签名后自动安装", isOn: $installAfterSigning)
                } footer: {
                    Text("开启后签名完成会自动调用安装")
                }

                Section("选择证书") {
                    if appState.certificates.isEmpty {
                        Text("还没有证书，请先在「设置 → 证书管理」导入 P12 或 ZIP 证书包")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(appState.certificates) { cert in
                            let expired = cert.status == .expired
                            Button {
                                selectedCert = cert
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(cert.name)
                                                .foregroundColor(expired ? .secondary : .primary)
                                            if expired {
                                                expiredBadge
                                            }
                                        }
                                        Text(subtitle(expiry: cert.expireDateDescription, teamID: cert.teamID, expired: expired))
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    if selectedCert?.id == cert.id {
                                        Image(systemName: "checkmark")
                                            .foregroundColor(.accentColor)
                                    }
                                }
                            }
                            .disabled(expired)
                        }
                    }
                }

                Section {
                    if appState.profiles.isEmpty {
                        Text("还没有描述文件，请先在「设置 → 证书管理」导入描述文件或 ZIP 证书包")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(appState.profiles) { profile in
                            let expired = profile.status == .expired
                            Button {
                                selectedProfile = profile
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(profile.name)
                                                .foregroundColor(expired ? .secondary : .primary)
                                            if expired {
                                                expiredBadge
                                            }
                                        }
                                        Text(subtitle(expiry: profile.expireDateDescription, teamID: profile.teamID, expired: expired))
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    if selectedProfile?.id == profile.id {
                                        Image(systemName: "checkmark")
                                            .foregroundColor(.accentColor)
                                    }
                                }
                            }
                            .disabled(expired)
                        }
                    }
                } header: {
                    Text("选择描述文件")
                } footer: {
                    if hasTeamMismatch, let cert = selectedCert, let profile = selectedProfile {
                        Text("所选证书（Team \(cert.teamID)）与描述文件（Team \(profile.teamID)）不属于同一开发团队，请更换匹配的组合。")
                            .foregroundColor(.red)
                    }
                }
            }
            .navigationTitle("签名选项")
            .navigationBarTitleDisplayMode(.inline)
            // 打开弹窗时，若尚未手动选择，则默认勾选 AppState 中自动选中的默认证书/描述文件（存在且有效时）
            .onAppear {
                if selectedCert == nil,
                   let cert = appState.selectedCertificate,
                   cert.status == .valid,
                   appState.certificates.contains(where: { $0.id == cert.id }) {
                    selectedCert = cert
                }
                if selectedProfile == nil,
                   let profile = appState.selectedProfile,
                   profile.status == .valid,
                   appState.profiles.contains(where: { $0.id == profile.id }) {
                    selectedProfile = profile
                }
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("开始签名") {
                        if let cert = selectedCert, let profile = selectedProfile {
                            onConfirm(cert, profile, installAfterSigning)
                            dismiss()
                        }
                    }
                    .disabled(selectedCert == nil || selectedProfile == nil || hasTeamMismatch)
                }
            }
        }
    }

    private var expiredBadge: some View {
        Text("已过期")
            .font(.caption2.weight(.semibold))
            .foregroundColor(.red)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.red.opacity(0.12)))
    }

    private func subtitle(expiry: String, teamID: String, expired: Bool) -> String {
        var parts = ["到期: \(expiry)"]
        if !teamID.isEmpty {
            parts.append("Team: \(teamID)")
        }
        if expired {
            parts.append("已过期，无法用于签名")
        }
        return parts.joined(separator: " · ")
    }
}
