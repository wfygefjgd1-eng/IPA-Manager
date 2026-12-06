import Foundation
import Security

final class CertificateManager {
    static let shared = CertificateManager()

    private let keychainService = "com.ipamanager.app.certificates"
    private let keychainPasswordService = "com.ipamanager.app.certificates.password"

    func importCertificate(
        from url: URL,
        password: String,
        completion: @escaping (Result<CertificateInfo, Error>) -> Void
    ) {
        let accessed = url.startAccessingSecurityScopedResource()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                let certificate = try self.readCertificate(data: data, password: password)
                try self.storePrivateKey(data: data, password: password, identifier: certificate.keychainIdentifier, passwordIdentifier: certificate.passwordKeychainIdentifier)
                completion(.success(certificate))
            } catch {
                completion(.failure(error))
            }
        }
    }

    func exportP12(identifier: String, to url: URL) throws {
        guard let data = self.readP12Data(identifier: identifier) else {
            throw AppError.certificateInvalid("未找到私钥数据")
        }
        try data.write(to: url, options: [.atomic, .completeFileProtection])
    }

    func readPassword(for certificate: CertificateInfo) -> String? {
        guard let passwordID = certificate.passwordKeychainIdentifier else { return nil }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainPasswordService,
            kSecAttrAccount as String: passwordID,
            kSecReturnData as String: true
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func listCertificates() -> [CertificateInfo] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        guard status == errSecSuccess, let items = result as? [[String: Any]] else {
            return []
        }

        return items.compactMap { item in
            guard let identifier = item[kSecAttrAccount as String] as? String else { return nil }
            var cert = CertificateInfo()
            cert.keychainIdentifier = identifier
            cert.name = identifier
            return cert
        }
    }

    func deleteCertificate(_ certificate: CertificateInfo) {
        guard let identifier = certificate.keychainIdentifier else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: identifier
        ]
        SecItemDelete(query as CFDictionary)
    }

    private func readCertificate(data: Data, password: String) throws -> CertificateInfo {

        var items: CFArray?
        let options: [String: Any] = [
            kSecImportExportPassphrase as String: password
        ]

        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)

        guard status == errSecSuccess, let array = items as? [[String: Any]], let first = array.first else {
            if status == errSecAuthFailed {
                throw AppError.certificateInvalid("密码错误")
            }
            throw AppError.certificateInvalid("证书读取失败 (错误码: \(status))")
        }

        let certChain = first[kSecImportItemCertChain as String] as? [SecCertificate] ?? []

        var info = CertificateInfo()
        info.name = first[kSecImportItemLabel as String] as? String ?? "P12 证书"
        info.isPasswordProtected = !password.isEmpty
        info.keychainIdentifier = UUID().uuidString
        if !password.isEmpty {
            info.passwordKeychainIdentifier = UUID().uuidString
        }

        if let cert = certChain.first {
            if let summary = SecCertificateCopySubjectSummary(cert) as String? {
                info.commonName = summary
            }
            readCertificateDetails(cert, into: &info)
        }

        if !info.teamID.isEmpty {
            info.name = "\(info.name) (\(info.teamID))"
        }

        return info
    }

    private func readCertificateDetails(_ certificate: SecCertificate, into info: inout CertificateInfo) {
        var certificateDER = DERParser(data: SecCertificateCopyData(certificate) as Data)
        guard var outer = certificateDER.readConstructed(tag: 0x30),
              var fields = outer.readConstructed(tag: 0x30) else { return }

        if fields.peekTag() == 0xA0 { _ = fields.readElement() }
        guard fields.readElement()?.tag == 0x02, // serial number
              fields.readElement()?.tag == 0x30, // signature algorithm
              fields.readElement()?.tag == 0x30, // issuer
              var validity = fields.readConstructed(tag: 0x30) else { return }
        info.startDate = Self.parseDERTime(validity.readElement())
        info.expireDate = Self.parseDERTime(validity.readElement())

        guard var subject = fields.readConstructed(tag: 0x30) else { return }
        while var attributes = subject.readConstructed(tag: 0x31) {
            while var attribute = attributes.readConstructed(tag: 0x30) {
                guard let oid = attribute.readElement(), oid.tag == 0x06,
                      let name = attribute.readElement(), [0x0C, 0x13, 0x16].contains(name.tag),
                      let value = String(data: name.value, encoding: .utf8) else { continue }
                switch Array(oid.value) {
                case [0x55, 0x04, 0x0B]: info.teamID = value
                case [0x55, 0x04, 0x0A]: info.organization = value
                case [0x55, 0x04, 0x03] where info.commonName.isEmpty: info.commonName = value
                default: break
                }
            }
        }
    }

    private static func parseDERTime(_ element: DERParser.Element?) -> Date? {
        guard let element, let time = String(data: element.value, encoding: .ascii),
              time.hasSuffix("Z") else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)

        switch element.tag {
        case 0x17:
            guard time.count == 13, let year = Int(time.prefix(2)) else { return nil }
            formatter.dateFormat = "yyyyMMddHHmmss'Z'"
            return formatter.date(from: (year >= 50 ? "19" : "20") + time)
        case 0x18:
            formatter.dateFormat = time.contains(".") ? "yyyyMMddHHmmss.SSS'Z'" : "yyyyMMddHHmmss'Z'"
            return formatter.date(from: time)
        default:
            return nil
        }
    }

    private func storePrivateKey(data: Data, password: String, identifier: String?, passwordIdentifier: String?) throws {
        guard let identifier else { throw AppError.certificateInvalid("缺少证书标识") }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: identifier,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]

        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw AppError.certificateInvalid("保存证书失败 (\(status))") }

        if let passwordIdentifier = passwordIdentifier, !password.isEmpty {
            let pwdData = Data(password.utf8)
            let pwdQuery: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: keychainPasswordService,
                kSecAttrAccount as String: passwordIdentifier,
                kSecValueData as String: pwdData,
                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            ]
            let pwdStatus = SecItemAdd(pwdQuery as CFDictionary, nil)
            guard pwdStatus == errSecSuccess else {
                var undo = query
                undo.removeValue(forKey: kSecValueData as String)
                undo.removeValue(forKey: kSecAttrAccessible as String)
                SecItemDelete(undo as CFDictionary)
                throw AppError.certificateInvalid("保存密码失败 (\(pwdStatus))")
            }
        }

        Logger.info("私钥存储状态: \(status)")
    }

    private func readP12Data(identifier: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: identifier,
            kSecReturnData as String: true
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return nil }
        return result as? Data
    }
}

private struct DERParser {
    typealias Element = (tag: UInt8, value: Data)

    let data: Data
    private var index = 0

    init(data: Data) {
        self.data = data
    }

    func peekTag() -> UInt8? {
        index < data.count ? data[index] : nil
    }

    mutating func readElement() -> Element? {
        guard let tag = peekTag(), data.count - index >= 2 else { return nil }
        let lengthByte = data[index + 1]
        index += 2
        var length = Int(lengthByte)
        if lengthByte >= 0x80 {
            let lengthBytes = Int(lengthByte & 0x7F)
            guard (1..<MemoryLayout<Int>.size).contains(lengthBytes),
                  lengthBytes <= data.count - index else { return nil }
            length = 0
            for _ in 0..<lengthBytes {
                length = (length << 8) | Int(data[index])
                index += 1
            }
        }
        guard length <= data.count - index else { return nil }
        let value = data.subdata(in: index..<(index + length))
        index += length
        return (tag, value)
    }

    mutating func readConstructed(tag: UInt8) -> DERParser? {
        guard peekTag() == tag, let element = readElement() else { return nil }
        return DERParser(data: element.value)
    }
}
