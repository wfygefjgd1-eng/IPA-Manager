import Foundation
import ZIPFoundation

struct IPAParser {
    func parseAppInfo(fileURL: URL, iconURL: URL? = nil, fileSize: Int64? = nil) throws -> AppInfo {
        guard ["ipa", "zip"].contains(fileURL.pathExtension.lowercased()) else {
            throw AppError.operationFailed("仅支持 IPA 和 ZIP 文件")
        }
        let archive = try Archive(url: fileURL, accessMode: .read)
        var best: (entry: Entry, rank: Int)?
        for entry in archive where entry.type == .file && entry.path.hasSuffix(".app/Info.plist") {
            let parts = entry.path.split(separator: "/", omittingEmptySubsequences: false)
            let parent = parts.dropLast(2).joined(separator: "/")
            guard let rank = ["Payload", "Archive/Products/Applications", ""].firstIndex(of: parent),
                  !entry.path.hasPrefix("/") else { continue }
            if rank < (best?.rank ?? Int.max) {
                best = (entry, rank)
                if rank == 0 { break }
            }
        }
        guard let entry = best?.entry else { throw AppError.operationFailed("未找到应用的 Info.plist") }
        var data = Data()
        let checksum = try archive.extract(entry) { chunk in
            guard data.count + chunk.count <= 16 * 1024 * 1024 else {
                throw AppError.operationFailed("Info.plist 过大")
            }
            data.append(chunk)
        }
        guard checksum == entry.checksum else { throw Archive.ArchiveError.invalidCRC32 }
        let plist = try InfoPlistParser(data: data)
        var app = plist.info
        app.path = fileURL.path
        app.size = fileSize ?? AppFileManager.shared.fileSize(at: fileURL)
        if let iconURL, let name = plist.iconName, !name.isEmpty {
            let prefix = String(entry.path.dropLast("Info.plist".count))
            let icon = archive.lazy.filter { item in
                guard item.type == .file, item.path.hasPrefix(prefix) else { return false }
                let basename = item.path.dropFirst(prefix.count)
                return !basename.contains("/") && basename.hasPrefix(name)
                    && ["png", "jpg", "jpeg"].contains((item.path as NSString).pathExtension.lowercased())
            }.max { $0.path.count < $1.path.count }
            if let icon {
                do {
                    let checksum = try archive.extract(icon, to: iconURL)
                    guard checksum == icon.checksum else { throw Archive.ArchiveError.invalidCRC32 }
                    app.iconPath = iconURL.path
                } catch {
                    try? FileManager.default.removeItem(at: iconURL)
                }
            }
        }
        return app
    }
}
