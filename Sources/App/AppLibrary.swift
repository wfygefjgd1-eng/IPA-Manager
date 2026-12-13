import Foundation

struct AppLibrary {
    private let files = AppFileManager.shared
    private let manager = FileManager.default

    // The cache contains metadata only. Paths are reconstructed from the current app container.
    private struct Metadata: Codable {
        let size: Int64
        let modified: Date
        let app: AppInfo
        let hasIcon: Bool
    }

    private func cacheFolder(for url: URL, directory: AppFileManager.Directory) -> URL {
        manager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PackageMetadata", isDirectory: true)
            .appendingPathComponent(directory.rawValue, isDirectory: true)
            .appendingPathComponent(url.lastPathComponent, isDirectory: true)
    }

    func load(_ directory: AppFileManager.Directory) -> [AppInfo] {
        files.contents(of: directory)
            .filter { ["ipa", "zip"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .map { url in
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
        if source.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path {
            return try inspect(source, destination: source, directory: .ipa)
        }
        let destination = files.availableURL(in: .ipa, name: source.lastPathComponent)
        let staging = folder.appendingPathComponent(".\(UUID().uuidString)").appendingPathExtension(source.pathExtension)
        defer { try? manager.removeItem(at: staging) }
        try manager.copyItem(at: source, to: staging)
        let app = try inspect(staging, destination: destination, directory: .ipa)
        do {
            try manager.moveItem(at: staging, to: destination)
        } catch {
            try? manager.removeItem(at: cacheFolder(for: destination, directory: .ipa))
            throw error
        }
        return app
    }

    func remove(_ app: AppInfo) throws {
        let url = URL(fileURLWithPath: app.path)
        try files.deleteItem(at: url)
        try? manager.removeItem(at: cacheFolder(for: url, directory: app.isSigned ? .signed : .ipa))
    }

    func inspect(_ source: URL, destination: URL, directory: AppFileManager.Directory) throws -> AppInfo {
        let cache = cacheFolder(for: destination, directory: directory)
        let record = cache.appendingPathComponent("metadata.json")
        let icon = cache.appendingPathComponent("icon")
        let attributes = try source.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = attributes.fileSize.map { Int64($0) }
        let modified = attributes.contentModificationDate
        if source.path == destination.path, let data = try? Data(contentsOf: record),
           let saved = try? JSONDecoder().decode(Metadata.self, from: data),
           saved.size == size, saved.modified == modified,
           !saved.hasIcon || manager.fileExists(atPath: icon.path) {
            var app = saved.app
            app.path = destination.path
            app.iconPath = saved.hasIcon ? icon.path : nil
            return app
        }

        let temp = cache.appendingPathComponent(UUID().uuidString)
        try? manager.createDirectory(at: cache, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: temp) }
        var app = try IPAParser().parseAppInfo(fileURL: source, iconURL: temp, fileSize: size)
        app.path = destination.path
        app.isSigned = directory == .signed
        if app.iconPath != nil {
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
        if let size, let modified {
            let metadata = Metadata(size: size, modified: modified, app: app, hasIcon: app.iconPath != nil)
            try? JSONEncoder().encode(metadata).write(to: record, options: .atomic)
        }
        return app
    }
}
