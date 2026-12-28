import Foundation
import Network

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
    private static var registration: DispatchGroup?
    private static let timedOut: Int32 = -1
    private static var generation = UUID()
    private static var retried = false

    // Keep the name resolvable while iOS waits for confirmation or retries the IPA.
    private static var sessions = 0

    final class Session {
        private let monitor = NWPathMonitor()

        init() {
            InstallDNS.queue.sync { InstallDNS.sessions += 1 }
            monitor.pathUpdateHandler = { [weak self] path in
                guard self != nil else { return }
                var interfaces = [String]()
                if path.usesInterfaceType(.wifi) { interfaces.append("Wi-Fi") }
                if path.usesInterfaceType(.cellular) { interfaces.append("蜂窝") }
                if path.usesInterfaceType(.wiredEthernet) { interfaces.append("有线") }
                if path.usesInterfaceType(.other) { interfaces.append("其他") }
                if path.usesInterfaceType(.loopback) { interfaces.append("回环") }
                let detail = interfaces.isEmpty ? "无活动接口" : interfaces.joined(separator: "、")
                ExternalDeliveryJournal.record("独立安装默认网络路径 " + String(describing: path.status) + " · " + detail)
            }
            monitor.start(queue: InstallDNS.queue)
        }

        deinit {
            monitor.cancel()
            InstallDNS.queue.async {
                InstallDNS.sessions -= 1
                if InstallDNS.sessions == 0 { InstallDNS.clearRecord() }
            }
        }
    }

    // 只在 DNS-SD 串行队列上创建、完成等待。所有并发检查共享同一次注册结果。
    private static func beginWaiting() {
        guard registration == nil else { return }
        let group = DispatchGroup()
        group.enter()
        registration = group
    }

    private static func endWaiting() {
        registration?.leave()
        registration = nil
    }

    private static func clearRecord() {
        gan_remove_install_record()
        endWaiting()
        generation = UUID()
        token = nil
        status = nil
    }

    static func stop() {
        queue.sync {
            if sessions == 0 { clearRecord() }
        }
    }

    // Called on the DNS-SD queue. Never deallocate a connection inside its callback.
    private static func register() {
        generation = UUID()
        status = nil
        beginWaiting()
        let code = gan_register_install_record(queue) { result in
            InstallDNS.handleRegistration(result)
        }
        ExternalDeliveryJournal.record("本机 .local 双栈注册提交 " + String(code))
        if code != 0 { handleRegistration(code) }
    }

    private static func handleRegistration(_ result: Int32) {
        status = result
        ExternalDeliveryJournal.record("本机 .local 双栈注册回调 " + String(result))
        guard result == -65569, sessions > 0, !retried else {
            endWaiting()
            return
        }
        retried = true
        status = nil
        beginWaiting()
        let previous = generation
        queue.async {
            guard generation == previous, sessions > 0, token != nil else { return }
            ExternalDeliveryJournal.record("DNS-SD 连接失效，重新注册一次")
            register()
        }
    }

    // Both checks and installs run on workers. Reuse a pending or active registration.
    static func verify() throws {
        queue.sync {
            let pending = token != nil && status == nil
            let id = UUID()
            token = id
            if !pending && status != 0 {
                retried = false
                register()
            }
            queue.asyncAfter(deadline: .now() + 180) {
                guard token == id, sessions == 0 else { return }
                clearRecord()
            }
        }
        try verifyCurrentRecord {
            try LoopbackDomain.checkResolution(LoopbackDomain.localHost)
        }
    }

    static func verifyCurrentRecord(resolve: () throws -> Void) throws {
        for attempt in 0...1 {
            let current = try waitForRegistration()
            let result = Result { try resolve() }
            let valid = queue.sync { generation == current && status == 0 && token != nil }
            if valid { return try result.get() }
            guard attempt == 0 else { break }
            ExternalDeliveryJournal.record("解析期间本机记录发生变化，重新核对回环地址")
        }
        throw AppError.installFailed("本机记录再次失效，请保持前台后重试")
    }

    private static func waitForRegistration() throws -> UUID {
        // 模拟器冷启动或系统切换网络时，注册回调可能晚于三秒。等回调直接唤醒，
        // 到期时在同一队列上再检查一次，避免把刚收到的成功结果改成超时。
        let deadline = DispatchTime.now() + 6
        while true {
            let (id, code, active, pending) = queue.sync { (generation, status, token != nil, registration) }
            guard active else { throw AppError.installFailed("本机注册已取消") }
            if let code {
                guard code != timedOut else { throw AppError.installFailed("未收到系统的 .local 注册回调") }
                guard code == 0 else {
                    throw AppError.installFailed("本机 .local 注册失败（" + String(code) + "）")
                }
                return id
            }
            guard let pending else { throw AppError.installFailed("本机注册已取消") }
            if pending.wait(timeout: deadline) == .timedOut {
                queue.sync {
                    guard registration === pending, status == nil else { return }
                    status = timedOut
                    endWaiting()
                }
            }
        }
    }
}
