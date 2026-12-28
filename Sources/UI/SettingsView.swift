import SwiftUI

struct SettingsView: View {
    @State private var showAbout = false
    /// 诊断报告临时文件（写入成功后再赋值为非 nil，触发分享 sheet）
    @State private var shareItem: ShareItem?
    /// 诊断报告写入失败时的错误提示
    @State private var reportError: String?
    /// 导入/下载完成后自动签名并安装（默认开）
    @AppStorage("setting_auto_sign_and_install") private var autoSignAndInstall = true
    /// 签名完成后自动返回桌面（默认开）
    @AppStorage("setting_auto_return_home") private var autoReturnHomeAfterSigning = true
    /// 手动签名模式（默认关）：开启后允许在应用详情修改 Bundle ID（签名时生效），
    /// 且自动签名安装一条龙暂停，导入后改为打开详情页手动签名
    @AppStorage(InstallDNS.key) private var independentDNS = false
    @AppStorage(Installer.localOnlyKey) private var localOnly = false
    @AppStorage("setting_manual_signing_mode") private var manualSigningMode = false

    @State private var profileResult: (String, String)?
    @State private var checkingProfiles = false
    @State private var preparingTLS = false
    @State private var confirmClear = false

    var body: some View {
        NavigationStack {
            CertificateSettingsList {
                Section {
                    aboutRow
                } footer: {
                    Text("签名在本机完成，证书和私钥保存在系统钥匙串中。")
                }

                Section {
                    Toggle(isOn: $manualSigningMode) {
                        rowLabel("手动签名模式", icon: "pencil", tint: .orange)
                    }
                    .accessibilityIdentifier("settings.manual")
                    Toggle(isOn: $autoSignAndInstall) {
                        rowLabel("导入后自动签名", icon: "bolt.fill", tint: .green)
                    }
                    .accessibilityIdentifier("settings.auto")
                    Toggle(isOn: $autoReturnHomeAfterSigning) {
                        rowLabel("签名后自动返回桌面", icon: "house.fill", tint: .indigo)
                    }
                    .accessibilityIdentifier("settings.home")
                    Toggle(isOn: $localOnly) {
                        rowLabel("仅本机安装（实验）", icon: "iphone", tint: .teal)
                    }
                    .accessibilityIdentifier("settings.localOnly")
                    .onChange(of: localOnly) { enabled in
                        profileResult = nil
                        if !enabled { independentDNS = false }
                        InstallDNS.refresh()
                    }
                    if localOnly {
                        Toggle(isOn: $independentDNS) {
                            rowLabel("独立 DNS（实验）", icon: "network", tint: .teal)
                        }
                        .padding(.leading, 20)
                        .accessibilityIdentifier("settings.independentDNS")
                        .onChange(of: independentDNS) { _ in profileResult = nil; InstallDNS.refresh() }
                        Button(action: exportTLSProfile) {
                            rowLabel(preparingTLS ? "正在准备…" : "导出本机 HTTPS 描述文件",
                                     icon: "lock.shield", tint: .teal)
                        }
                        .disabled(preparingTLS)
                        .accessibilityIdentifier("settings.exportTLS")
                        if independentDNS {
                            Button(action: exportDNSProfile) {
                                rowLabel("导出独立 DNS 描述文件", icon: "doc.badge.gearshape", tint: .teal)
                            }
                            .disabled(preparingTLS)
                            .accessibilityIdentifier("settings.exportDNS")
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text("HTTPS · " + (profileResult?.0 ?? "待检查"))
                            Text("独立 DNS · " + (independentDNS ? profileResult?.1 ?? "待检查" : "未启用"))
                            Button(checkingProfiles ? "正在检查…" : "重新检查") {
                                checkingProfiles = true
                                profileResult = nil
                                let dns = independentDNS
                                DispatchQueue.global(qos: .utility).async {
                                    let status = LoopbackTLS.profileStatus(dns: dns)
                                    ExternalDeliveryJournal.record("HTTPS " + status.0 + "，独立 DNS " + status.1)
                                    DispatchQueue.main.async {
                                        if localOnly && independentDNS == dns { profileResult = status }
                                        checkingProfiles = false
                                    }
                                }
                            }
                            .buttonStyle(.borderless)
                            .disabled(checkingProfiles || preparingTLS)
                            .accessibilityIdentifier("settings.checkProfiles")
                        }
                        .font(.subheadline)
                        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                            profileResult = nil
                        }
                    }
                } header: {
                    Text("签名与安装")
                } footer: {
                    if localOnly && independentDNS {
                        Text("已信任 229 的 DNS Test CA 可直接沿用。可沿用 230 的独立 DNS 描述文件，在系统设置 → 通用 → VPN 与设备管理 → DNS 选 IPA GaN Local DNS。解析失败时尝试注册仅本机可见的安装域名，最长 90 秒。检查会查询随机子域，可能联网。仅匹配安装域名及子域，飞行模式下能否使用需实测。关闭实验不会移除系统配置，切回 Loon 前请移除独立 DNS 描述文件。")
                    }
                    Text(localOnly
                         ? "清单使用 ipa-gan.backloop.dev 回环域名，DNS 查询可能联网。IPA 留在本机。\n① 先移除旧的 IPA GaN HTTPS 或 Localhost 实验描述文件。将新版导出到「文件」并打开，前往系统设置安装描述文件。\n② 在通用 → 关于本机 → 证书信任设置中信任 IPA GaN DNS Test CA。\n根证书信任影响全系统。仅安装本机生成的文件，测试后请在通用 → VPN 与设备管理中移除。证书有效期 30 天。"
                         : "默认联网获取安装清单，IPA 留在本机。")
                    Text(manualSigningMode
                         ? "手动模式下可在应用详情修改 Bundle ID。自动签名已暂停，关闭手动模式后恢复所选设置。"
                         : "开启自动签名后，导入或下载完成时将自动签名并发起安装。使用手动模式可修改 Bundle ID。")
                }

                Section {
                    Button(action: prepareReportForSharing) {
                        rowLabel("导出诊断报告", icon: "square.and.arrow.up", tint: .blue)
                    }
                    .accessibilityIdentifier("settings.export")
                    Button {
                        confirmClear = true
                    } label: {
                        rowLabel("清除诊断缓存", icon: "trash.fill", tint: .red)
                    }
                    .accessibilityIdentifier("settings.clear")
                    .confirmationDialog("清除诊断缓存？", isPresented: $confirmClear, titleVisibility: .visible) {
                        Button("清除缓存", role: .destructive, action: clearDiagnosticCaches)
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("将清空投递日志、失败记录和最近的诊断报告。应用和证书会保留。")
                    }
                } header: {
                    Text("诊断与反馈")
                } footer: {
                    Text("报告包含导入、下载、签名和安装时的错误记录。")
                }
            }
            .navigationTitle("设置")
            .alert("IPA GaN", isPresented: $showAbout) {
                Button("确定", role: .cancel) {}
            } message: {
                Text("本地 IPA 签名与管理工具\n版本 \(Self.currentVersion)\n所有签名均在设备本地完成，不上传任何文件")
            }
            // 诊断报告写入失败提示（与分享 sheet 分开，避免相互覆盖）
            .alert("提示", isPresented: Binding(get: { reportError != nil }, set: { if !$0 { reportError = nil } })) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(reportError ?? "")
            }
            // 用 sheet(item:) 绑定 URL，避免旧实现“isPresented + sheet 内 if let”的时序问题：
            // 之前表现为“第一次点击分享是空白的，要返回再点才弹出”。
            .sheet(item: $shareItem) { item in
                ShareSheet(items: [item.url])
            }
        }
    }

    private func exportDNSProfile() {
        preparingTLS = true
        Task {
            defer { preparingTLS = false }
            do {
                let url = try await Task.detached(priority: .userInitiated) {
                    let identity = try LoopbackTLS.load().identity()
                    try InstallDNS.shared.start(identity)
                    let file = FileManager.default.temporaryDirectory.appendingPathComponent("IPA-GaN-Local-DNS.mobileconfig")
                    try InstallDNS.profile().write(to: file, options: .atomic)
                    return file
                }.value
                if independentDNS && localOnly { shareItem = ShareItem(url: url) }
                else { InstallDNS.refresh() }
            } catch {
                reportError = error.localizedDescription
            }
        }
    }

    private func exportTLSProfile() {
        preparingTLS = true
        Task {
            defer { preparingTLS = false }
            do {
                let url = try await Task.detached(priority: .userInitiated) {
                    let data = try LoopbackTLS.load(provision: true).profile()
                    let file = FileManager.default.temporaryDirectory.appendingPathComponent("IPA-GaN-DNS-Test.mobileconfig")
                    try data.write(to: file, options: .atomic)
                    return file
                }.value
                shareItem = ShareItem(url: url)
            } catch {
                reportError = error.localizedDescription
            }
        }
    }

    private var aboutRow: some View {
        Button {
            showAbout = true
        } label: {
            HStack(spacing: 14) {
                BrandMark(size: 56)
                VStack(alignment: .leading, spacing: 4) {
                    Text("关于 IPA GaN")
                        .font(.headline)
                    Text("版本 \(Self.currentVersion)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("关于 IPA GaN")
        .accessibilityValue(Self.currentVersion)
        .accessibilityIdentifier("settings.about")
    }

    private func rowLabel(_ title: String, icon: String, tint: Color) -> some View {
        Label {
            Text(title)
                .foregroundStyle(Color.primary)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(tint.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .accessibilityHidden(true)
        }
        .padding(.vertical, 3)
    }

    /// 当前安装包的真实版本号（读 Info.plist 的 CFBundleShortVersionString + CFBundleVersion，
    /// 与诊断报告头部显示的版本一致，避免用户误以为一直是 1.0）。
    private static var currentVersion: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(short) (构建 \(build))"
    }

    /// 把诊断报告写入临时 .txt 文件再分享（直接分享 String 时，
    /// 系统"存储到文件"会保存成 NSKeyedArchiver 二进制 plist，无法阅读）。
    /// 每次导出先删除上一次的临时报告：旧实现每次新建带时间戳的文件且从不删除，
    /// 多次导出会在 tmp 目录无限堆积。
    private static var lastReportURL: URL?

    private func prepareReportForSharing() {
        let report = Logger.diagnosticsReport()
        if let last = Self.lastReportURL {
            try? FileManager.default.removeItem(at: last)
        }
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("IPA-GaN-诊断报告-\(Int(Date().timeIntervalSince1970)).txt")
        do {
            try report.write(to: tempURL, atomically: true, encoding: .utf8)
            Self.lastReportURL = tempURL
            // 写成功后赋值为非 nil 才弹 sheet，避免分享空内容
            shareItem = ShareItem(url: tempURL)
        } catch {
            Logger.error("诊断报告写入失败: \(error.localizedDescription)")
            reportError = "诊断报告生成失败: \(error.localizedDescription)"
        }
    }

    /// 清除诊断缓存：投递日志（含扩展吞入记录）、失败专区（内存+持久化）、
    /// 最近日志缓冲、已导出的临时报告文件。让下一轮排查从干净状态开始，
    /// 不会被历史噪音淹没。
    private func clearDiagnosticCaches() {
        ExternalDeliveryJournal.clear()
        Logger.clearAll()
        if let last = Self.lastReportURL {
            try? FileManager.default.removeItem(at: last)
            Self.lastReportURL = nil
        }
        reportError = nil
        AppState.shared.showToast("诊断缓存已清空")
    }
}

/// 包装 URL 使其满足 Identifiable，供 .sheet(item:) 绑定。
private struct ShareItem: Identifiable {
    let id = UUID()
    let url: URL
}
