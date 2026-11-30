import Foundation
import Combine

// MARK: - 配置存储（UserDefaults）

/// 配置存沙箱：Bundle 内的 config.json 作默认值，用户改动持久化到 UserDefaults。
final class ConfigStore: ObservableObject {
    @Published var config: AppConfig

    private let defaults = UserDefaults.standard
    private let configKey = "ai_dh_config_v2"

    init() {
        if let data = defaults.data(forKey: configKey),
           let decoded = try? JSONDecoder().decode(AppConfig.self, from: data) {
            self.config = decoded
        } else {
            self.config = Self.loadBundled() ?? AppConfig()
        }
    }

    func save() {
        if let data = try? JSONEncoder().encode(config) {
            defaults.set(data, forKey: configKey)
        }
    }

    func resetToBundled() {
        config = Self.loadBundled() ?? AppConfig()
        defaults.removeObject(forKey: configKey)
    }

    private static func loadBundled() -> AppConfig? {
        guard let url = Bundle.main.url(forResource: "config", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(AppConfig.self, from: data)
    }
}

// MARK: - 模型注册表

final class ModelRegistry {
    let config: ModelsConfig

    init(bundle: Bundle = .main) {
        if let url = bundle.url(forResource: "models", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(ModelsConfig.self, from: data) {
            self.config = decoded
        } else {
            self.config = ModelsConfig()
        }
    }

    func models(category: String? = nil, enabledOnly: Bool = false) -> [ModelSpec] {
        var out = config.models
        if let c = category { out = out.filter { $0.category == c } }
        if enabledOnly { out = out.filter { $0.enabled } }
        out.sort { a, b in
            let oa = config.categories[a.category]?.order ?? 99
            let ob = config.categories[b.category]?.order ?? 99
            return oa < ob
        }
        return out
    }

    func categoryLabel(_ key: String) -> String {
        config.categories[key]?.label ?? key
    }

    func model(id: String) -> ModelSpec? {
        config.models.first { $0.id == id }
    }
}

// MARK: - 历史任务记录

struct TaskRecord: Codable, Identifiable {
    var id: UUID = UUID()
    var modelID: String
    var modelName: String
    var status: String          // PENDING/RUNNING/SUCCESS/FAILED/CANCELLED
    var taskID: String = ""
    var error: String = ""
    var outputFiles: [String] = []
    var createdAt: Date = Date()
}

/// JSON 文件持久化到 Documents（SQLite 无需引入三方库，轻量场景下足够）。
final class HistoryStore {
    static let shared = HistoryStore()
    private let fileURL: URL
    private(set) var records: [TaskRecord] = []
    private let queue = DispatchQueue(label: "history.sync", attributes: .concurrent)

    init(fileURL: URL? = nil) {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        self.fileURL = fileURL ?? docs.appendingPathComponent("history.json")
        load()
        reconcileStale()
    }

    /// App 重启后，内存里负责轮询的 Task 已经不存在，残留的 RUNNING 记录永远等不到结果。
    /// 启动时标为「中断」（而非失败）：有 taskId 的可点「重新查询」同步真实状态，
    /// 没 taskId 的提示未同步。避免把实际已成功的任务误显示成失败。
    private func reconcileStale() {
        var changed = false
        for i in records.indices where records[i].status == "RUNNING" || records[i].status == "PENDING" {
            records[i].status = "INTERRUPTED"
            if records[i].error.isEmpty {
                records[i].error = records[i].taskID.isEmpty
                    ? "中断：App 已重启，任务状态未同步"
                    : "App 已重启，点「重新查询」同步真实状态"
            }
            changed = true
        }
        if changed { persist() }
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let arr = try? JSONDecoder().decode([TaskRecord].self, from: data) else { return }
        records = arr
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(records) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    func add(_ record: TaskRecord) {
        queue.sync(flags: .barrier) {
            records.insert(record, at: 0)
            persist()
        }
    }

    func update(id: UUID, status: String, taskID: String? = nil,
                error: String? = nil, outputFiles: [String]? = nil) {
        queue.sync(flags: .barrier) {
            guard let idx = records.firstIndex(where: { $0.id == id }) else { return }
            records[idx].status = status
            if let t = taskID { records[idx].taskID = t }
            if let e = error { records[idx].error = e }
            if let f = outputFiles { records[idx].outputFiles = f }
            persist()
        }
    }

    func all() -> [TaskRecord] {
        queue.sync { records }
    }

    /// 删除指定记录。alsoDeleteFiles=true 时把记录里的输出文件一起从沙箱删除。
    func remove(ids: Set<UUID>, alsoDeleteFiles: Bool = false) {
        queue.sync(flags: .barrier) {
            let targets = records.filter { ids.contains($0.id) }
            if alsoDeleteFiles {
                for r in targets {
                    for path in r.outputFiles where !path.isEmpty {
                        try? FileManager.default.removeItem(atPath: path)
                    }
                }
            }
            records.removeAll { ids.contains($0.id) }
            persist()
        }
    }

    /// 清空全部历史记录。alsoDeleteFiles=true 时同时删除所有输出文件。
    func removeAll(alsoDeleteFiles: Bool = false) {
        queue.sync(flags: .barrier) {
            if alsoDeleteFiles {
                for r in records {
                    for path in r.outputFiles where !path.isEmpty {
                        try? FileManager.default.removeItem(atPath: path)
                    }
                }
            }
            records.removeAll()
            persist()
        }
    }

    func prune(keepLast: Int) {
        queue.sync(flags: .barrier) {
            if records.count > keepLast {
                records = Array(records.prefix(keepLast))
                persist()
            }
        }
    }
}
