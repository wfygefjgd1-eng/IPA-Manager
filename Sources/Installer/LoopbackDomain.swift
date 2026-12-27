import Foundation
import Darwin

enum LoopbackDomain {
    static let host = "ipa-gan.backloop.dev"

    static func accepts(_ addresses: [String]) -> Bool {
        !addresses.isEmpty && addresses.allSatisfy { $0 == "127.0.0.1" || $0 == "::1" }
    }

    // Run on the install worker before reserving the listener. Never use a public DNS override.
    static func checkResolution() throws {
        var records: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, nil, nil, &records)
        guard status == 0, let first = records else {
            throw AppError.installFailed("回环域名 DNS 查询失败（\(status)），请检查网络或关闭实验开关")
        }
        defer { freeaddrinfo(first) }
        var addresses = Set<String>()
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let item = cursor?.pointee {
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(item.ai_addr, item.ai_addrlen, &buffer, socklen_t(NI_MAXHOST),
                              nil, 0, NI_NUMERICHOST) == 0 else {
                throw AppError.installFailed("无法核对回环域名地址")
            }
            addresses.insert(String(cString: buffer))
            cursor = item.ai_next
        }
        guard accepts(Array(addresses)) else {
            throw AppError.installFailed("DNS 返回非本机地址，已停止安装")
        }
        ExternalDeliveryJournal.record("回环 DNS 检查通过 " + addresses.sorted().joined(separator: ", "))
    }

    static func manifestURL(base: URL) -> URL? {
        guard base.scheme == "https", base.host == "localhost", let port = base.port else { return nil }
        return URL(string: "https://\(host):\(port)/manifest.plist")
    }
}
