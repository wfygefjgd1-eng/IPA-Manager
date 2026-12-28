import XCTest
import AVFoundation
import Security
import Network
import ZIPFoundation
@testable import IPA_GaN

final class SigningWorkflowTests: XCTestCase {
    private func fixture(_ name: String) throws -> URL {
        let folder = try XCTUnwrap(Bundle(for: Self.self).resourceURL)
            .appendingPathComponent("SigningFixtures", isDirectory: true)
        let file = folder.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: file.path) else {
            throw AppError.fileNotFound("Run scripts/make-signing-fixtures.py first: \(name)")
        }
        return file
    }

    func testProvisioningDiagnostics() {
        let host = "com.ipamanager.app"
        let ext = host + ".Share"
        func verdict(_ id: String, extensionTarget: Bool = false) -> String {
            Logger.appIDVerdict(profileAppID: id, bundleID: extensionTarget ? ext : host, isExtension: extensionTarget)
        }
        XCTAssertEqual(verdict("TEAM." + host), "（与主应用一致）")
        XCTAssertEqual(verdict("TEAM." + ext, extensionTarget: true), "（与扩展一致）")
        XCTAssertTrue(verdict("TEAM.*").contains("通配符覆盖"))
        XCTAssertTrue(verdict("TEAM." + host + ".*", extensionTarget: true).contains("通配符覆盖"))
        XCTAssertTrue(verdict("TEAM." + host + ".*").contains("不匹配"))
        XCTAssertTrue(verdict("TEAM.example.app").contains("与主应用"))
        XCTAssertTrue(verdict("TEAM." + host, extensionTarget: true).contains("与扩展"))
        XCTAssertTrue(verdict("TEAM.").contains("结构异常"))
    }

    @MainActor
    func testFailedInstallClearsProgress() async throws {
        let state = AppState.shared
        let package = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ipa")
        try Data("invalid archive".utf8).write(to: package)
        defer { try? FileManager.default.removeItem(at: package) }
        var cert = CertificateInfo()
        cert.keychainIdentifier = "qa-invalid-package"
        var app = AppInfo()
        app.name = "Test Failure"
        state.autoSignAndInstallSucceeded(app: app, signedPath: package.path, certificate: cert)
        XCTAssertEqual(state.autoPipelineStatus?.stage, .installLaunching)
        for _ in 0..<100 {
            if state.autoPipelineStatus == nil && state.toastMessage?.contains("Test Failure") == true { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertNil(state.autoPipelineStatus)
        let message = try XCTUnwrap(state.toastMessage)
        XCTAssertTrue(message.contains("Bundle ID"))
        XCTAssertEqual(message.components(separatedBy: "安装失败").count, 2)
        XCTAssertFalse(LocalInstallServer.shared.isInstallSessionActive(within: 600))
    }

    func testRestoreSigningChoice() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var first = CertificateInfo()
        first.expireDate = Date().addingTimeInterval(86400)
        var second = first
        second.id = UUID()
        XCTAssertNil(AppState.restoredCertificate(from: [first, second], defaults: defaults))
        defaults.set(second.id.uuidString, forKey: "signing.defaultCertificateID")
        XCTAssertEqual(AppState.restoredCertificate(from: [first, second], defaults: defaults), second)
        XCTAssertNil(AppState.restoredCertificate(from: [first], defaults: defaults))
        second.expireDate = .distantPast
        XCTAssertNil(AppState.restoredCertificate(from: [first, second], defaults: defaults))
    }

    func testCredentialFailuresAndRetryPolicy() throws {
        for status in [errSecInteractionNotAllowed, errSecNotAvailable, errSecItemNotFound,
                       errSecAuthFailed, errSecMissingEntitlement, errSecDecode] {
            let issue = CredentialError(item: "证书密码", status: status)
            XCTAssertEqual(issue.canRetry, status == errSecInteractionNotAllowed || status == errSecNotAvailable)
            XCTAssertTrue(issue.localizedDescription.contains(String(status)))
            XCTAssertFalse(issue.localizedDescription.contains("已锁定"))
        }
        var old = CertificateInfo()
        XCTAssertEqual(try CertificateManager.shared.readPassword(for: old), "")
        old.isPasswordProtected = true
        XCTAssertThrowsError(try CertificateManager.shared.readPassword(for: old)) { error in
            XCTAssertTrue(error.localizedDescription.contains("缺少密码关联"))
        }
    }

    func testCertificateZIPImport() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let nested = temp.appendingPathComponent("input/证书")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let profile = try fixture("qa.mobileprovision")
        let p12 = try fixture("qa.p12")
        try FileManager.default.copyItem(at: profile, to: nested.appendingPathComponent(profile.lastPathComponent))
        try FileManager.default.copyItem(at: p12, to: nested.appendingPathComponent("test.pfx"))
        let zip = temp.appendingPathComponent("test.zip")
        try FileManager.default.zipItem(at: nested.deletingLastPathComponent(), to: zip)
        let importer = CertificateBundleImporter.shared
        let contents = try importer.extract(from: zip)
        defer { importer.cleanup(extractDir: contents.extractDir) }
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(contents.p12URL)), try Data(contentsOf: p12))
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(contents.profileURL)), try Data(contentsOf: profile))
    }

    // 在临时模拟器中推进备份年龄，走真实启动清理和钥匙串读取路径。
    private func checkBackupExpiry(_ certificate: CertificateInfo) throws {
        let defaults = UserDefaults.standard
        let key = "stored_certificates"
        let backup = key + "_backup"
        let timestamp = backup + "_date"
        let snapshot = [key, backup, timestamp].map { ($0, defaults.object(forKey: $0)) }
        defer { for (name, value) in snapshot { defaults.set(value, forKey: name) } }
        let saved = try JSONEncoder().encode([certificate])
        defaults.set(saved, forKey: key)
        for days in [6, 8, 30] {
            defaults.set(Data("invalid backup".utf8), forKey: backup)
            defaults.set(Date().addingTimeInterval(-Double(days) * 86400), forKey: timestamp)
            CertificateManager.cleanupServerIdentityKeychainItems()
            let store = UserDefaultsStore()
            XCTAssertEqual(defaults.data(forKey: backup) == nil, days > 7)
            XCTAssertEqual(defaults.object(forKey: timestamp) == nil, days > 7)
            XCTAssertEqual(defaults.data(forKey: key), saved)
            let restored = try XCTUnwrap(store.loadCertificates().first)
            XCTAssertEqual(try CertificateManager.shared.checkCredentials(restored), certificate)
            print("Checked certificate and password after backup cleanup at day \(days)")
        }
    }

    @MainActor
    func testDeviceIPASigningWithExtensions() async throws {
        let p12 = try fixture("qa.p12")
        let original = try fixture("device.ipa")
        let manager = CertificateManager.shared
        let certificate: CertificateInfo = try await withCheckedThrowingContinuation { continuation in
            manager.importCertificate(from: p12, password: "offline-test") {
                continuation.resume(with: $0)
            }
        }
        defer { manager.deleteCertificate(certificate) }
        let duplicate: CertificateInfo = try await withCheckedThrowingContinuation { continuation in
            manager.importCertificate(from: p12, password: "offline-test") {
                continuation.resume(with: $0)
            }
        }
        XCTAssertEqual(duplicate.keychainIdentifier, certificate.keychainIdentifier)
        XCTAssertEqual(duplicate.passwordKeychainIdentifier, certificate.passwordKeychainIdentifier)
        XCTAssertEqual(try manager.readPassword(for: certificate), "offline-test")
        try checkBackupExpiry(certificate)
        XCTAssertTrue(manager.deleteCertificate(duplicate, preserving: [certificate]))
        XCTAssertEqual(try manager.checkCredentials(certificate), certificate)
        XCTAssertThrowsError(try manager.checkCredentials(certificate, repairPassword: "wrong"))
        XCTAssertEqual(try manager.checkCredentials(certificate), certificate)

        // 仅删除临时测试 P12 对应的密码，模拟私钥仍在、密码条目缺失。
        let passwordID = try XCTUnwrap(certificate.passwordKeychainIdentifier)
        let match: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.ipamanager.app.certificates.password",
            kSecAttrAccount as String: passwordID
        ]
        XCTAssertEqual(SecItemDelete(match as CFDictionary), errSecSuccess)
        XCTAssertThrowsError(try manager.readPassword(for: certificate)) { error in
            XCTAssertEqual((error as? CredentialError)?.status, errSecItemNotFound)
        }
        var broken = certificate
        broken.passwordKeychainIdentifier = nil
        XCTAssertThrowsError(try manager.checkCredentials(broken, repairPassword: "wrong"))
        XCTAssertThrowsError(try manager.readPassword(for: certificate))
        let repaired = try manager.checkCredentials(broken, repairPassword: "offline-test")
        XCTAssertEqual(repaired, certificate)
        XCTAssertEqual(try manager.readPassword(for: repaired), "offline-test")
        let profileURL = try fixture("qa.mobileprovision")
        let profile = try ProvisioningManager.shared.importProfile(from: profileURL)
        defer { try? FileManager.default.removeItem(atPath: profile.path) }
        XCTAssertEqual(profile.teamID, "LOCALTEST1")
        XCTAssertEqual(profile.status, .valid)
        let expectedProfile = try Data(contentsOf: profileURL)
        let state = AppState.shared
        var app = AppInfo()
        app.path = original.path
        app.name = "QA"
        let tasksBefore = state.signingTasks
        defer {
            state.signingTasks = tasksBefore
            state.saveState()
        }

        for overrideID in ["", "org.example.qa"] {
            let identifier = overrideID.isEmpty ? "com.ipamanager.app" : overrideID
            let started = Date()
            let diagnostics = SigningEngine.diagnosticsQueue
            // 确定性复现签名后立即移走文件的场景，诊断仍应读到原包中的两个扩展。
            do {
                diagnostics.suspend()
                defer { diagnostics.resume() }
                var progress = [Double]()
                let path: String = try await withCheckedThrowingContinuation { continuation in
                    state.signApp(app, certificate: certificate, profile: profile, bundleIDOverride: overrideID,
                                  progress: { value, _ in progress.append(value) },
                                  completion: { continuation.resume(with: $0) })
                }
                defer { XCTAssertNoThrow(try FileManager.default.removeItem(atPath: path)) }
                XCTAssertEqual(state.signingTasks.last?.status, .success)
                XCTAssertEqual(state.signingTasks.last?.outputPath, path)
                XCTAssertEqual(progress.last, 1.0)
                XCTAssertEqual(progress.filter { $0 == 1.0 }.count, 1)
                XCTAssertTrue(progress.contains { $0 >= 0.85 && $0 < 1 })
                let archive = try Archive(url: URL(fileURLWithPath: path), accessMode: .read)
                func read(_ entryPath: String) throws -> Data {
                    let entry = try XCTUnwrap(archive[entryPath], "Missing \(entryPath)")
                    var bytes = Data()
                    let crc = try archive.extract(entry) { bytes.append($0) }
                    XCTAssertEqual(crc, entry.checksum)
                    return bytes
                }
                let root = "Payload/IPA GaN.app/"
                for (suffix, folder) in [("", root), (".Share", root + "PlugIns/IPA GaN Share.appex/"),
                                          (".Action", root + "PlugIns/IPA GaN Action.appex/")] {
                    let info = try PropertyListSerialization.propertyList(from: read(folder + "Info.plist"), format: nil)
                    XCTAssertEqual((info as? [String: Any])?["CFBundleIdentifier"] as? String, identifier + suffix)
                    XCTAssertEqual(try read(folder + "embedded.mobileprovision"), expectedProfile)
                    XCTAssertFalse(try read(folder + "_CodeSignature/CodeResources").isEmpty)
                }
            }
            let finished = expectation(description: "Signature diagnostics completed")
            diagnostics.async { finished.fulfill() }
            await fulfillment(of: [finished], timeout: 15)
            let records = ExternalDeliveryJournal.getEntries().filter { $0.timestamp >= started }
            for suffix in [".Share", ".Action"] {
                let record = try XCTUnwrap(records.first { $0.event.contains("bundleID=\(identifier)\(suffix) ") })
                XCTAssertEqual(record.level.rawValue, "ok", record.event)
                XCTAssertTrue(record.event.contains("AppGroup=有"), record.event)
            }
        }
    }

    func testLocalInstallMode() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(Installer.useExternalManifest(localOnly: defaults.bool(forKey: Installer.localOnlyKey)) { true })
        XCTAssertFalse(Installer.useExternalManifest(localOnly: false) { false })
        defaults.set(true, forKey: Installer.localOnlyKey)
        XCTAssertFalse(Installer.useExternalManifest(localOnly: defaults.bool(forKey: Installer.localOnlyKey)) {
            XCTFail("本机模式不能探测公网")
            return true
        })
        try await checkInstallTransfer(localOnly: true)
    }

    func testRetryAfterUnclaimedLocalManifest() async throws {
        let package = try fixture("device.ipa")
        let server = LocalInstallServer.shared
        let base = try server.start(ipaLocalURL: package, localOnly: true)
        defer { server.stop() }
        let manifest = Data("test manifest".utf8)
        server.cacheManifest(manifest)
        XCTAssertTrue(Installer.verifyManifest(base.appendingPathComponent("manifest.plist"), expected: manifest))
        server.noteInstallOpened(at: Date().addingTimeInterval(-23))
        let retry = expectation(description: "切换联网后无需重启")
        DispatchQueue.global().async {
            defer { retry.fulfill() }
            do {
                let next = try LocalInstallServer.shared.start(ipaLocalURL: package)
                XCTAssertEqual(next.host, "127.0.0.1")
            } catch {
                XCTFail(error.localizedDescription)
            }
        }
        await fulfillment(of: [retry], timeout: 12)
        server.stop()
        let next = try server.start(ipaLocalURL: package, localOnly: true)
        server.cacheManifest(manifest)
        let opened = Date()
        server.noteInstallOpened(at: opened)
        _ = try await URLSession.shared.data(from: next.appendingPathComponent("manifest.plist"))
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertFalse(server.resetWaitingInstall(for: package, at: opened.addingTimeInterval(14)))
        XCTAssertFalse(server.resetWaitingInstall(for: next, at: opened.addingTimeInterval(20)))
        let alias = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ipa")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: package)
        defer { try? FileManager.default.removeItem(at: alias) }
        XCTAssertTrue(server.resetWaitingInstall(for: alias, at: opened.addingTimeInterval(20)))
    }

    func testInstallSessionRoutes() async throws {
        let package = try fixture("device.ipa")
        let server = LocalInstallServer.shared
        let old = try server.start(ipaLocalURL: package, updatingSelf: true)
        defer { server.stop() }
        let previous = try XCTUnwrap(server.payloadURL(for: old))
        server.stop()
        XCTAssertNil(server.payloadURL(for: old))
        let base = try server.start(ipaLocalURL: package, updatingSelf: true)
        let current = try XCTUnwrap(server.payloadURL(for: base))
        XCTAssertNotEqual(previous.path, current.path)
        XCTAssertEqual(current.host, "127.0.0.1")
        XCTAssertEqual(current.pathExtension, "ipa")
        XCTAssertFalse(current.absoluteString.contains(package.lastPathComponent))
        for path in [previous.lastPathComponent, package.lastPathComponent, "manifest.plist"] {
            let (_, response) = try await URLSession.shared.data(from: base.appendingPathComponent(path))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 404, path)
        }
        var unsupported = URLRequest(url: current)
        unsupported.httpMethod = "POST"
        let (_, refused) = try await URLSession.shared.data(for: unsupported)
        XCTAssertEqual((refused as? HTTPURLResponse)?.statusCode, 405)
        // URLSession 会自动丢弃 HEAD 正文，直接在本机连接上核对真实响应边界。
        let port = try XCTUnwrap(base.port)
        let socket = NWConnection(host: "127.0.0.1", port: try XCTUnwrap(NWEndpoint.Port(rawValue: UInt16(port))), using: .tcp)
        defer { socket.cancel() }
        let done = expectation(description: "HEAD ended at the end of its headers")
        socket.start(queue: .global(qos: .userInitiated))
        let head = "HEAD \(current.path) HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nConnection: close\r\n\r\n"
        socket.send(content: Data(head.utf8), completion: .contentProcessed { error in
            XCTAssertNil(error)
        })
        socket.receive(minimumIncompleteLength: 4096, maximumLength: 4096) { data, _, complete, _ in
            defer { done.fulfill() }
            XCTAssertTrue(complete)
            let response = String(decoding: data ?? Data(), as: UTF8.self)
            XCTAssertTrue(response.hasPrefix("HTTP/1.1 200 OK\r\n"))
            XCTAssertTrue(response.hasSuffix("\r\n\r\n"))
            XCTAssertTrue(response.contains("Cache-Control: no-store\r\n"))
        }
        await fulfillment(of: [done], timeout: 8)
        XCTAssertTrue(server.isInstallSessionActive(within: 600))
        let (ipa, _) = try await URLSession.shared.data(from: current)
        XCTAssertEqual(ipa, try Data(contentsOf: package))
    }

    func testTransferRetryReleasesServer() async throws {
        let package = try fixture("device.ipa")
        let server = LocalInstallServer.shared
        let base = try server.start(ipaLocalURL: package, localOnly: true, updatingSelf: true)
        defer { server.stop() }
        XCTAssertTrue(server.isInstallSessionActive(within: 600))
        let payload = try XCTUnwrap(server.payloadURL(for: base))
        var probe = URLRequest(url: payload)
        probe.httpMethod = "HEAD"
        let (body, response) = try await URLSession.shared.data(for: probe)
        XCTAssertTrue(body.isEmpty)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Length"),
                       String(try Data(contentsOf: package).count))
        // Let the normal EOF cleanup window elapse. HEAD must leave the listener running.
        try await Task.sleep(nanoseconds: 2_500_000_000)
        XCTAssertTrue(server.isInstallSessionActive(within: 600))
        let (data, _) = try await URLSession.shared.data(from: payload)
        XCTAssertEqual(data, try Data(contentsOf: package))
        try await Task.sleep(nanoseconds: 500_000_000)
        let (retry, _) = try await URLSession.shared.data(from: payload)
        XCTAssertEqual(retry, data)
        for _ in 0..<60 {
            if !server.isInstallSessionActive(within: 600) { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTFail("完整传输后未释放服务")
    }

    @MainActor
    func testHTTPErrorDoesNotTriggerImport() async throws {
        let package = try fixture("device.ipa")
        let server = LocalInstallServer.shared
        let base = try server.start(ipaLocalURL: package, updatingSelf: true)
        defer { server.stop() }
        let manager = DownloadManager.shared
        let previous = manager.onDownloadComplete
        manager.onDownloadComplete = { _ in XCTFail("HTTP 错误响应触发了自动导入") }
        defer { manager.onDownloadComplete = previous }
        var created: DownloadTask?
        manager.startDownload(urlString: base.appendingPathComponent("missing.zip").absoluteString) { created = $0 }
        let id = try XCTUnwrap(created?.id)
        defer { manager.cancelDownload(id: id) }
        try await waitForDownload(id, in: UserDefaultsStore(), status: .failed)
        let failed = try XCTUnwrap(manager.taskModels[id])
        XCTAssertTrue(failed.error?.contains("404") == true)
        XCTAssertTrue(failed.destinationPath.isEmpty)
        XCTAssertNil(failed.resumeData)
        XCTAssertEqual(failed.retryCount, 0)
    }

    func testInstallTransfer() async throws {
        try await checkInstallTransfer(localOnly: false)
    }

    private func checkInstallTransfer(localOnly: Bool) async throws {
        let package = try fixture("device.ipa")
        let server = LocalInstallServer.shared
        let base = try server.start(ipaLocalURL: package, localOnly: localOnly)
        defer { server.stop() }
        XCTAssertEqual(base.host, "127.0.0.1")
        let payload = try XCTUnwrap(server.payloadURL(for: base))
        let info = try XCTUnwrap(IPAParser().lightweightAppInfo(from: package))
        let manifest = Installer.shared.generateLocalManifestData(
            bundleID: info.bundleID, name: info.name, version: info.version, payloadURL: payload)
        server.cacheManifest(manifest)
        if localOnly {
            XCTAssertTrue(Installer.verifyManifest(base.appendingPathComponent("manifest.plist"), expected: manifest))
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (served, response) = try await session.data(from: base.appendingPathComponent("manifest.plist"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(served, manifest)
        let (contents, ipaResponse) = try await session.data(from: payload)
        XCTAssertEqual((ipaResponse as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(contents, try Data(contentsOf: package))
        if !localOnly { try await checkDownload(from: payload, expected: contents) }
    }

    /// 使用真实 URLSession 走下载、立即暂停/恢复、文件校验和删除，不调用系统安装器。
    @MainActor
    private func checkDownload(from url: URL, expected: Data) async throws {
        let downloads = DownloadManager.shared
        let previous = downloads.onDownloadComplete
        defer { downloads.onDownloadComplete = previous }
        let finished = expectation(description: "Local IPA downloaded after resume")
        downloads.onDownloadComplete = { _ in finished.fulfill() }
        let referer = "https://example.org/downloads"
        var created: DownloadTask?
        downloads.startDownload(urlString: url.absoluteString, referer: referer) { created = $0 }
        let id = try XCTUnwrap(created?.id)
        defer {
            if downloads.taskModels[id] != nil { downloads.cancelDownload(id: id) }
        }
        downloads.pauseDownload(id: id)
        XCTAssertEqual(downloads.taskModels[id]?.status, .paused)
        downloads.resumeDownload(id: id)
        await fulfillment(of: [finished], timeout: 20)
        let task = try XCTUnwrap(downloads.taskModels[id])
        XCTAssertEqual(task.status, .completed, task.error ?? "Incomplete")
        XCTAssertEqual(task.referer, referer)
        XCTAssertEqual(task.progress, 1)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: task.destinationPath)), expected)
        // 落盘在独立串行队列上。必须先看到已完成记录，才能确定后面的空结果来自删除。
        let store = UserDefaultsStore()
        try await waitForDownload(id, in: store, status: .completed)
        downloads.cancelDownload(id: id)
        XCTAssertNil(downloads.taskModels[id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: task.destinationPath))
        try await waitForDownload(id, in: store, status: nil)
    }

    @MainActor
    private func waitForDownload(_ id: UUID, in store: UserDefaultsStore,
                                 status: DownloadTask.Status?) async throws {
        for _ in 0..<100 {
            if store.loadDownloadTasks().first(where: { $0.id == id })?.status == status { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("下载任务持久化状态不匹配 \(String(describing: status))")
    }
}

// Simulator only. Trust exactly the throwaway root from this test, retaining hostname validation.
private final class TestLoopbackTrust: NSObject, URLSessionDelegate, @unchecked Sendable {
    let root: SecCertificate
    init(root: SecCertificate) { self.root = root }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard [LoopbackDomain.localHost, "localhost", "127.0.0.1", "::1", "[::1]"].contains(challenge.protectionSpace.host),
              let trust = challenge.protectionSpace.serverTrust,
              SecTrustSetAnchorCertificates(trust, [root] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustEvaluateWithError(trust, nil) else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}

extension SigningWorkflowTests {
    @MainActor
    func testInstallAudioMixing() throws {
        let session = AVAudioSession.sharedInstance()
        let previous = (session.category, session.mode, session.categoryOptions)
        defer { try? session.setCategory(previous.0, mode: previous.1, options: previous.2) }
        try BackgroundAudioKeepAlive.configureAudioSession(session)
        XCTAssertEqual(session.mode, .default)
        XCTAssertTrue(session.categoryOptions.contains(.mixWithOthers))
        XCTAssertFalse(session.categoryOptions.contains(.duckOthers))
        XCTAssertFalse(session.categoryOptions.contains(.interruptSpokenAudioAndMixWithOthers))
    }

    func testLoopbackHTTPS() async throws {
        let credentials = try LoopbackTLS.generate()
        let profile = try PropertyListSerialization.propertyList(from: credentials.profile(), format: nil)
        let payloads = try XCTUnwrap((profile as? [String: Any])?["PayloadContent"] as? [[String: Any]])
        XCTAssertEqual(payloads.count, 1)
        XCTAssertEqual(payloads.first?["PayloadType"] as? String, "com.apple.security.root")
        XCTAssertEqual(payloads.first?["PayloadContent"] as? Data, credentials.root)
        let root = try XCTUnwrap(SecCertificateCreateWithData(nil, credentials.root as CFData))
        XCTAssertTrue(LoopbackDomain.accepts(["127.0.0.1", "::1"]))
        XCTAssertFalse(LoopbackDomain.accepts([]))
        XCTAssertTrue(LoopbackDomain.accepts(["::ffff:127.0.0.1", "0:0:0:0:0:0:0:1"]))
        XCTAssertFalse(LoopbackDomain.accepts(["::ffff:192.0.2.1"]))
        XCTAssertFalse(LoopbackDomain.accepts(["64:ff9b::7f00:1", "::1"]))
        XCTAssertFalse(LoopbackDomain.accepts(["198.18.0.1", "127.0.0.1"]))
        XCTAssertFalse(LoopbackDomain.accepts(["127.0.0.1", "192.0.2.1"]))
        let identity = try credentials.identity()
        var leaf: SecCertificate?
        XCTAssertEqual(SecIdentityCopyCertificate(identity, &leaf), errSecSuccess)
        let certificate = try XCTUnwrap(leaf)
        let policy = SecPolicyCreateSSL(true, LoopbackDomain.host as CFString)
        var result: SecTrust?
        XCTAssertEqual(SecTrustCreateWithCertificates(certificate, policy, &result), errSecSuccess)
        let trust = try XCTUnwrap(result)
        XCTAssertEqual(SecTrustSetAnchorCertificates(trust, [root] as CFArray), errSecSuccess)
        XCTAssertTrue(SecTrustEvaluateWithError(trust, nil))
        let server = LocalInstallServer.shared
        let package = try fixture("device.ipa")
        let base = try server.start(ipaLocalURL: package, tlsIdentity: identity)
        let domainURL = try XCTUnwrap(LoopbackDomain.manifestURL(base: base))
        XCTAssertEqual(domainURL.host, "ipa-gan.backloop.dev")
        XCTAssertEqual(domainURL.port, base.port)
        defer { server.stop() }
        XCTAssertEqual(base.scheme, "https")
        XCTAssertEqual(base.host, "localhost")
        let payload = try XCTUnwrap(server.payloadURL(for: base))
        let manifest = Installer.shared.generateLocalManifestData(
            bundleID: "com.example.test", name: "Example", version: "1", payloadURL: payload)
        server.cacheManifest(manifest)
        let session = URLSession(configuration: .ephemeral, delegate: TestLoopbackTrust(root: root), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let port = try XCTUnwrap(base.port)
        for host in ["localhost", "127.0.0.1", "[::1]"] {
            let url = try XCTUnwrap(URL(string: "https://\(host):\(port)/manifest.plist"))
            let (xml, _) = try await session.data(from: url)
            XCTAssertEqual(xml, manifest, host)
        }
        let (ipa, _) = try await session.data(from: payload)
        XCTAssertEqual(ipa, try Data(contentsOf: package))
    }
}

extension SigningWorkflowTests {
    func testDNSRegistrationDeadline() {
        let callbacks = DispatchGroup()
        var retries = 0
        // 已结束的请求（包括系统明确拒绝）不可重新提交。
        let complete = InstallDNS.waitForCallbacks(callbacks, retryAt: .now(), deadline: .now() + 1) {
            retries += 1
        }
        XCTAssertEqual(complete, .success)
        XCTAssertEqual(retries, 0)

        callbacks.enter()
        let reconnected = InstallDNS.waitForCallbacks(callbacks, retryAt: .now(), deadline: .now() + 1) {
            retries += 1
            callbacks.leave()
        }
        XCTAssertEqual(reconnected, .success)
        XCTAssertEqual(retries, 1)

        callbacks.enter()
        defer { callbacks.leave() }
        let stalled = InstallDNS.waitForCallbacks(callbacks, retryAt: .now(), deadline: .now() + .milliseconds(100)) {
            retries += 1
        }
        XCTAssertEqual(stalled, .timedOut)
        XCTAssertEqual(retries, 2)
        let expired = InstallDNS.waitForCallbacks(callbacks, retryAt: .now() + 1, deadline: .now()) {
            XCTFail("不能在截止时间后重连")
        }
        XCTAssertEqual(expired, .timedOut)
    }

    private func logDNSRegistration() {
        for entry in ExternalDeliveryJournal.getEntries().suffix(18)
            where entry.event.contains(".local") || entry.event.contains("回环 DNS") {
            print("DNS-SD check: \(entry.event)")
        }
    }

    func testLocalProfileStatus() async throws {
        defer { logDNSRegistration() }
        let defaults = UserDefaults.standard
        let original = [Installer.localOnlyKey, InstallDNS.key].map { ($0, defaults.object(forKey: $0)) }
        defer {
            for (key, value) in original { defaults.set(value, forKey: key) }
            InstallDNS.stop()
        }
        defaults.set(true, forKey: Installer.localOnlyKey)
        defaults.set(false, forKey: InstallDNS.key)
        XCTAssertEqual(LoopbackTLS.profileStatus(dns: false).1, "未启用")
        defaults.set(true, forKey: InstallDNS.key)
        // 模拟器未导出或信任本机 CA，证书未就绪也要真正检查本机 DNS。
        let result = LoopbackTLS.profileStatus(dns: true)
        XCTAssertEqual(result.0, "请导出并信任 Local Test CA")
        XCTAssertEqual(result.1, "已验证 .local 注册和本机解析")
    }

    func testIndependentDNS() async throws {
        defer { logDNSRegistration() }
        let credentials = try LoopbackTLS.generate(local: true)
        let root = try XCTUnwrap(SecCertificateCreateWithData(nil, credentials.root as CFData))
        let identity = try credentials.identity()
        XCTAssertFalse(LoopbackTLS.trusted(identity, host: LoopbackDomain.localHost))
        var leaf: SecCertificate?
        XCTAssertEqual(SecIdentityCopyCertificate(identity, &leaf), errSecSuccess)
        let certificate = try XCTUnwrap(leaf)
        for host in [LoopbackDomain.localHost, "localhost", LoopbackDomain.host] {
            var result: SecTrust?
            let policy = SecPolicyCreateSSL(true, host as CFString)
            XCTAssertEqual(SecTrustCreateWithCertificates(certificate, policy, &result), errSecSuccess)
            let trust = try XCTUnwrap(result)
            XCTAssertEqual(SecTrustSetAnchorCertificates(trust, [root] as CFArray), errSecSuccess)
            XCTAssertEqual(SecTrustEvaluateWithError(trust, nil), host != LoopbackDomain.host)
        }
        let base = try XCTUnwrap(URL(string: "https://localhost:54321"))
        let url = try XCTUnwrap(LoopbackDomain.manifestURL(base: base, independent: true))
        XCTAssertEqual(url.absoluteString, "https://ipa-gan-install.local:54321/manifest.plist")
        defer { InstallDNS.stop() }
        try InstallDNS.verify()
        var checks = 0
        try InstallDNS.verifyCurrentRecord {
            checks += 1
            if checks == 1 {
                InstallDNS.stop()
                try InstallDNS.verify()
                throw AppError.installFailed("过期的解析结果")
            }
        }
        XCTAssertEqual(checks, 2)
        XCTAssertThrowsError(try InstallDNS.verifyCurrentRecord { throw AppError.installFailed("无效地址") })
        let package = try fixture("device.ipa")
        let server = LocalInstallServer.shared
        let origin = try server.start(ipaLocalURL: package, tlsIdentity: identity, independent: true)
        defer { server.stop() }
        let manifest = try XCTUnwrap(LoopbackDomain.manifestURL(base: origin, independent: true))
        let filename = "本机 #1.ipa"
        let asset = try XCTUnwrap(server.payloadURL(for: origin))
        XCTAssertEqual(asset.host, manifest.host)
        XCTAssertEqual(asset.scheme, manifest.scheme)
        XCTAssertEqual(asset.port, manifest.port)
        XCTAssertEqual(LoopbackDomain.payloadURL(base: origin, filename: filename, independent: true)?.lastPathComponent, filename)
        XCTAssertEqual(asset.pathExtension, "ipa")
        XCTAssertEqual(LoopbackDomain.payloadURL(base: origin, filename: filename, independent: false)?.host, "localhost")
        let xml = Installer.shared.generateLocalManifestData(bundleID: "com.example.app", name: "Test", version: "1", payloadURL: asset)
        server.cacheManifest(xml)
        let session = URLSession(configuration: .ephemeral, delegate: TestLoopbackTrust(root: root), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (received, _) = try await session.data(from: manifest)
        let plist = try PropertyListSerialization.propertyList(from: received, format: nil) as? [String: Any]
        let items = try XCTUnwrap(plist?["items"] as? [[String: Any]])
        let assets = try XCTUnwrap(items.first?["assets"] as? [[String: String]])
        let link = try XCTUnwrap(assets.first?["url"])
        XCTAssertEqual(link, asset.absoluteString)
        var probe = URLRequest(url: asset)
        probe.httpMethod = "HEAD"
        let (_, response) = try await session.data(for: probe)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let (ipa, _) = try await session.data(from: XCTUnwrap(URL(string: link)))
        XCTAssertEqual(ipa, try Data(contentsOf: package))
    }
}
