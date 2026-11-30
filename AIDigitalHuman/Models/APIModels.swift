import Foundation

// MARK: - 上传结果

struct UploadResult {
    var fileName: String       // 用于 ComfyUI 节点 fieldValue
    var downloadURL: String = ""
    var fileType: String = ""
    var size: String = ""
}

// MARK: - 任务结果

enum TaskStatus: String {
    case queued = "QUEUED"
    case running = "RUNNING"
    case success = "SUCCESS"
    case failed = "FAILED"
    case cancelled = "CANCELLED"
}

struct TaskResult {
    var status: TaskStatus
    var outputs: [OutputItem] = []
    var failedReason: String?
}

struct OutputItem: Codable, Identifiable {
    var fileUrl: String
    var fileType: String = ""
    var taskCostTime: String = ""
    var nodeId: String = ""
    var consumeCoins: String = ""
    var id: String { fileUrl }
}

// MARK: - 错误

enum APIError: LocalizedError {
    case code(Int, String)
    case network(String)
    case http(status: Int, body: String)
    case invalidResponse(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .code(let c, let m): return "[\(c)] \(m)"
        case .network(let m): return "网络错误: \(m)"
        case .http(let s, let b): return "HTTP \(s): \(String(b.prefix(200)))"
        case .invalidResponse(let m): return "响应解析失败: \(m)"
        case .cancelled: return "已取消"
        }
    }
}

// MARK: - API 响应（宽松解析）

/// RunningHub 统一响应：code / msg / data。data 形态随接口不同，
/// 这里用泛型 + 宽松解析，避免强类型耦合。
struct ApiEnvelope<T: Decodable>: Decodable {
    var code: Int
    var msg: String = ""
    var data: T?

    enum CodingKeys: String, CodingKey {
        case code, msg, data
    }
}

/// 用于 data 可能是对象、字符串或 null 的场景，按需解析。
struct FlexibleData: Decodable {
    var taskId: String?
    var taskStatus: String?
    var netWssUrl: String?

    enum CodingKeys: String, CodingKey {
        case taskId = "taskId"
        case taskStatus = "taskStatus"
        case netWssUrl = "netWssUrl"
    }
}
