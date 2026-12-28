import XCTest
import ZIPFoundation
@testable import IPA_GaN

final class PackageWorkflowTests: XCTestCase {
    private let manager = FileManager.default
    private var folder: URL!
    // 有效的 2×2 PNG，覆盖读取和实际缩略图解码。
    private let iconData = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAEklEQVR4nGMQMgmrmLWHAUIBAB00BNV1bk+wAAAAAElFTkSuQmCC")!

    override func setUpWithError() throws {
        folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try manager.removeItem(at: folder)
    }

    private func package(layout: String = "Payload/Demo.app", name: String = "Demo.ipa",
                         identifier: String = "org.example.demo", large: Bool = false) throws -> URL {
        let root = folder.appendingPathComponent(UUID().uuidString)
        let app = root.appendingPathComponent(layout)
        try manager.createDirectory(at: app, withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleDisplayName": "示例", "CFBundleIdentifier": identifier,
                                    "CFBundleVersion": "42", "CFBundleIconFiles": ["AppIcon"]]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        try data.write(to: app.appendingPathComponent("Info.plist"))
        try iconData.write(to: app.appendingPathComponent("AppIcon@3x.png"))
        if large {
            try Data(repeating: 0x41, count: 32 * 1024 * 1024).write(to: app.appendingPathComponent("LargeAsset"))
        }
        let archive = folder.appendingPathComponent(name)
        try manager.zipItem(at: root, to: archive, shouldKeepParent: false, compressionMethod: .deflate)
        return archive
    }

    @MainActor
    func testIPAReadsMetadataAndOneIcon() async throws {
        let url = try package()
        let result = try XCTUnwrap(IPAParser().lightweightParsedAppInfo(from: url))
        defer { try? manager.removeItem(at: result.workDir) }
        XCTAssertEqual(result.info.bundleID, "org.example.demo")
        XCTAssertEqual(result.info.name, "示例")
        XCTAssertEqual(result.info.size, Int64(try Data(contentsOf: url).count))
        let icon = URL(fileURLWithPath: try XCTUnwrap(result.info.iconPath))
        XCTAssertEqual(try Data(contentsOf: icon), iconData)
        XCTAssertNotNil(AppIconView.loadIcon(at: icon.path, targetSize: 48, scale: 2))
    }

