import Foundation
import Security
import CryptoKit

struct LoopbackTLS: Codable {
    let root: Data
    private let archive: Data
    private let password: String
    private let expires: Date
    private let id: UUID
    private static let lock = NSLock()

    static func generate() throws -> Self {
        let password = UUID().uuidString
        var ca = [UInt8](repeating: 0, count: 4096)
        var p12 = [UInt8](repeating: 0, count: 8192)
        var n: Int32 = 0, m: Int32 = 0
        let expires = Date().addingTimeInterval(30 * 86400)
        guard gan_create_tls(password, &ca, 4096, &n, &p12, 8192, &m) == 1 else {
            throw AppError.installFailed("本机 HTTPS 证书生成失败")
        }
        return Self(root: Data(ca.prefix(Int(n))), archive: Data(p12.prefix(Int(m))),
                    password: password, expires: expires, id: UUID())
    }

    // Only the export button provisions credentials. Never rotate silently on read failure.
    static func load(provision: Bool = false) throws -> Self {
        lock.lock()
        defer { lock.unlock() }
        let key: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.ipamanager.loopback.tls.v2",
            kSecAttrAccount as String: "localhost"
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
            throw AppError.installFailed("请在设置中导出并信任新版 localhost 证书，226 的证书不适用")
        }
        let fresh = try generate()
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
        let tag = "com.ipamanager.loopback"
        let suffix = SHA256.hash(data: root).prefix(4).map { String(format: "%02X", $0) }.joined()
        let title = "IPA GaN Localhost " + suffix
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
