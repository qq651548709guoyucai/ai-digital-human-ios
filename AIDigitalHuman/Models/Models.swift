import Foundation

// MARK: - 配置模型（对齐 config.json）

struct AppConfig: Codable {
    var schemaVersion: String = "2.0"
    var api: ApiConfig = ApiConfig()
    var polling: PollingConfig = PollingConfig()
    var output: OutputConfig = OutputConfig()
    var generation: GenerationConfig = GenerationConfig()
    var ui: UIConfig = UIConfig()
    var history: HistoryConfig = HistoryConfig()

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case api, polling, output, generation, ui, history
    }
}

struct ApiConfig: Codable {
    var backend: String = "runninghub"
    var apiKey: String = ""
    var baseURL: String = "https://www.runninghub.cn"
    var instanceType: String = "plus"
    var local: LocalApiConfig = LocalApiConfig()

    enum CodingKeys: String, CodingKey {
        case backend
        case apiKey = "api_key"
        case baseURL = "base_url"
        case instanceType = "instance_type"
        case local
    }
}

struct LocalApiConfig: Codable {
    var baseURL: String = "http://127.0.0.1:8000"
    var apiKey: String = ""
    var endpoints: [String: String] = [:]   // 为空时回退到 models.json 的端点

    enum CodingKeys: String, CodingKey {
        case baseURL = "base_url"
        case apiKey = "api_key"
        case endpoints
    }
}

struct PollingConfig: Codable {
    var normal: PollPolicy = PollPolicy(intervalSec: 5, timeoutSec: 900)
    var video: PollPolicy = PollPolicy(intervalSec: 10, timeoutSec: 3600)
    var tts: PollPolicy = PollPolicy(intervalSec: 3, timeoutSec: 600)
}

struct PollPolicy: Codable {
    var intervalSec: Int
    var timeoutSec: Int

    enum CodingKeys: String, CodingKey {
        case intervalSec = "interval_sec"
        case timeoutSec = "timeout_sec"
    }
}

struct OutputConfig: Codable {
    var directory: String = "outputs"
    var naming: String = "{model}_{timestamp}"
    var downloadTimeoutSec: Int = 120

    enum CodingKeys: String, CodingKey {
        case directory, naming
        case downloadTimeoutSec = "download_timeout_sec"
    }
}

struct GenerationConfig: Codable {
    var lastMode: String = "digital_human"
    var lastDigitalHumanModel: String = "dh_small"
    var lastTTSModel: String = "tts"
    var lastText: String = ""
    var batchEnabled: Bool = false
    var batchConcurrency: Int = 2
    var delayEnabled: Bool = false
    var delayMinutes: Int = 0
    var largeMotion: LargeMotion = LargeMotion()

    enum CodingKeys: String, CodingKey {
        case lastMode = "last_mode"
        case lastDigitalHumanModel = "last_digital_human_model"
        case lastTTSModel = "last_tts_model"
        case lastText = "last_text"
        case batchEnabled = "batch_enabled"
        case batchConcurrency = "batch_concurrency"
        case delayEnabled = "delay_enabled"
        case delayMinutes = "delay_minutes"
        case largeMotion = "large_motion"
    }
}

struct LargeMotion: Codable {
    var prompt: String = "自然的表情和轻微的头部动作，保持人物主体稳定"
    var frameRate: Int = 24
    var seed: Int = -1

    enum CodingKeys: String, CodingKey {
        case prompt
        case frameRate = "frame_rate"
        case seed
    }
}

struct UIConfig: Codable {
    var theme: String = "dark"
    var language: String = "zh-CN"
    var windowTitle: String = "AI数字人生成系统"

    enum CodingKeys: String, CodingKey {
        case theme, language
        case windowTitle = "window_title"
    }
}

struct HistoryConfig: Codable {
    var dbPath: String = "data/history.db"
    var keepLast: Int = 500

    enum CodingKeys: String, CodingKey {
        case dbPath = "db_path"
        case keepLast = "keep_last"
    }
}

// MARK: - 模型注册表（对齐 models.json）

struct ModelsConfig: Codable {
    var schemaVersion: String = "2.0"
    var api: ModelsApi = ModelsApi()
    var categories: [String: Category] = [:]
    var models: [ModelSpec] = []

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case api, categories, models
    }
}

struct ModelsApi: Codable {
    var baseURL: String = "https://www.runninghub.cn"
    var endpoints: [String: String] = [:]
    var auth: String = "bearer"
    var instanceTypes: [String] = ["default", "plus", "ultra"]

    enum CodingKeys: String, CodingKey {
        case baseURL = "base_url"
        case endpoints, auth
        case instanceTypes = "instance_types"
    }
}

struct Category: Codable {
    var label: String
    var order: Int = 99
}

struct ModelSpec: Codable, Identifiable {
    var id: String
    var name: String
    var category: String
    var kind: String                 // ai_app | workflow
    var appID: String?
    var workflowID: String?
    var enabled: Bool = true
    var instanceType: String = "plus"
    var params: [ParamSpec] = []

    enum CodingKeys: String, CodingKey {
        case id, name, category, kind, enabled, params
        case appID = "app_id"
        case workflowID = "workflow_id"
        case instanceType = "instance_type"
    }

    var targetID: String {
        (kind == "ai_app" ? (appID ?? "") : (workflowID ?? ""))
    }

    var isPlaceholder: Bool {
        targetID.uppercased().contains("REPLACE_ME")
    }
}

struct ParamSpec: Codable, Identifiable {
    var key: String
    var label: String
    var type: String                 // text/textarea/image/audio/integer/select
    var nodeID: String
    var fieldName: String
    var required: Bool = false
    var `default`: String?
    var defaultFrom: String?

    var id: String { key }

    enum CodingKeys: String, CodingKey {
        case key, label, type, required
        case nodeID = "node_id"
        case fieldName = "field_name"
        case `default`
        case defaultFrom = "default_from"
    }

    /// models.json 的 default 既有字符串也有数字（如 frame_rate:24 / seed:-1），
    /// 自定义解码统一转成 String，避免数字触发解码失败导致整个注册表为空。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? key
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? "text"
        nodeID = try c.decode(String.self, forKey: .nodeID)
        fieldName = try c.decode(String.self, forKey: .fieldName)
        required = try c.decodeIfPresent(Bool.self, forKey: .required) ?? false
        if let s = try? c.decode(String.self, forKey: .default) {
            `default` = s
        } else if let i = try? c.decode(Int.self, forKey: .default) {
            `default` = String(i)
        } else {
            `default` = nil
        }
        defaultFrom = try c.decodeIfPresent(String.self, forKey: .defaultFrom)
    }
}

// MARK: - nodeInfoList 节点

struct NodeInfo: Codable {
    var nodeId: String
    var fieldName: String
    var fieldValue: String

    enum CodingKeys: String, CodingKey {
        case nodeId = "nodeId"          // RunningHub 要求驼峰字段名
        case fieldName = "fieldName"
        case fieldValue = "fieldValue"
    }
}