    func testMetadataReadOnLargeArchive() throws {
        let url = try package(large: true)
        let extracted = folder.appendingPathComponent("expanded")
        let start = ProcessInfo.processInfo.systemUptime
        try manager.unzipItem(at: url, to: extracted)
        let expandedAt = ProcessInfo.processInfo.systemUptime
        let parsed = try XCTUnwrap(IPAParser().lightweightParsedAppInfo(from: url))
        let finished = ProcessInfo.processInfo.systemUptime
        defer { try? manager.removeItem(at: parsed.workDir) }
        XCTAssertEqual(parsed.info.bundleID, "org.example.demo")
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: parsed.workDir.path), ["icon.png"])
        let asset = extracted.appendingPathComponent("Payload/Demo.app/LargeAsset")
        XCTAssertEqual(AppFileManager.shared.fileSize(at: asset), 32 * 1024 * 1024)
        print(String(format: "32 MiB fixture: full extraction %.2f ms, metadata and icon %.2f ms",
                     (expandedAt - start) * 1000, (finished - expandedAt) * 1000))
    }

    func testArchivedApplicationLayout() throws {
        let url = try package(layout: "Archive/Products/Applications/Demo.app", name: "含 空格.zip")
        let parsed = try XCTUnwrap(IPAParser().lightweightParsedAppInfo(from: url))
        defer { try? manager.removeItem(at: parsed.workDir) }
        XCTAssertEqual(parsed.info.build, "42")
    }

    func testEmbeddedBundleIsNotSelectedAsMainApplication() throws {
        let url = try package(layout: "Payload/Main.app/PlugIns/Embedded.app")
        XCTAssertNil(IPAParser().lightweightAppInfo(from: url))
        XCTAssertNil(IPAParser().lightweightParsedAppInfo(from: url))
        XCTAssertThrowsError(try IPAParser().parseAppInfo(fileURL: url))
    }

    func testSingleEntryExtraction() throws {
        let url = try package()
        let zip = ZipManager.shared
        let paths = try zip.listEntryPaths(archiveURL: url)
        let entry = "Payload/Demo.app/AppIcon@3x.png"
        XCTAssertTrue(paths.contains(entry))
        let output = folder.appendingPathComponent("extracted/icon.png")
        try zip.extractEntry(archiveURL: url, entryPath: entry, to: output)
        XCTAssertEqual(try Data(contentsOf: output), iconData)
        XCTAssertThrowsError(try zip.extractEntry(archiveURL: url, entryPath: "missing.png", to: output))
        XCTAssertEqual(try Data(contentsOf: output), iconData)
    }

    func testDamagedZIPRejectedDuringExtraction() throws {
        let source = folder.appendingPathComponent("fixture.txt")
        let bytes = Data("IPA GaN CRC test fixture".utf8)
        try bytes.write(to: source)
        let url = folder.appendingPathComponent("fixture.zip")
        try manager.zipItem(at: source, to: url, compressionMethod: .none)
        var corrupted = try Data(contentsOf: url)
        let index = try XCTUnwrap(corrupted.range(of: bytes)).lowerBound
        corrupted[index] ^= 1
        try corrupted.write(to: url)
        let zip = ZipManager.shared
        let one = folder.appendingPathComponent("item.txt")
        let all = folder.appendingPathComponent("all")
        XCTAssertThrowsError(try zip.extractEntry(archiveURL: url, entryPath: source.lastPathComponent, to: one))
        XCTAssertFalse(manager.fileExists(atPath: one.path))
        XCTAssertThrowsError(try zip.unzip(archiveURL: url, destinationURL: all))
        XCTAssertFalse(manager.fileExists(atPath: all.path))
        XCTAssertThrowsError(try zip.unzipWithProgress(archiveURL: url, destinationURL: all) { _ in })
        XCTAssertFalse(manager.fileExists(atPath: all.path))
    }

    func testZIPContainingIPA() throws {
        let source = try package()
        let wrapper = folder.appendingPathComponent("下载 文件.zip")
        try manager.zipItem(at: source, to: wrapper)
        let info = try IPAParser().parseAppInfo(fileURL: wrapper)
        XCTAssertEqual(info.bundleID, "org.example.demo")
    }

    @MainActor
    func testImportRollback() async throws {
        let library = AppState.shared
        let name = UUID().uuidString + ".ipa"
        var imported: [AppInfo] = []
        defer {
            library.importedApps.removeAll { item in imported.contains { $0.path == item.path } }
            library.saveState()
            for app in imported {
                try? manager.removeItem(atPath: app.path)
                if let icon = app.iconPath { try? manager.removeItem(atPath: icon) }
            }
        }
        func add(_ url: URL) async throws -> AppInfo {
            try await withCheckedThrowingContinuation { continuation in
                library.importFile(from: url, autoSign: false) { continuation.resume(with: $0) }
            }
        }
        var originals = [Data]()
        for _ in 0..<2 {
            let url = try package(layout: "Demo.app", name: name, identifier: "org.example." + UUID().uuidString)
            originals.append(try Data(contentsOf: url))
            let app = try await add(url)
            imported.append(app)
            try manager.removeItem(at: url)
        }
        XCTAssertNotEqual(imported[0].path, imported[1].path)
        let replacement = try package(name: name, identifier: imported[0].bundleID)
        let updated = try await add(replacement)
        XCTAssertEqual(updated.id, imported[0].id)
        XCTAssertEqual(updated.path, imported[0].path)
        originals[0] = try Data(contentsOf: replacement)
        try manager.removeItem(at: replacement)
        let invalid = folder.appendingPathComponent(name)
        try Data("invalid".utf8).write(to: invalid)
        do {
            _ = try await add(invalid)
            XCTFail("Invalid file was imported")
        } catch {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
        // 当用户直接选择资料库中的损坏文件时，错误分支也不能删除原件。
        let inPlace = AppFileManager.shared.directoryURL(.ipa).appendingPathComponent(UUID().uuidString + ".ipa")
        try manager.copyItem(at: invalid, to: inPlace)
        defer { try? manager.removeItem(at: inPlace) }
        do {
            _ = try await add(inPlace)
            XCTFail("Broken in-place import succeeded")
        } catch {
            XCTAssertEqual(try Data(contentsOf: inPlace), Data("invalid".utf8))
        }
        let restored = UserDefaultsStore().loadImportedApps()
        for (app, bytes) in zip(imported, originals) {
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: app.path)), bytes)
            XCTAssertEqual(restored.first(where: { $0.path == app.path })?.bundleID, app.bundleID)
        }
    }

    func testUnindexed218PackagesOnly() throws {
        let existing = try package(name: "old.ipa")
        let added = try package(name: UUID().uuidString + ".zip")
        let hidden = try package(name: ".staging.ipa")
        let inputs = [existing, added, hidden]
        let recovered = AppState.unindexedImports(in: inputs, excluding: [existing.path])
        defer {
            for app in recovered {
                if let icon = app.iconPath { try? manager.removeItem(atPath: icon) }
            }
        }
        XCTAssertEqual(recovered.map(\.path), [added.path])
        XCTAssertEqual(recovered.first?.bundleID, "org.example.demo")
        XCTAssertTrue(AppState.unindexedImports(in: inputs, excluding: [existing.path, added.path]).isEmpty)
    }

    func testManifestUsesArchiveIdentityAndServedPackageRoute() throws {
        let app = try XCTUnwrap(IPAParser().lightweightAppInfo(from: package()))
        let payload = try XCTUnwrap(URL(string: "http://127.0.0.1:54321/package.ipa"))
        let installer = Installer.shared
        let data = installer.generateLocalManifestData(bundleID: app.bundleID, name: app.name,
                                                       version: app.version, payloadURL: payload)
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let item = try XCTUnwrap((plist["items"] as? [[String: Any]])?.first)
        let metadata = try XCTUnwrap(item["metadata"] as? [String: String])
        XCTAssertEqual(metadata["bundle-identifier"], "org.example.demo")
        XCTAssertEqual(metadata["bundle-version"], "42")
        let assets = try XCTUnwrap(item["assets"] as? [[String: String]])
        XCTAssertEqual(assets, [["kind": "software-package", "url": payload.absoluteString]])
        let external = try XCTUnwrap(installer.generateExternalManifestURL(
            bundleID: app.bundleID, name: app.name, version: app.version, payloadURL: payload))
        let items = URLComponents(url: external, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(external.scheme, "https")
        XCTAssertEqual(items?.first(where: { $0.name == "fetchurl" })?.value, payload.absoluteString)
    }

    func testDownloadContentAndRecovery() throws {
        let ipa = try package()
        let bytes = try Data(contentsOf: ipa)
        var task = DownloadTask()
        task.fileName = ipa.lastPathComponent
        task.destinationPath = ipa.path
        task.totalBytes = -1
        let valid = DownloadManager.validatedDownload(task, at: ipa)
        XCTAssertEqual(valid.status, .completed)
        XCTAssertEqual(valid.totalBytes, Int64(bytes.count))
        XCTAssertEqual(valid.progress, 1)
        task.totalBytes = Int64(bytes.count + 1)
        XCTAssertEqual(DownloadManager.validatedDownload(task, at: ipa).status, .failed)
        task.totalBytes = 0
        let sample = folder.appendingPathComponent("download.bin")
        for body in [Data(), Data("<HTML>错误页面".utf8), Data(bytes.dropLast(22))] {
            try body.write(to: sample)
            let rejected = DownloadManager.validatedDownload(task, at: sample)
            XCTAssertEqual(rejected.status, .failed)
            XCTAssertTrue(rejected.destinationPath.isEmpty)
        }
        try Data("普通文档".utf8).write(to: sample)
        XCTAssertEqual(DownloadManager.validatedDownload(task, at: sample).status, .completed)
        XCTAssertEqual(DownloadManager.sanitizeFileName("%2FDemo.ipa"), "download")
        XCTAssertEqual(DownloadManager.sanitizeFileName("中文%20名称.ipa"), "中文 名称.ipa")

        task.totalBytes = Int64(bytes.count)
        let unique = folder.appendingPathComponent("Demo-1234ABCD.ipa")
        try manager.copyItem(at: ipa, to: unique)
        XCTAssertNil(DownloadManager.existingCompletedFile(for: task, in: folder, excluding: []))
        XCTAssertEqual(DownloadManager.existingCompletedFile(for: task, in: folder,
                       excluding: [ipa.lastPathComponent])?.path, unique.path)
        XCTAssertNil(DownloadManager.existingCompletedFile(for: task, in: folder,
                     excluding: [ipa.lastPathComponent, unique.lastPathComponent]))
        try Data([1]).write(to: unique)
        XCTAssertNil(DownloadManager.existingCompletedFile(for: task, in: folder, excluding: [ipa.lastPathComponent]))
    }

    func testShareDeliveryAcrossContainers() throws {
        let groups = ["primary", "secondary", "empty"].map {
            AppGroup.Container(identifier: $0, url: folder.appendingPathComponent($0))
        }
        let source = try package()
        let copies = Array(groups.prefix(2))
        let saved = try AppGroup.saveIncomingFile(at: source, preferredFileName: "示例.ipa", containers: copies)
        let task = ImportTask(originalFileName: "示例.ipa", storedFileName: saved.storedFileName, type: "ipa")
        XCTAssertFalse(ImportTaskStore.create(task, containers: [groups[2]]))
        XCTAssertTrue(ImportTaskStore.create(task, containers: groups))
        XCTAssertEqual(ImportTaskStore.scanClaimableTasks(containers: groups).count, 1)
        let fallback = [groups[1]]
        let claimed = try IncomingFileScanner.scanAndClaim(containers: fallback)
        XCTAssertEqual(claimed.count, 1)
        let copy = try XCTUnwrap(claimed.first)
        XCTAssertEqual(copy.task.id, task.id)
        XCTAssertEqual(copy.task.status, .processing)
        XCTAssertNotEqual(copy.fileURL, saved.url)
        XCTAssertEqual(try Data(contentsOf: copy.fileURL), try Data(contentsOf: source))
        XCTAssertEqual(IPAParser().lightweightAppInfo(from: copy.fileURL)?.bundleID, "org.example.demo")
        XCTAssertEqual(ImportTaskStore.scanClaimableTasks(containers: fallback).first?.task.status, .processing)
        ImportTaskStore.finish(taskID: task.id, succeeded: false, note: "测试失败回写", containers: groups)
        XCTAssertTrue(ImportTaskStore.scanClaimableTasks(containers: groups).isEmpty)
        XCTAssertTrue(manager.fileExists(atPath: copy.fileURL.path))

        let second = try AppGroup.saveIncomingFile(at: source, preferredFileName: "示例.ipa", containers: copies)
        XCTAssertNotEqual(second.storedFileName, saved.storedFileName)
        let next = ImportTask(originalFileName: "示例.ipa", storedFileName: second.storedFileName, type: "ipa")
        XCTAssertTrue(ImportTaskStore.create(next, containers: copies))
        XCTAssertEqual(IncomingFileScanner.scanAndClaim(containers: groups).map { $0.task.id }, [next.id])
        ImportTaskStore.finish(taskID: next.id, succeeded: true, note: "", containers: groups)
        XCTAssertTrue(ImportTaskStore.scanClaimableTasks(containers: groups).isEmpty)
        for name in ["", ".", "Tasks", "../示例.ipa"] {
            let invalid = ImportTask(originalFileName: name, storedFileName: name, type: "ipa")
            XCTAssertFalse(ImportTaskStore.create(invalid, containers: groups))
        }
    }
}
