import SwiftUI
import Foundation

final class AppState: ObservableObject {
    @Published var installedApps: [AppInfo] = []
    @Published var importedApps: [AppInfo] = []
    @Published var certificates: [CertificateInfo] = []
    @Published var profiles: [ProvisioningInfo] = []
    @Published var signingTasks: [SigningTask] = []

    @Published var selectedCertificate: CertificateInfo?
    @Published var selectedProfile: ProvisioningInfo?

    private let fileManager = AppFileManager.shared
    private let store = UserDefaultsStore()
    private let library = AppLibrary()
    private let signingQueue = DispatchQueue(label: "com.ipamanager.signing", qos: .userInitiated)
    private let libraryQueue = DispatchQueue(label: "com.ipamanager.library", qos: .userInitiated)

    init() {
        loadPersistedState()
        libraryQueue.async {
            let imported = self.library.load(.ipa)
            let signed = self.library.load(.signed)
            DispatchQueue.main.async {
                self.importedApps = imported
                self.installedApps = signed
            }
        }
        DownloadManager.shared.onDownloadComplete = { [weak self] url in
            self?.handleDownloadedFile(at: url)
        }
        Logger.info("AppState 初始化完成")
    }

    private func handleDownloadedFile(at url: URL) {
        Logger.info("下载完成，自动解析: \(url.lastPathComponent)")
        importFile(from: url) { result in
            switch result {
            case .success:
                Logger.info("自动解析成功: \(url.lastPathComponent)")
            case .failure(let error):
                Logger.error("自动解析失败: \(error.localizedDescription)")
            }
        }
    }

    func importFile(from url: URL, completion: @escaping (Result<AppInfo, Error>) -> Void) {
        let accessed = url.startAccessingSecurityScopedResource()
        libraryQueue.async {
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let result = Result { try self.library.importFile(url) }
            DispatchQueue.main.async {
                if case .success(var app) = result {
                    if let index = self.importedApps.firstIndex(where: { $0.path == app.path }) {
                        app.id = self.importedApps[index].id
                        self.importedApps[index] = app
                    } else {
                        self.importedApps.append(app)
                    }
                    completion(.success(app))
                } else {
                    completion(result)
                }
            }
        }
    }

    func signApp(
        _ app: AppInfo,
        certificate: CertificateInfo,
        profile: ProvisioningInfo,
        progress: @escaping (Double) -> Void,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        var task = SigningTask()
        task.sourceFile = app.path
        task.sourceAppName = app.name
        task.certificateID = certificate.id
        task.profileID = profile.id
        task.status = .queued
        signingTasks.append(task)
        saveState()

        let taskID = task.id
        signingQueue.async {
            DispatchQueue.main.async {
                if let index = self.signingTasks.firstIndex(where: { $0.id == taskID }) {
                    self.signingTasks[index].status = .processing
                }
            }

            do {
                let signed = try SigningEngine.shared.sign(
                    sourcePath: app.path,
                    certificate: certificate,
                    profile: profile,
                    progress: { p in
                        DispatchQueue.main.async {
                            progress(p)
                            if let index = self.signingTasks.firstIndex(where: { $0.id == taskID }) {
                                self.signingTasks[index].progress = p
                            }
                        }
                    }
                )

                DispatchQueue.main.async {
                    if let index = self.signingTasks.firstIndex(where: { $0.id == taskID }) {
                        self.signingTasks[index].status = .success
                        self.signingTasks[index].progress = 1.0
                        self.signingTasks[index].outputPath = signed.path
                        self.installedApps.append(signed)
                    }
                    self.saveState()
                    completion(.success(()))
                }
            } catch {
                DispatchQueue.main.async {
                    if let index = self.signingTasks.firstIndex(where: { $0.id == taskID }) {
                        self.signingTasks[index].status = .failed
                        self.signingTasks[index].error = error.localizedDescription
                    }
                    self.saveState()
                    completion(.failure(error))
                }
            }
        }
    }

    func installApp(_ app: AppInfo, certificate: CertificateInfo) async throws {
        guard app.isSigned else {
            throw AppError.installFailed("应用尚未签名")
        }
        try await Installer.shared.install(app: app, certificate: certificate)
    }

    func loadPersistedState() {
        certificates = store.loadCertificates()
        profiles = store.loadProfiles()
        signingTasks = store.loadSigningTasks().map { saved in
            var task = saved
            if task.status == .queued || task.status == .processing {
                task.status = .failed
                task.error = "上次签名已中断"
            }
            return task
        }
    }

    func saveState() {
        store.saveCertificates(certificates)
        store.saveProfiles(profiles)
        store.saveSigningTasks(signingTasks)
    }

    func addCertificate(_ certificate: CertificateInfo) {
        certificates.append(certificate)
        saveState()
    }

    func removeCertificate(_ certificate: CertificateInfo) {
        certificates.removeAll { $0.id == certificate.id }
        if selectedCertificate?.id == certificate.id {
            selectedCertificate = nil
        }
        saveState()
    }

    func addProfile(_ profile: ProvisioningInfo) {
        profiles.append(profile)
        saveState()
    }

    func removeProfile(_ profile: ProvisioningInfo) {
        profiles.removeAll { $0.id == profile.id }
        if selectedProfile?.id == profile.id {
            selectedProfile = nil
        }
        saveState()
    }

    func removeApp(_ app: AppInfo, completion: @escaping (Result<Void, Error>) -> Void) {
        libraryQueue.async {
            let result = Result { try self.library.remove(app) }
            DispatchQueue.main.async {
                if case .success = result {
                    if app.isSigned {
                        self.installedApps.removeAll { $0.id == app.id }
                    } else {
                        self.importedApps.removeAll { $0.id == app.id }
                    }
                }
                completion(result)
            }
        }
    }
}
