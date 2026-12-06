import Foundation
import UIKit

final class Installer {
    static let shared = Installer()

    @MainActor
    func install(app: AppInfo, certificate: CertificateInfo) async throws {
        guard FileManager.default.fileExists(atPath: app.path) else { throw AppError.fileNotFound(app.path) }
        guard let id = certificate.keychainIdentifier else {
            throw AppError.installFailed("证书缺少 Keychain 标识")
        }
        let p12 = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).p12")
        defer { try? FileManager.default.removeItem(at: p12) }
        try CertificateManager.shared.exportP12(identifier: id, to: p12)
        let password = CertificateManager.shared.readPassword(for: certificate) ?? ""
        try ServerIdentityProvider.shared.setIdentity(from: p12, password: password)

        let server = LocalInstallServer.shared
        let base = try await server.start(ipaURL: URL(fileURLWithPath: app.path), app: app)
        var link = URLComponents(string: "itms-services://")
        link?.queryItems = [URLQueryItem(name: "action", value: "download-manifest"),
                            URLQueryItem(name: "url", value: base.appendingPathComponent("manifest.plist").absoluteString)]
        guard let url = link?.url, await UIApplication.shared.open(url) else {
            server.stop(serving: base)
            throw AppError.installFailed("系统无法打开安装链接")
        }
    }

    static func manifest(for app: AppInfo, base: URL) throws -> Data {
        guard !app.bundleID.isEmpty, !app.build.isEmpty else {
            throw AppError.installFailed("缺少应用标识或构建号")
        }
        let item: [String: Any] = [
            "assets": [["kind": "software-package", "url": base.appendingPathComponent("package.ipa").absoluteString]],
            "metadata": ["bundle-identifier": app.bundleID, "bundle-version": app.build,
                         "kind": "software", "title": app.name]
        ]
        return try PropertyListSerialization.data(fromPropertyList: ["items": [item]], format: .xml, options: 0)
    }
}
