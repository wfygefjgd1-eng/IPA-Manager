import Foundation
import Security
import CryptoKit

struct LoopbackTLS: Codable {
    let root: Data
    private let archive: Data
    private let password: String
    private let expires: Date
    private let id: UUID
    private let local: Bool?
    private static let lock = NSLock()

    static func generate(local: Bool = false) throws -> Self {
        let password = UUID().uuidString
        var ca = [UInt8](repeating: 0, count: 4096)
        var p12 = [UInt8](repeating: 0, count: 8192)
        var n: Int32 = 0, m: Int32 = 0
        let expires = Date().addingTimeInterval(30 * 86400)
        guard gan_create_tls(local ? 1 : 0, password, &ca, 4096, &n, &p12, 8192, &m) == 1 else {
            throw AppError.installFailed("本机 HTTPS 证书生成失败")
        }
        return Self(root: Data(ca.prefix(Int(n))), archive: Data(p12.prefix(Int(m))),
                    password: password, expires: expires, id: UUID(), local: local)
    }

    // Only the export button provisions credentials. Never rotate silently on read failure.
    static func load(provision: Bool = false, local: Bool = false) throws -> Self {
        lock.lock()
        defer { lock.unlock() }
        let key: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.ipamanager.loopback.tls.v3",
            kSecAttrAccount as String: local ? LoopbackDomain.localHost : "localhost"
        ]
        var query = key
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data {
            let stored = try PropertyListDecoder().decode(Self.self, from: data)
            if stored.expires > Date() { return stored }
        } else if status != errSecItemNotFound {
            throw AppError.installFailed("无法读取本机 HTTPS 凭据（\(status)）")
        }
        guard provision else {
            throw AppError.installFailed(local ? "请导出并信任 Local Test CA" : "请在设置中导出并信任新版 DNS Test 证书，旧实验描述文件不适用")
        }
        let fresh = try generate(local: local)
        _ = try fresh.identity()
        let attributes: [String: Any] = [
            kSecValueData as String: try PropertyListEncoder().encode(fresh),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let saved = status == errSecItemNotFound
            ? SecItemAdd(key.merging(attributes) { _, new in new } as CFDictionary, nil)
            : SecItemUpdate(key as CFDictionary, attributes as CFDictionary)
        guard saved == errSecSuccess else {
            throw AppError.installFailed("无法保存本机 HTTPS 凭据（\(saved)）")
        }
        return fresh
    }

    func identity() throws -> SecIdentity {
        var items: CFArray?
        let options = [kSecImportExportPassphrase as String: password]
        let code = SecPKCS12Import(archive as CFData, options as CFDictionary, &items)
        guard code == errSecSuccess,
              let item = (items as? [[String: Any]])?.first,
              let raw = item[kSecImportItemIdentity as String],
              CFGetTypeID(raw as CFTypeRef) == SecIdentityGetTypeID() else {
            throw AppError.installFailed("本机 HTTPS 身份读取失败（\(code)）")
        }
        return raw as! SecIdentity
    }

    func profile() throws -> Data {
        let tag = local == true ? "com.ipamanager.loopback.local" : "com.ipamanager.loopback"
        let suffix = SHA256.hash(data: root).prefix(4).map { String(format: "%02X", $0) }.joined()
        let title = (local == true ? "IPA GaN Local Test " : "IPA GaN DNS Test ") + suffix
        let cert: [String: Any] = [
            "PayloadType": "com.apple.security.root", "PayloadVersion": 1,
            "PayloadUUID": id.uuidString, "PayloadIdentifier": tag + ".root",
            "PayloadDisplayName": title, "PayloadCertificateFileName": "Loopback.cer",
            "PayloadContent": root
        ]
        let profile: [String: Any] = [
            "PayloadType": "Configuration", "PayloadVersion": 1,
            "PayloadUUID": UUID().uuidString, "PayloadIdentifier": tag,
            "PayloadDisplayName": title, "PayloadContent": [cert],
            "PayloadDescription": "仅用于 IPA GaN 本机 HTTPS 实验。测试后请移除此描述文件。",
            "RemovalDate": expires
        ]
        return try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
    }
}

extension LoopbackTLS {
    // Use the device's actual trust store. Never add the exported root as a test anchor here.
    static func trusted(_ identity: SecIdentity, host: String) -> Bool {
        var leaf: SecCertificate?
        var trust: SecTrust?
        guard SecIdentityCopyCertificate(identity, &leaf) == errSecSuccess, let leaf,
              SecTrustCreateWithCertificates(leaf, SecPolicyCreateSSL(true, host as CFString), &trust) == errSecSuccess,
              let trust, SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess else { return false }
        return SecTrustEvaluateWithError(trust, nil)
    }

    static func profileStatus(dns: Bool) -> (String, String) {
        let https: String
        do {
            let identity = try load(local: dns).identity()
            let hosts = [dns ? LoopbackDomain.localHost : LoopbackDomain.host, "localhost"]
            https = hosts.allSatisfy { trusted(identity, host: $0) }
                ? "证书已安装并受信任" : "请确认当前模式的证书已安装并完全信任"
        } catch {
            https = (error as? AppError).map { failure in
                if case .installFailed(let message) = failure { return message }
                return failure.localizedDescription
            } ?? error.localizedDescription
        }
        guard dns, InstallDNS.enabled else { return (https, "未启用") }
        do {
            try InstallDNS.verify()
            return (https, "已验证 .local 注册和本机解析")
        } catch AppError.installFailed(let message) {
            return (https, message)
        } catch {
            return (https, error.localizedDescription)
        }
    }
}
