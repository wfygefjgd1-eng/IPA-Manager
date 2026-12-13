import Foundation

struct SigningTask: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var sourceFile: String = ""
    var sourceAppName: String = ""
    var certificateID: UUID?
    var profileID: UUID?
    var outputPath: String?
    var createdAt: Date = Date()

    enum Status: String, Codable {
        case queued
        case processing
        case success
        case failed
    }

    var status: Status = .queued
    var progress: Double = 0
    /// 当前阶段文字（如"正在解压 IPA..."/"正在签名主程序..."/"正在重新打包..."），
    /// 供签名过程页与历史记录展示"正在干什么"。
    var phase: String = ""
    var error: String?

    var statusDescription: String {
        switch status {
        case .queued: return "等待中"
        case .processing: return "处理中"
        case .success: return "成功"
        case .failed: return "失败"
        }
    }
}

extension SigningTask {
    // 218 没有 phase，缺少这个字段时仍须能读取整份历史记录。
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        sourceFile = try values.decode(String.self, forKey: .sourceFile)
        sourceAppName = try values.decode(String.self, forKey: .sourceAppName)
        certificateID = try values.decodeIfPresent(UUID.self, forKey: .certificateID)
        profileID = try values.decodeIfPresent(UUID.self, forKey: .profileID)
        outputPath = try values.decodeIfPresent(String.self, forKey: .outputPath)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        status = try values.decode(Status.self, forKey: .status)
        progress = try values.decode(Double.self, forKey: .progress)
        phase = try values.decodeIfPresent(String.self, forKey: .phase) ?? ""
        error = try values.decodeIfPresent(String.self, forKey: .error)
    }
}
