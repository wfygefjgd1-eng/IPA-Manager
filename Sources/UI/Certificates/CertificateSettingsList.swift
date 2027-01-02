import SwiftUI
import UniformTypeIdentifiers

/// 续期后旧证书可以继续保留。只要还有有效证书，默认收起管理区。
struct CertificateAvailability: Equatable {
    let validCount: Int
    let nextExpiry: Date?
    let description: String
    var needsAttention: Bool { validCount == 0 }

    init(_ certificates: [CertificateInfo], at date: Date = Date()) {
        let expirations = certificates.compactMap(\.expireDate)
        let valid = expirations.filter { $0 > date }
        validCount = valid.count
        nextExpiry = valid.min()
        if certificates.isEmpty {
            description = "尚未导入证书"
        } else if valid.isEmpty {
            description = expirations.count == certificates.count ? "证书已过期，请重新导入" : "暂无有效证书"
        } else {
            let expired = expirations.count - valid.count
            description = expired > 0 ? "\(valid.count) 张有效 · \(expired) 张已过期" : "\(valid.count) 张有效"
        }
    }
}

private let certificateDateFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter
}()

/// 整个设置页共用一张列表，避免嵌套滚动。文件选择和密码弹窗挂在列表上，
/// 即使导入完成后证书区收起，仍然可以完成弹窗收尾和临时文件清理。
struct CertificateSettingsList<Preferences: View>: View {
    @ViewBuilder let preferences: () -> Preferences
    @EnvironmentObject private var appState: AppState
    @Environment(\.scenePhase) private var scenePhase
    @State private var manualExpansion: Bool?
    @State private var referenceDate = Date()
    @State private var isVisible = false
    @State private var showImporter = false
    @State private var pendingImportURL: URL?
    @State private var managedPendingP12: URL?
    @State private var pendingExtractDir: URL?
    @State private var showPasswordSheet = false
    @State private var showAlert = false
    @State private var repairTarget: CertificateInfo?
    @State private var repairPassword = ""
    @State private var showRepair = false
    @State private var checkingCredentials = false
    @State private var alertMessage = ""
    @State private var isImporting = false
    /// 导入目标：nil = 底部「一键导入证书」全类型；.certificate / .profile = 对应空态框点击直达
    @State private var importTarget: ImportTarget?

    /// 空态点击要打开的文档类型范围（证书/描述文件可区分直达）
    enum ImportTarget {
        case certificate
        case profile
    }

    private let certificateAnchor = "settings.certificates"

