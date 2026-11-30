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

    init(fileUrl: String, fileType: String = "", taskCostTime: String = "",
         nodeId: String = "", consumeCoins: String = "") {
        self.fileUrl = fileUrl
        self.fileType = fileType
        self.taskCostTime = taskCostTime
        self.nodeId = nodeId
        self.consumeCoins = consumeCoins
    }

    enum CodingKeys: String, CodingKey {
        case fileUrl, url, fileType, outputType, taskCostTime, nodeId, consumeCoins
    }

    /// v1 输出用 fileUrl/fileType，v2 输出用 url/outputType，两种都兼容。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let v1 = try? c.decode(String.self, forKey: .fileUrl)
        let v2 = try? c.decode(String.self, forKey: .url)
        self.fileUrl = v1 ?? v2 ?? ""
        let t1 = try? c.decode(String.self, forKey: .fileType)
        let t2 = try? c.decode(String.self, forKey: .outputType)
        self.fileType = t1 ?? t2 ?? ""
        self.taskCostTime = (try? c.decode(String.self, forKey: .taskCostTime)) ?? ""
        self.nodeId = (try? c.decode(String.self, forKey: .nodeId)) ?? ""
        self.consumeCoins = (try? c.decode(String.self, forKey: .consumeCoins)) ?? ""
    }

    /// 手动编码：CodingKeys 里的 url/outputType 无对应存储属性，
    /// 自动合成 Encodable 会失败，这里只写实际存在的字段。
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(fileUrl, forKey: .fileUrl)
        try c.encode(fileType, forKey: .fileType)
        try c.encode(taskCostTime, forKey: .taskCostTime)
        try c.encode(nodeId, forKey: .nodeId)
        try c.encode(consumeCoins, forKey: .consumeCoins)
    }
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

    /// 兼容两种响应：
    /// 1) 旧格式 {code, msg, data}
    /// 2) v2 裸对象 {taskId, status, ...}，此时整体视作 data
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)

        var parsedCode: Int?
        if let i = try? c.decode(Int.self, forKey: .code) {
            parsedCode = i
        } else if let s = try? c.decode(String.self, forKey: .code) {
            parsedCode = Int(s)
        }

        if let code = parsedCode {
            self.code = code
            self.msg = (try? c.decode(String.self, forKey: .msg)) ?? ""
            self.data = try? c.decodeIfPresent(T.self, forKey: .data)
        } else {
            self.code = 0
            self.msg = ""
            self.data = try? T(from: decoder)
        }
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
