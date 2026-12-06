import Foundation

protocol SigningEngineProtocol {
    func sign(
        sourcePath: String,
        certificate: CertificateInfo,
        profile: ProvisioningInfo,
        progress: @escaping (Double) -> Void
    ) throws -> AppInfo
}

final class SigningEngine: SigningEngineProtocol {
    static let shared = SigningEngine()

    private let fileManager = AppFileManager.shared
    private let certManager = CertificateManager.shared
    private let signingLock = NSLock()

    func sign(
        sourcePath: String,
        certificate: CertificateInfo,
        profile: ProvisioningInfo,
        progress: @escaping (Double) -> Void
    ) throws -> AppInfo {
        signingLock.lock()
        defer { signingLock.unlock() }

        progress(0.0)
        Logger.info("开始签名: \(sourcePath)")

        guard let keychainID = certificate.keychainIdentifier else {
            throw AppError.signFailed("证书缺少 Keychain 标识")
        }

        let p12URL = try exportP12(identifier: keychainID)
        defer {
            try? fileManager.deleteItem(at: p12URL)
        }

        let name = URL(fileURLWithPath: sourcePath).deletingPathExtension().lastPathComponent + "-signed.ipa"
        let outputURL = fileManager.availableURL(in: .signed, name: name)
        let staging = fileManager.fileURL(in: .signed, name: ".\(UUID().uuidString).ipa")
        defer { try? fileManager.deleteItem(at: staging) }

        let certPassword = certManager.readPassword(for: certificate) ?? ""

        let result: Int32 = sourcePath.withCString { inputCStr in
            staging.path.withCString { outputCStr in
                p12URL.path.withCString { p12CStr in
                    profile.path.withCString { provCStr in
                        certPassword.withCString { pwdCStr in
                            var options = ZSignOptions()
                            options.inputIpaPath = inputCStr
                            options.outputIpaPath = outputCStr
                            options.pkeyPath = p12CStr
                            options.provisionPath = provCStr
                            options.password = pwdCStr
                            options.zipLevel = -1
                            options.force = 1
                            options.enableDocuments = 1
                            options.progressCallback = { context, percent, message in
                                if let context {
                                    let callback = context.assumingMemoryBound(to: ((Double) -> Void).self)
                                    callback.pointee(Double(percent) / 100.0)
                                }
                                if let message {
                                    Logger.debug("zsign: \(String(cString: message))")
                                }
                            }
                            // zsign_sign invokes the callback synchronously.
                            return withUnsafePointer(to: progress) { context in
                                options.progressContext = UnsafeMutableRawPointer(mutating: context)
                                return zsign_sign(&options)
                            }
                        }
                    }
                }
            }
        }

        if result != 0 {
            let message = zsign_last_error().map { String(cString: $0) } ?? "未知错误"
            throw AppError.signFailed(message)
        }

        let signed = try AppLibrary().inspect(staging, destination: outputURL, directory: .signed)
        try FileManager.default.moveItem(at: staging, to: outputURL)
        Logger.info("签名完成: \(outputURL.path)")
        return signed
    }

    private func exportP12(identifier: String) throws -> URL {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).p12")
        try certManager.exportP12(identifier: identifier, to: tempURL)
        return tempURL
    }
}