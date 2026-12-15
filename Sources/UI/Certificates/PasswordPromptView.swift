import SwiftUI

struct PasswordPromptView: View {
    @Environment(\.dismiss) private var dismiss
    let importURL: URL?
    let onImport: (CertificateInfo) -> Void
    /// 用户取消/关闭密码框时通知父级：清理托管 P12 明文副本与解压目录
    /// （私钥材料不常驻 Documents），dismiss 前调用。
    var onCancel: (() -> Void)?

    @State private var password = ""
    @State private var showError = false
    @State private var errorMessage = ""
    @State private var isImporting = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 52))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                    Text("输入 P12 密码")
                        .font(.title2.bold())
                    Text("输入密码以读取证书信息。证书没有设置密码时可直接导入。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    SecureField("证书密码（可留空）", text: $password)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .padding()
                        .cardStyle()
                        .submitLabel(.done)
                        .onSubmit {
                            if !isImporting { importCertificate() }
                        }
                    if showError {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }

                    Button(action: importCertificate) {
                        Group {
                            if isImporting {
                                ProgressView()
                            } else {
                                Text("导入").font(.headline)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .buttonBorderShape(.capsule)
                    .disabled(isImporting)
                }
                .padding(24)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color(.systemGroupedBackground))
            .navigationTitle("证书导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") {
                        // 取消前清空密码并通知父级清理托管 P12 明文副本与解压目录，
                        // 不留私钥材料常驻 Documents；父级另有 onDismiss 兜底
                        password = ""
                        onCancel?()
                        dismiss()
                    }
                }
            }
        }
    }

    private func importCertificate() {
        guard let url = importURL else { return }
        isImporting = true
        showError = false

        CertificateManager.shared.importCertificate(from: url, password: password) { result in
            DispatchQueue.main.async {
                isImporting = false
                switch result {
                case .success(let certificate):
                    Logger.info("证书导入成功: \(certificate.name)")
                    onImport(certificate)
                    // dismiss 后清空密码，避免敏感信息滞留内存
                    password = ""
                    dismiss()
                case .failure(let error):
                    errorMessage = error.localizedDescription
                    showError = true
                }
            }
        }
    }
}