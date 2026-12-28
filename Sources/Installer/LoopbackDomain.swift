import Foundation
import Darwin

enum LoopbackDomain {
    static let localHost = "ipa-gan-install.local"
    static let host = "ipa-gan.backloop.dev"

    static func accepts(_ addresses: [String]) -> Bool {
        !addresses.isEmpty && addresses.allSatisfy(isLoopback)
    }

    private static func isLoopback(_ value: String) -> Bool {
        if value == "127.0.0.1" { return true }
        var ip = in6_addr()
        guard inet_pton(AF_INET6, value, &ip) == 1 else { return false }
        let bytes = withUnsafeBytes(of: ip) { Array($0) }
        return bytes == Array<UInt8>(repeating: 0, count: 15) + [1]
            || bytes == Array<UInt8>(repeating: 0, count: 10) + [255, 255, 127, 0, 0, 1]
    }

    static func addressKind(_ value: String) -> String {
        if isLoopback(value) { return value }
        if value == "0.0.0.0" || value == "::" { return "空地址（可能被 DNS 过滤）" }
        if value.hasPrefix("198.18.") || value.hasPrefix("198.19.") { return "基准测试地址（可能为代理 Fake IP）" }
        if value.hasPrefix("64:ff9b:") { return "NAT64 地址" }
        return value.contains(":") ? "其他 IPv6" : "其他 IPv4"
    }

    // Run on the install worker before reserving the listener. Never use a public DNS override.
    private static let slots = DispatchSemaphore(value: 2)
    private final class Lookup: @unchecked Sendable {
        let done = DispatchSemaphore(value: 0)
        var result: Result<String, Error>?
    }

    static func checkResolution(_ name: String = host) throws {
        guard slots.wait(timeout: .now()) == .success else {
            throw AppError.installFailed("系统仍在解析，请稍后重新检查")
        }
        let lookup = Lookup()
        DispatchQueue.global(qos: .utility).async {
            lookup.result = Result { try resolve(name) }
            slots.signal()
            lookup.done.signal()
        }
        guard lookup.done.wait(timeout: .now() + 6) == .success, let result = lookup.result else {
            throw AppError.installFailed("系统解析超时，未取得回环地址")
        }
        if case .failure(let error) = result, error is MissingAddress {
            throw AppError.installFailed(error.localizedDescription)
        }
        let addresses = try result.get()
        ExternalDeliveryJournal.record("回环 DNS 检查通过 " + addresses)
    }

    private struct MissingAddress: LocalizedError {
        let status: Int32
        var errorDescription: String? { "系统未解析出回环地址（" + String(status) + "）" }
    }

    private static func resolve(_ host: String) throws -> String {
        var records: UnsafeMutablePointer<addrinfo>?
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = Int32(IPPROTO_TCP)
        let status = getaddrinfo(host, nil, &hints, &records)
        guard status == 0, let first = records else {
            throw MissingAddress(status: status)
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
            let kinds = Set(addresses.map(addressKind)).sorted().joined(separator: "、")
            throw AppError.installFailed("回环 DNS 异常（" + kinds + "），请更换网络或关闭仅本机安装")
        }
        return addresses.sorted().joined(separator: ", ")
    }

    static func payloadURL(base: URL, filename: String, independent: Bool) -> URL? {
        guard independent else { return base.appendingPathComponent(filename) }
        return manifestURL(base: base, independent: true)?.deletingLastPathComponent().appendingPathComponent(filename)
    }

    static func manifestURL(base: URL, independent: Bool = false) -> URL? {
        guard base.scheme == "https", base.host == "localhost", let port = base.port else { return nil }
        return URL(string: "https://\(independent ? localHost : host):\(port)/manifest.plist")
    }
}
