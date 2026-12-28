import Foundation

/// Only a .local address may be registered on the DNS-SD LocalOnly interface.
enum InstallDNS {
    static let key = "setting_experimental_install_doh"
    static var enabled: Bool {
        UserDefaults.standard.bool(forKey: Installer.localOnlyKey) &&
        UserDefaults.standard.bool(forKey: key)
    }
    private static let queue = DispatchQueue(label: "IPA.GaN.LocalRecord")
    private static var token: UUID?
    private static var status: Int32?

    static func stop() {
        queue.sync {
            gan_remove_install_record()
            token = nil
            status = nil
        }
    }

    // Both checks and installs run on workers. Reuse a pending or active registration.
    static func verify() throws {
        queue.sync {
            let pending = token != nil && status == nil
            let id = UUID()
            token = id
            if !pending && status != 0 {
                status = nil
                let code = gan_register_install_record(queue) { result in
                    InstallDNS.status = result
                    ExternalDeliveryJournal.record("本机 .local 注册回调 " + String(result))
                }
                if code != 0 { status = code }
                ExternalDeliveryJournal.record("本机 .local 注册提交 " + String(code))
            }
            queue.asyncAfter(deadline: .now() + 180) {
                guard token == id else { return }
                gan_remove_install_record()
                token = nil
                status = nil
            }
        }
        for _ in 0..<60 {
            if let code = queue.sync(execute: { status }) {
                guard code == 0 else {
                    throw AppError.installFailed("本机 .local 注册失败（" + String(code) + "）")
                }
                try LoopbackDomain.checkResolution(LoopbackDomain.localHost)
                return
            }
            guard queue.sync(execute: { token != nil }) else { throw AppError.installFailed("本机注册已取消") }
            Thread.sleep(forTimeInterval: 0.05)
        }
        queue.sync { if status == nil { status = -1 } }
        throw AppError.installFailed("未收到系统的 .local 注册回调")
    }
}
