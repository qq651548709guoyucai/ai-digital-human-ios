import Foundation
import Combine

/// 模型 ID 覆盖表。
///
/// 内置 models.json 里的 app_id / workflow_id 来自原程序的占位符（原程序这部分是加密的），
/// 用户可以在 App 内直接粘贴真实的 RunningHub AI应用 ID 或工作流 ID，
/// 保存在 UserDefaults，立即生效，无需改 JSON、无需重新打包。
final class ModelIDStore: ObservableObject {
    static let shared = ModelIDStore()

    @Published private(set) var ids: [String: String] = [:]

    private let storageKey = "ai_dh_model_ids_v1"
    private let defaults = UserDefaults.standard

    init() {
        if let d = defaults.dictionary(forKey: storageKey) as? [String: String] {
            ids = d
        }
    }

    /// 该模型当前生效的 ID（覆盖值优先，没有则为空）
    func id(for modelID: String) -> String {
        (ids[modelID] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func set(_ id: String, for modelID: String) {
        let v = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if v.isEmpty {
            ids.removeValue(forKey: modelID)
        } else {
            ids[modelID] = v
        }
        defaults.set(ids, forKey: storageKey)
    }

    /// 把用户填的 ID 写进 ModelSpec 副本；没填则原样返回
    func resolve(_ spec: ModelSpec) -> ModelSpec {
        let v = id(for: spec.id)
        guard !v.isEmpty else { return spec }
        var s = spec
        if s.kind == "ai_app" {
            s.appID = v
        } else {
            s.workflowID = v
        }
        return s
    }

    /// 是否已经可用（填了 ID 或不含占位符）
    func isConfigured(_ spec: ModelSpec) -> Bool {
        !resolve(spec).isPlaceholder
    }

    func clearAll() {
        ids = [:]
        defaults.removeObject(forKey: storageKey)
    }
}
