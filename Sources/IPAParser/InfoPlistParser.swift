import Foundation

struct InfoPlistParser {
    let info: AppInfo
    let iconName: String?

    init(data: Data) throws {
        guard let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            throw AppError.operationFailed("无效的 Info.plist")
        }
        var app = AppInfo()
        app.name = plist["CFBundleDisplayName"] as? String ?? plist["CFBundleName"] as? String ?? "未知应用"
        app.bundleID = plist["CFBundleIdentifier"] as? String ?? ""
        app.version = plist["CFBundleShortVersionString"] as? String ?? ""
        app.build = plist["CFBundleVersion"] as? String ?? ""
        app.minimumOSVersion = plist["MinimumOSVersion"] as? String
        info = app

        let icons = plist["CFBundleIcons"] as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        iconName = (primary?["CFBundleIconFiles"] as? [String])?.first
            ?? (plist["CFBundleIconFiles"] as? [String])?.first
    }
}
