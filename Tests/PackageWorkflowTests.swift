import XCTest
import ZIPFoundation
@testable import IPA_Manager

final class PackageWorkflowTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    private func package(layout: String = "Payload/Demo.app", name: String = "Demo.ipa") throws -> URL {
        let root = folder.appendingPathComponent("source")
        let app = root.appendingPathComponent(layout)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleDisplayName": "示例", "CFBundleIdentifier": "org.example.demo",
                                    "CFBundleVersion": "42", "CFBundleIconFiles": ["AppIcon"]]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        try data.write(to: app.appendingPathComponent("Info.plist"))
        try Data([1, 2, 3]).write(to: app.appendingPathComponent("AppIcon@3x.png"))
        let archive = folder.appendingPathComponent(name)
        try FileManager.default.zipItem(at: root, to: archive, shouldKeepParent: false)
        return archive
    }

    func testIPAReadsMetadataAndOneIcon() throws {
        let url = try package()
        let icon = folder.appendingPathComponent("icon")
        let result = try IPAParser().parseAppInfo(fileURL: url, iconURL: icon)
        XCTAssertEqual(result.bundleID, "org.example.demo")
        XCTAssertEqual(result.name, "示例")
        XCTAssertEqual(result.size, Int64(try Data(contentsOf: url).count))
        XCTAssertEqual(result.iconPath, icon.path)
        XCTAssertEqual(try Data(contentsOf: icon), Data([1, 2, 3]))
    }

    func testArchivedApplicationLayout() throws {
        let url = try package(layout: "Archive/Products/Applications/Demo.app", name: "含 空格.zip")
        XCTAssertEqual(try IPAParser().parseAppInfo(fileURL: url).build, "42")
    }

    func testEmbeddedBundleIsNotSelectedAsMainApplication() throws {
        let url = try package(layout: "Payload/Main.app/PlugIns/Embedded.app")
        XCTAssertThrowsError(try IPAParser().parseAppInfo(fileURL: url))
    }

    func testDuplicateNamesAndFailedImportPreserveLibraryFiles() throws {
        let url = try package(layout: "Demo.app", name: "\(UUID().uuidString).ipa")
        let library = AppLibrary()
        var imported: [AppInfo] = []
        defer {
            for app in imported {
                try? FileManager.default.removeItem(atPath: app.path)
                if let icon = app.iconPath { try? FileManager.default.removeItem(atPath: icon) }
            }
        }
        imported.append(try library.importFile(url))
        imported.append(try library.importFile(url))
        XCTAssertNotEqual(imported[0].path, imported[1].path)
        let bytes = try Data(contentsOf: url)
        try Data("invalid".utf8).write(to: url)
        XCTAssertThrowsError(try library.importFile(url))
        for app in imported {
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: app.path)), bytes)
        }
        let paths = Set(library.load(.ipa).map(\.path))
        XCTAssertTrue(imported.allSatisfy { paths.contains($0.path) })
    }

    func testManifestUsesArchiveIdentityAndServedPackageRoute() throws {
        let app = try IPAParser().parseAppInfo(fileURL: package())
        let base = try XCTUnwrap(URL(string: "https://127.0.0.1:54321"))
        let data = try Installer.manifest(for: app, base: base)
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let item = try XCTUnwrap((plist["items"] as? [[String: Any]])?.first)
        let metadata = try XCTUnwrap(item["metadata"] as? [String: String])
        XCTAssertEqual(metadata["bundle-identifier"], "org.example.demo")
        XCTAssertEqual(metadata["bundle-version"], "42")
        let assets = try XCTUnwrap(item["assets"] as? [[String: String]])
        XCTAssertEqual(assets, [["kind": "software-package", "url": "https://127.0.0.1:54321/package.ipa"]])
    }
}
