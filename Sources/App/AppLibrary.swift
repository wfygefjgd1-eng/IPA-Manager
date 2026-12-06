import Foundation

/// All library mutations run on AppState's serial library queue.
struct AppLibrary {
    private let files = AppFileManager.shared
    private let manager = FileManager.default

    func load(_ directory: AppFileManager.Directory) -> [AppInfo] {
        files.contents(of: directory)
            .filter { ["ipa", "zip"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .compactMap { url in
                do {
                    return try inspect(url, destination: url, directory: directory)
                } catch {
                    Logger.error("无法读取应用 \(url.lastPathComponent): \(error.localizedDescription)")
                    var app = AppInfo()
                    app.name = url.deletingPathExtension().lastPathComponent
                    app.path = url.path
                    app.size = files.fileSize(at: url)
                    app.isSigned = directory == .signed
                    return app
                }
            }
    }

    func importFile(_ source: URL) throws -> AppInfo {
        let folder = files.directoryURL(.ipa)
        if source.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL {
            return try inspect(source, destination: source, directory: .ipa)
        }
        let destination = files.availableURL(in: .ipa, name: source.lastPathComponent)
        let staging = folder.appendingPathComponent(".\(UUID().uuidString)").appendingPathExtension(source.pathExtension)
        defer { try? manager.removeItem(at: staging) }
        try manager.copyItem(at: source, to: staging)
        var app = try inspect(staging, destination: destination, directory: .ipa)
        do {
            try manager.moveItem(at: staging, to: destination)
        } catch {
            if let icon = app.iconPath { try? manager.removeItem(atPath: icon) }
            throw error
        }
        app.path = destination.path
        return app
    }

    func inspect(_ source: URL, destination: URL, directory: AppFileManager.Directory) throws -> AppInfo {
        let cache = manager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PackageIcons").appendingPathComponent(directory.rawValue)
        let temp = cache.appendingPathComponent(UUID().uuidString)
        try? manager.createDirectory(at: cache, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: temp) }
        var app = try IPAParser().parseAppInfo(fileURL: source, iconURL: temp)
        if app.iconPath != nil {
            let icon = cache.appendingPathComponent(destination.lastPathComponent)
            do {
                if manager.fileExists(atPath: icon.path) {
                    _ = try manager.replaceItemAt(icon, withItemAt: temp)
                } else {
                    try manager.moveItem(at: temp, to: icon)
                }
                app.iconPath = icon.path
            } catch {
                app.iconPath = nil
            }
        }
        app.isSigned = directory == .signed
        return app
    }
}
