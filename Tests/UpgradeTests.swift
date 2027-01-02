import Combine
import XCTest
@testable import IPA_GaN

final class UpgradeTests: XCTestCase {
    func testMixed214And218Data() throws {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        var task = SigningTask()
        task.phase = "签名完成"
        task.status = .success
        task.outputPath = "/old/app.ipa"
        var history = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(task)) as? [String: Any])
        history.removeValue(forKey: "phase")
        history["log"] = [String]()
        let oldTask = try decoder.decode(SigningTask.self, from: JSONSerialization.data(withJSONObject: history))
        XCTAssertEqual(oldTask.id, task.id)
        XCTAssertEqual(oldTask.outputPath, task.outputPath)
        XCTAssertEqual(oldTask.phase, "")
        XCTAssertEqual(try decoder.decode(SigningTask.self, from: encoder.encode(task)), task)

        var profile = ProvisioningInfo()
        profile.provisionedDevices = ["demo-device"]
        profile.path = "/old/profile.mobileprovision"
        var record = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(profile)) as? [String: Any])
        record.removeValue(forKey: "provisionedDevices")
        let old = try decoder.decode(ProvisioningInfo.self, from: JSONSerialization.data(withJSONObject: record))
        XCTAssertEqual(old.path, profile.path)
        XCTAssertEqual(old.provisionedDevices, [])
        XCTAssertEqual(try decoder.decode(ProvisioningInfo.self, from: encoder.encode(profile)), profile)

        var paused = DownloadTask()
        paused.status = .paused
        paused.referer = "https://example.org/source"
        paused.resumeData = Data([1, 2, 3])
        XCTAssertEqual(try decoder.decode(DownloadTask.self, from: encoder.encode(paused)), paused)
        let previous = try decoder.decode(DownloadTask.self, from: Data(#"{"status":"paused","fileName":"x.ipa"}"#.utf8))
        XCTAssertEqual(previous.status, .paused)
        XCTAssertNil(previous.resumeData)
    }

    func testRepeatedSigningKeepsStableNames() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let signed = root.appendingPathComponent("Signed", isDirectory: true)
        try FileManager.default.createDirectory(at: signed, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // 从外部导入的同格式后缀属于原名。每次重签都只能替换本应用加上的一段。
        let external = root.appendingPathComponent("应用-signed-ABCDEF01.ipa")
        let original = Data([1, 2, 3])
        try original.write(to: external)
        var current = external
        for _ in 0..<32 {
            let next = SignedPackageName.output(for: current, in: signed)
            XCTAssertTrue(next.lastPathComponent.hasPrefix("应用-signed-ABCDEF01-signed-"))
            XCTAssertEqual(next.lastPathComponent.utf8.count, external.lastPathComponent.utf8.count + 16)
            XCTAssertEqual(next.pathExtension, "ipa")
            try original.write(to: next, options: .withoutOverwriting)
            current = next
        }
        XCTAssertEqual(try Data(contentsOf: external), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: signed.path).count, 32)

        let legacy = signed.appendingPathComponent("GaN" + String(repeating: "-signed-1234ABCD", count: 14) + ".ipa")
        try original.write(to: legacy)
        let replacement = SignedPackageName.output(for: legacy, in: signed)
        XCTAssertEqual(legacy.lastPathComponent.utf8.count, replacement.lastPathComponent.utf8.count)
        XCTAssertTrue(replacement.lastPathComponent.hasPrefix("GaN-signed-"))
        try original.write(to: replacement, options: .withoutOverwriting)
        XCTAssertEqual(try Data(contentsOf: legacy), original)

        let long = String(repeating: "中文名", count: 26)
        let source = root.appendingPathComponent(long + ".ipa")
        try original.write(to: source)
        let output = SignedPackageName.output(for: source, in: signed)
        let prefix = SignedPackageName.prefix(for: long)
        XCTAssertTrue(output.lastPathComponent.hasPrefix(prefix))
        XCTAssertNotEqual(prefix, SignedPackageName.prefix(for: long + "二"))
        XCTAssertLessThanOrEqual(output.lastPathComponent.utf8.count, 255)
        try original.write(to: output, options: .withoutOverwriting)
        XCTAssertTrue(SignedPackageName.output(for: output, in: signed).lastPathComponent.hasPrefix(prefix))
        let unusual = signed.appendingPathComponent("工具-signed-普通文字.ipa")
        XCTAssertTrue(SignedPackageName.output(for: unusual, in: signed).lastPathComponent.hasPrefix("工具-signed-普通文字-signed-"))
    }

    func testCompletedDownloadSurvivesContainerChange() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("包-12345678.ipa")
        try Data([1, 2, 3]).write(to: file)
        var task = DownloadTask()
        task.destinationPath = "/previous-container/Documents/Downloads/" + file.lastPathComponent
        task.status = .completed
        task.totalBytes = 3
        var mismatch = task
        mismatch.totalBytes = 4
        task.restoreCompletedPath(in: folder)
        mismatch.restoreCompletedPath(in: folder)
        XCTAssertEqual(task.status, .completed)
        XCTAssertEqual(task.destinationPath, file.path)
        XCTAssertEqual(mismatch.status, .failed)
        XCTAssertEqual(task.progress, 1)
        try Data([1]).write(to: file)
        task.restoreCompletedPath(in: folder)
        XCTAssertEqual(task.status, .failed)
        XCTAssertEqual(task.error, "文件大小与下载记录不符")
    }

    @MainActor
    func testDownloadProgressIsRowLocal() async throws {
        let list = DownloadList()
        var first = DownloadTask()
        first.createdAt = Date(timeIntervalSince1970: 1)
        first.status = .downloading
        var second = DownloadTask()
        second.createdAt = Date(timeIntervalSince1970: 2)
        second.status = .paused
        list.restore([first, second])
        XCTAssertEqual(list.items.map(\.id), [second.id, first.id])
        let updated = expectation(description: "Progress reached the active row")
        var listChanges = 0
        var inactiveChanges = 0
        var observations = Set<AnyCancellable>()
        list.objectWillChange.sink { listChanges += 1 }.store(in: &observations)
        list.items[0].objectWillChange.sink { inactiveChanges += 1 }.store(in: &observations)
        list.items[1].objectWillChange.sink { updated.fulfill() }.store(in: &observations)
        for bytes in 1...1000 {
            list.updateProgress(id: first.id, received: Int64(bytes), total: 2000)
        }
        XCTAssertEqual(list[first.id]?.progress, 0.5)
        await fulfillment(of: [updated], timeout: 3)
        XCTAssertEqual(listChanges, 0)
        XCTAssertEqual(inactiveChanges, 0)
        list.remove([first.id, second.id])
        XCTAssertEqual(listChanges, 1)
        XCTAssertTrue(list.items.isEmpty)
        XCTAssertNil(list[first.id])
        withExtendedLifetime(observations) {}
    }

    @MainActor
    func testPipelineProgressIsOverlayLocal() {
        let state = AppState.shared
        let savedImport = state.importProgress
        let savedPipeline = state.autoPipelineStatus
        let savedTasks = state.signingTasks
        defer {
            state.importProgress = savedImport
            state.autoPipelineStatus = savedPipeline
            state.signingTasks = savedTasks
        }

        state.importProgress = nil
        state.autoPipelineStatus = nil

        var appChanges = 0
        var overlayChanges = 0
        var observations = Set<AnyCancellable>()
        state.objectWillChange.sink { appChanges += 1 }.store(in: &observations)
        state.pipelineStore.objectWillChange.sink { overlayChanges += 1 }.store(in: &observations)

        for step in 1...50 {
            state.importProgress = ImportProgress(
                fileName: "Demo.ipa",
                currentIndex: 1,
                totalCount: 1,
                phase: "解压中…",
                progress: Double(step) / 50.0
            )
        }
        // isImporting 只在 nil -> 非 nil 翻转一次，其余 49 次字节进度不触发根 AppState 重绘。
        XCTAssertTrue(state.isImporting)
        XCTAssertEqual(appChanges, 1)
        XCTAssertEqual(overlayChanges, 50)

        let signingTask = SigningTask()
        state.signingTasks.append(signingTask)
        let idx = state.signingTasks.count - 1
        for step in 1...20 {
            state.signingTasks[idx].progress = Double(step) / 20.0
            state.signingTasks[idx].phase = "正在重新打包…"
            state.autoPipelineStatus = AppState.AutoPipelineStatus(
                appName: "Demo",
                stage: .signing,
                phase: "正在签名…",
                detail: "正在重新打包…",
                progress: Double(step) / 20.0
            )
        }
        XCTAssertEqual(appChanges, 1)
        XCTAssertEqual(overlayChanges, 70)

        state.importProgress = nil
        state.autoPipelineStatus = nil
        XCTAssertFalse(state.isImporting)
        XCTAssertEqual(appChanges, 2)

        var broken = AppInfo()
        broken.name = "Broken"
        broken.bundleID = ""
        XCTAssertFalse(state.enqueueAutoSignAndInstall(broken, persist: false))
        withExtendedLifetime(observations) {}
    }
}