    var body: some View {
        let availability = CertificateAvailability(appState.certificates, at: referenceDate)
        let expanded = manualExpansion ?? availability.needsAttention
        ScrollViewReader { proxy in
            List {
                preferences()
                Section {
                    disclosure(availability, expanded: expanded) {
                        manualExpansion = !expanded
                        if !expanded { scrollToCertificates(proxy) }
                    }
                    .id(certificateAnchor)
                }
                if expanded {
                    certificatesSection
                    profilesSection
                    Section {
                        importButton
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .onAppear {
                isVisible = true
                referenceDate = Date()
                revealIfRequested(proxy)
            }
            .onDisappear {
                isVisible = false
                if appState.selectedTab != AppState.settingsTab { manualExpansion = nil }
            }
            .onChange(of: appState.certificateSettingsRequested) { _ in
                if isVisible { revealIfRequested(proxy) }
            }
            .onChange(of: scenePhase) { phase in
                if phase == .active { referenceDate = Date() }
            }
            .onChange(of: availability.needsAttention) { _ in
                manualExpansion = nil
            }
            .task(id: availability.nextExpiry) {
                // 只在临近失效时唤醒，避免轮询或需要退出设置才能更新状态。
                guard let expiry = availability.nextExpiry else { return }
                do {
                    try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow)))
                    referenceDate = Date()
                } catch { return }
            }
            .sheet(isPresented: $showImporter, onDismiss: {
                // p12 选中后先让 picker sheet 完整 dismiss，再在 onDismiss 里弹密码框。
                // 旧实现在 picker 回调（正在 dismiss）里立刻 present 密码框，
                // UIKit 对同一 presenter 的"边 dismiss 边 present"会间歇性丢弃新弹窗。
                if pendingImportURL != nil {
                    showPasswordSheet = true
                }
            }) {
                // 按导入目标限定文件类型：证书空态只选 p12/pfx/zip，描述文件空态只选 mobileprovision/zip；
                // 底部「一键导入证书」全类型（zip/p12/pfx/mobileprovision）
                DocumentPicker(
                    onPick: { url in
                        showImporter = false
                        handleImportedFile(url)
                    },
                    contentTypes: pickerContentTypes(for: importTarget),
                    // 取消接管：系统取消路径不会收起本 sheet，显式复位（与首页同源修复）
                    onCancel: { showImporter = false }
                )
            }
            .sheet(isPresented: $showPasswordSheet, onDismiss: {
                // 兜底清理：下滑手势关闭等未走 onImport/onCancel 的关闭路径，
                // 托管 P12 与解压目录若仍在，必须清理（明文私钥不得常驻 Documents）
                cleanupPendingCertImport()
            }) {
                PasswordPromptView(
                    importURL: pendingImportURL,
                    onImport: { cert in
                        appState.addCertificate(cert)
                        // 证书已导入 Keychain：删除 Documents 中的 P12 明文副本与解压目录，
                        // 避免私钥材料明文常驻（iTunes 文件共享/备份可导出）
                        cleanupPendingCertImport()
                    },
                    onCancel: {
                        // 用户取消密码输入：同样清理托管 P12 与解压目录，避免明文私钥常驻
                        cleanupPendingCertImport()
                    }
                )
            }
            .alert("修复证书密码", isPresented: $showRepair) {
                SecureField("原 P12 密码", text: $repairPassword)
                Button("取消", role: .cancel) { repairPassword = ""; repairTarget = nil }
                Button("验证并保存") {
                    if let target = repairTarget { inspectCredentials(target, password: repairPassword) }
                    repairPassword = ""
                    repairTarget = nil
                }
                .disabled(repairPassword.isEmpty)
            } message: {
                Text("仅在本机校验，密码匹配后写入钥匙串。")
            }
            .alert("提示", isPresented: $showAlert) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(alertMessage)
            }
            .overlay {
                if isImporting {
                    ProgressView("正在导入...")
                        .padding()
                        .background(Color(.secondarySystemBackground))
                        .cornerRadius(12)
                }
            }
        }
    }

    private func revealIfRequested(_ proxy: ScrollViewProxy) {
        guard appState.certificateSettingsRequested else { return }
        appState.certificateSettingsRequested = false
        manualExpansion = true
        scrollToCertificates(proxy)
    }

    private func scrollToCertificates(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.async {
            proxy.scrollTo(certificateAnchor, anchor: .top)
        }
    }

    private func disclosure(_ availability: CertificateAvailability, expanded: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "key.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(Color.indigo.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text("证书管理").font(.headline)
                    Text(availability.description)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("证书管理，\(availability.description)")
        .accessibilityValue(expanded ? "已展开" : "已收起")
        .accessibilityIdentifier(certificateAnchor)
    }

    private var certificatesSection: some View {
        Section {
            if appState.certificates.isEmpty {
                emptyCard(
                    icon: "key.fill",
                    tint: .indigo,
                    title: "导入企业证书",
                    subtitle: "支持 P12、PFX 或 ZIP"
                ) {
                    // 无证书：点击空态框直达「选择企业证书」
                    importTarget = .certificate
                    showImporter = true
                }
                .disabled(isImporting)
                .accessibilityIdentifier("certificates.add")
            } else {
                ForEach(appState.certificates) { certificate in
                    VStack(alignment: .leading, spacing: 4) {
                        certificateRow(certificate)
                        HStack(spacing: 22) {
                            Button("检查凭据") { inspectCredentials(certificate) }
                                .accessibilityIdentifier("certificates.check")
                            if certificate.isPasswordProtected {
                                Button("修复密码") {
                                    repairTarget = certificate
                                    repairPassword = ""
                                    showRepair = true
                                }
                            }
                        }
                        .font(.subheadline)
                        .buttonStyle(.borderless)
                        .disabled(checkingCredentials || isImporting)
                        .frame(minHeight: 44)
                    }
                }
                .onDelete { indexSet in
                    // 快照待删证书再统一删除，避免循环内数组缩短导致删错/越界
                    let toDelete = indexSet.compactMap { index -> CertificateInfo? in
                        guard index < appState.certificates.count else { return nil }
                        return appState.certificates[index]
                    }
                    for certificate in toDelete {
                        appState.removeCertificate(certificate)
                    }
                }
            }
        } header: {
            sectionHeader("企业证书", isEmpty: appState.certificates.isEmpty)
        }
    }

    private var profilesSection: some View {
        Section {
            if appState.profiles.isEmpty {
                emptyCard(
                    icon: "doc.badge.gearshape",
                    tint: .blue,
                    title: "导入描述文件",
                    subtitle: "支持 mobileprovision 或 ZIP"
                ) {
                    // 无描述文件：点击空态框直达「选择描述文件」
                    importTarget = .profile
                    showImporter = true
                }
                .disabled(isImporting)
                .accessibilityIdentifier("certificates.profile")
            } else {
                ForEach(appState.profiles) { profile in
                    profileRow(profile)
                }
                .onDelete { indexSet in
                    // 快照待删描述文件再统一删除，避免循环内数组缩短导致删错/越界
                    let toDelete = indexSet.compactMap { index -> ProvisioningInfo? in
                        guard index < appState.profiles.count else { return nil }
                        return appState.profiles[index]
                    }
                    for profile in toDelete {
                        appState.removeProfile(profile)
                    }
                }
            }
        } header: {
            sectionHeader("描述文件", isEmpty: appState.profiles.isEmpty)
        }
    }

    private var importButton: some View {
        Button {
            importTarget = nil
            showImporter = true
        } label: {
            Label("一键导入证书", systemImage: "square.and.arrow.down")
                .font(.headline)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .disabled(isImporting)
        .accessibilityIdentifier("certificates.import")
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 2)
    }

    /// 文档选择器按导入目标限定类型：证书 → p12/pfx/zip；描述文件 → mobileprovision/zip；全类型 → 所有
    private func pickerContentTypes(for target: ImportTarget?) -> [UTType]? {
        switch target {
        case .certificate:
            return [.p12Type, .zip]
        case .profile:
            return [.mobileprovisionType, .zip]
        case nil:
            return nil
        }
    }

    private func sectionHeader(_ title: String, isEmpty: Bool) -> some View {
        HStack {
            Text(title)
            if !isEmpty {
                Spacer()
                Text("点按设为默认")
            }
        }
        .textCase(nil)
    }

    private func emptyCard(
        icon: String,
        tint: Color,
        title: String,
        subtitle: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: 44, height: 44)
                    .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.headline)
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "plus.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint(subtitle)
    }

    private func inspectCredentials(_ certificate: CertificateInfo, password: String? = nil) {
        checkingCredentials = true
        SigningEngine.zsignQueue.async {
            let result = Result { try CertificateManager.shared.checkCredentials(certificate, repairPassword: password) }
            DispatchQueue.main.async {
                checkingCredentials = false
                guard let index = appState.certificates.firstIndex(where: { $0.id == certificate.id }) else { return }
                switch result {
                case .success(let updated):
                    if updated != certificate {
                        appState.certificates[index] = updated
                        if appState.selectedCertificate?.id == updated.id { appState.selectedCertificate = updated }
                        appState.saveState()
                    }
                    alertMessage = password == nil
                        ? "本机证书和所需密码可读取。未检查在线吊销或设备授权状态。"
                        : "密码已修复并验证，可以重新签名。"
                case .failure(let error):
                    alertMessage = error.localizedDescription
                }
                showAlert = true
            }
        }
    }

    private func certificateRow(_ certificate: CertificateInfo) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "key.fill")
                .font(.system(size: 20, weight: .regular))
                .foregroundColor(certificate.status == .valid ? .green.opacity(0.75) : (certificate.status == .expired ? .red.opacity(0.75) : .secondary))
                .frame(width: 44, height: 44)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill((certificate.status == .valid ? Color.green : (certificate.status == .expired ? Color.red : Color.secondary)).opacity(0.07))
                )

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(certificate.name.isEmpty ? "未命名证书" : certificate.name)
                        .font(.headline)
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    if appState.selectedCertificate?.id == certificate.id {
                        Text("默认")
                            .fixedSize()
                            .font(.caption.weight(.medium))
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.primary.opacity(0.07)))
                    }
                }

                if !certificate.organization.isEmpty || !certificate.commonName.isEmpty {
                    Label(
                        certificate.organization.isEmpty ? certificate.commonName : certificate.organization,
                        systemImage: "building.2"
                    )
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                }

                Label("Team ID：\(certificate.teamID.isEmpty ? "未知" : certificate.teamID)", systemImage: "number")
                    .font(.caption)
                    .foregroundColor(.secondary)

                HStack(spacing: 6) {
                    Label(dateSpanText(certificate.startDate, certificate.expireDate), systemImage: "calendar")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    statusChip(certificate.statusDescription, isGood: certificate.status != .expired, expired: certificate.status == .expired)
                }
            }

            Spacer(minLength: 4)
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("点按设为默认")
        // 点按设为默认证书：续期换证后用户无需先删除旧证书。旧实现是纯展示卡片，
        // 自动签名却提示“请先在证书页设置默认证书”——提示指向一个不存在的操作，
        // 用户只能靠“删掉旧证书重导”绕路（正是“无法验证其完整性”的现场）。
        .contentShape(Rectangle())
        .onTapGesture {
            guard certificate.status == .valid else {
                appState.showToast("「\(certificate.name)」已过期，无法设为默认证书")
                return
            }
            guard appState.selectedCertificate?.id != certificate.id else { return }
            appState.selectDefaultCertificate(certificate)
            appState.showToast("已设为默认证书：\(certificate.name)")
        }
    }

    private func profileRow(_ profile: ProvisioningInfo) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "doc.badge.gearshape")
                .font(.system(size: 20, weight: .regular))
                .foregroundColor(profile.status == .valid ? .blue.opacity(0.75) : (profile.status == .expired ? .red.opacity(0.75) : .secondary))
                .frame(width: 44, height: 44)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill((profile.status == .valid ? Color.blue : (profile.status == .expired ? Color.red : Color.secondary)).opacity(0.07))
                )

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(profile.name.isEmpty ? "未命名描述文件" : profile.name)
                        .font(.headline)
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    if appState.selectedProfile?.uuid == profile.uuid {
                        Text("默认")
                            .fixedSize()
                            .font(.caption.weight(.medium))
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.primary.opacity(0.07)))
                    }
                }

                Label("Bundle ID：\(profile.bundleID.isEmpty ? "未知" : profile.bundleID)", systemImage: "app.badge")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)

                if !profile.teamID.isEmpty {
                    Label("Team ID：\(profile.teamID)", systemImage: "number")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Label(deviceScopeText(profile), systemImage: "iphone")
                    .font(.caption)
                    .foregroundColor(.secondary)

                HStack(spacing: 6) {
                    Label(dateSpanText(profile.createdAt, profile.expireDate), systemImage: "calendar")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    statusChip(profile.statusDescription, isGood: profile.status != .expired, expired: profile.status == .expired)
                }
            }

            Spacer(minLength: 4)
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("点按设为默认")
        // 点按设为默认描述文件（仅有效项）；Team 与默认证书不一致时
        // selectDefaultProfile 会自动换到同 Team 的最新有效证书。
        .contentShape(Rectangle())
        .onTapGesture {
            guard profile.status == .valid else {
                appState.showToast("「\(profile.name)」已过期，无法设为默认描述文件")
                return
            }
            guard appState.selectedProfile?.uuid != profile.uuid else { return }
            appState.selectDefaultProfile(profile)
            appState.showToast("已设为默认描述文件：\(profile.name)")
        }
    }

    private func dateSpanText(_ start: Date?, _ end: Date?) -> String {
        let f = certificateDateFormatter
        let startText = start.map { f.string(from: $0) } ?? "未知"
        let endText = end.map { f.string(from: $0) } ?? "未知"
        return "\(startText) ~ \(endText)"
    }

    /// 描述文件的设备范围：非空为限定设备数量，否则为企业分发通配
    private func deviceScopeText(_ profile: ProvisioningInfo) -> String {
        if profile.provisionedDevices.isEmpty {
            return "不限设备（企业 / 通配）"
        }
        return "限定 \(profile.provisionedDevices.count) 台设备"
    }

    /// 状态胶囊：有效/无效统一浅色圆角底，颜色极淡、低调
    private func statusChip(_ text: String, isGood: Bool, expired: Bool) -> some View {
        Text(text)
            .font(.caption.weight(.medium))
            .foregroundColor(expired ? .red.opacity(0.75) : (isGood ? .green.opacity(0.75) : .secondary))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule().fill((expired ? Color.red : (isGood ? Color.green : Color.secondary)).opacity(0.07))
            )
    }

    private func handleImportedFile(_ url: URL) {
        // 导入进行中忽略新导入：三个入口（底部按钮 + 两个空态卡）的 disabled 之外的
        // 双保险。并发导入会让后完成的一路覆盖 managedPendingP12/pendingExtractDir，
        // 先完成那一路的明文 P12 副本与解压目录永远清不掉（私钥材料残留 Documents），
        // 且兜底清扫会误删另一路正在使用的解压目录。
        guard !isImporting else {
            Logger.warning("证书导入进行中，忽略新导入: \(url.lastPathComponent)")
            return
        }
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "zip":
            importBundle(url)
        case "p12", "pfx":
            // 只记录待导入 URL；密码框在 picker sheet 的 onDismiss 里弹出（避免
            // "边 dismiss 边 present" 竞态），见 body 中 showImporter 的 onDismiss。
            // 安全作用域在真正读取文件的 CertificateManager.importCertificate 内持有。
            pendingImportURL = url
        case "mobileprovision":
            importProfile(url)
        default:
            if AppState.isPickerInboxTmpCopy(url) {
                try? FileManager.default.removeItem(at: url)
            }
            alertMessage = "不支持的文件类型: \(ext)"
            showAlert = true
        }
    }

    private func cleanupPendingCertImport() {
        let managed = managedPendingP12
        let extractDir = pendingExtractDir
        let pending = pendingImportURL
        managedPendingP12 = nil
        pendingExtractDir = nil
        pendingImportURL = nil
        if let managed = managed {
            CertificateBundleImporter.shared.deleteManagedP12(managed)
        }
        if let extractDir = extractDir {
            CertificateBundleImporter.shared.cleanup(extractDir: extractDir)
        }
        // 文件选择器 Copy 模式在 tmp/<bundleID>-Inbox/ 留下的明文 P12/PFX 副本一并清理
        if let pending, AppState.isPickerInboxTmpCopy(pending) {
            try? FileManager.default.removeItem(at: pending)
        }
    }

    // 一键导入 zip（自动识别 p12 + mobileprovision）
    private func importBundle(_ url: URL) {
        isImporting = true
        var extractDir: URL? = nil
        let accessed = url.startAccessingSecurityScopedResource()
        DispatchQueue.global(qos: .userInitiated).async {
            defer {
                if accessed {
                    url.stopAccessingSecurityScopedResource()
                }
                if AppState.isPickerInboxTmpCopy(url) {
                    try? FileManager.default.removeItem(at: url)
                }
            }
            do {
                let content = try CertificateBundleImporter.shared.extract(from: url)
                // 记录解压目录：importer 直接携带精确根目录。旧实现用 p12URL 的
                // 直接父目录反推——p12 在子目录时清理推错根（只删子目录，根目录与
                // 明文 P12 残留）、zip 只含描述文件时直接为 nil（整个解压目录漏清），
                // 明文私钥材料常驻 Documents（文件 App/备份可导出）。
                extractDir = content.extractDir
                let moved = try CertificateBundleImporter.shared.moveToManagedLocation(
                    p12URL: content.p12URL,
                    profileURL: content.profileURL
                )
                // 证书导入 Keychain 成功后删除 Documents 中的 P12 明文副本
                let managedP12 = moved.p12URL

                DispatchQueue.main.async {
                    isImporting = false
                    var summary = ""

                    // 导入描述文件
                    if let profileURL = moved.profileURL {
                        do {
                            // importProfile 内部归档到 Documents/Profiles（目标本就在该目录时直接复用），
                            // 返回的 path 稳定，无需再覆盖
                            let profile = try ProvisioningManager.shared.importProfile(from: profileURL)
                            // 按 uuid 去重/更新：同名记录已存在时不重复添加，原地把 path
                            // 更新为最新稳定路径（修复旧 Bundle 内失效路径），保持记录 id 不变
                            if let index = appState.profiles.firstIndex(where: { $0.uuid == profile.uuid }) {
                                appState.profiles[index].path = profile.path
                                if appState.selectedProfile?.uuid == profile.uuid {
                                    appState.selectedProfile?.path = profile.path
                                }
                                appState.saveState()
                            } else {
                                appState.addProfile(profile)
                            }
                            summary += "描述文件 ✓\n"
                        } catch {
                            summary += "描述文件失败: \(error.localizedDescription)\n"
                        }
                    } else {
                        summary += "未找到描述文件\n"
                    }

                    // 导入证书（需要密码）—— 只弹密码框，避免与 alert 冲突
                    if let p12URL = moved.p12URL {
                        pendingImportURL = p12URL
                        managedPendingP12 = managedP12
                        pendingExtractDir = extractDir
                        showPasswordSheet = true
                    } else {
                        // 无证书：解压目录与托管副本都不需要保留
                        if let extractDir = extractDir {
                            CertificateBundleImporter.shared.cleanup(extractDir: extractDir)
                        }
                        alertMessage = summary + "未找到证书"
                        showAlert = true
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    isImporting = false
                    // 解压/移动失败：清理解压残留（拿不到确切目录时按前缀兜底清扫，
                    // unzip 可能已创建 bundle-extract-* 且残留部分内容）
                    if let extractDir = extractDir {
                        CertificateBundleImporter.shared.cleanup(extractDir: extractDir)
                    } else {
                        ExtractedDirectoryCleaner.sweepBundleExtractDirs()
                    }
                    alertMessage = "导入失败: \(error.localizedDescription)"
                    showAlert = true
                }
            }
        }
    }

    private func importProfile(_ url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
            if AppState.isPickerInboxTmpCopy(url) {
                try? FileManager.default.removeItem(at: url)
            }
        }

        do {
            // 直接调 importProfile：内部会解析并把源文件归档到 Documents/Profiles
            // 的 profile-<uuid>.mobileprovision。旧实现先用原始文件名复制到
            // Profiles/ 再导入——同名不同 UUID 的新描述文件会先覆盖旧文件再按
            // uuid 查重，旧记录 path 不变但指向的已是新内容（元数据与磁盘错配）。
            let profile = try ProvisioningManager.shared.importProfile(from: url)
            // 按 uuid 去重/更新：同一描述文件重复导入不重复添加，原地把 path 更新为最新稳定路径
            // （修复旧 Bundle 内失效路径）；保持记录 id 不变，避免破坏 selectedProfile 等引用
            if let index = appState.profiles.firstIndex(where: { $0.uuid == profile.uuid }) {
                appState.profiles[index].path = profile.path
                if appState.selectedProfile?.uuid == profile.uuid {
                    appState.selectedProfile?.path = profile.path
                }
                appState.saveState()
                Logger.info("描述文件已存在，更新路径: \(profile.path)")
                alertMessage = "描述文件已存在: \(profile.name)"
            } else {
                appState.addProfile(profile)
                alertMessage = "描述文件导入成功: \(profile.name)"
            }
        } catch {
            alertMessage = error.localizedDescription
        }
        showAlert = true
    }
}
