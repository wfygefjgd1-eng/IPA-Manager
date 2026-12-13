import SwiftUI

struct SettingsView: View {
    @State private var showAbout = false

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "未知"
    }

    var body: some View {
        NavigationView {
            List {
                Section("使用说明") {
                    Label("本工具全部在本地完成签名", systemImage: "lock.shield.fill")
                    Label("证书与私钥保存在系统 Keychain", systemImage: "key.fill")
                }

                Section("关于") {
                    Button {
                        showAbout = true
                    } label: {
                        HStack {
                            Label("关于 IPA GaN", systemImage: "info.circle")
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("设置")
            .alert("IPA GaN", isPresented: $showAbout) {
                Button("确定", role: .cancel) {}
            } message: {
                Text("本地 IPA 签名与管理工具\n版本 \(version)\n所有签名均在设备本地完成，不上传任何文件")
            }
        }
    }
}