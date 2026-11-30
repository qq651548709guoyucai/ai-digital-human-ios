import Foundation
import Combine

/// 单个媒体输入：来自相册或文件选择器的本地文件 URL。
struct MediaInput {
    var localURL: URL
    var paramKey: String          // 对应 ParamSpec.key
    var kind: String              // image / audio
}

/// 生成协调器（@MainActor：直接驱动 UI 状态）。
@MainActor
final class Generator: ObservableObject {
    @Published var isRunning = false
    @Published var log: [String] = []
    @Published var progressText: String = "就绪"

    private var configStore: ConfigStore
    private var registry: ModelRegistry
    private var idStore: ModelIDStore
    private var runningTasks: [UUID: Task<Void, Never>] = [:]
    private let history = HistoryStore.shared

    init(configStore: ConfigStore, registry: ModelRegistry,
         idStore: ModelIDStore = .shared) {
        self.configStore = configStore
        self.registry = registry
        self.idStore = idStore
    }

    func appendLog(_ s: String) {
        log.append(s)
        if log.count > 500 { log.removeFirst(log.count - 500) }
    }

    /// 启动一次生成。values: 文本类参数；media: 图片/音频文件。
    /// inputModel 会先套用用户在 App 内填写的 ID 覆盖表。
    func generate(model inputModel: ModelSpec, values: [String: String], media: [MediaInput]) async {
        let model = idStore.resolve(inputModel)
        guard !model.isPlaceholder else {
            appendLog("❌ 模型 \(model.name) 还没有填 ID，请点「填写 ID」输入 RunningHub 应用/工作流 ID")
            progressText = "缺少 ID"
            return
        }
        isRunning = true
        appendLog("=== 开始：\(model.name) ===")
        defer { isRunning = false }

        let recordID = UUID()
        history.add(TaskRecord(modelID: model.id, modelName: model.name, status: "RUNNING"))

        let cfg = configStore.config
        let client = APIClient(
            apiKey: cfg.api.apiKey,
            baseURL: cfg.api.backend == "local" ? cfg.api.local.baseURL : cfg.api.baseURL,
            endpoints: (cfg.api.backend == "local" && !cfg.api.local.endpoints.isEmpty)
                ? cfg.api.local.endpoints : registry.config.api.endpoints
        )

        // 1) 上传媒体，拿到 fileName 替换节点值
        var resolvedValues = values
        for item in media {
            appendLog("上传 \(item.kind): \(item.localURL.lastPathComponent)")
            progressText = "上传中..."
            do {
                let up = try await client.upload(fileURL: item.localURL)
                resolvedValues[item.paramKey] = up.fileName
            } catch {
                appendLog("❌ 上传失败: \(error.localizedDescription)")
                progressText = "上传失败"
                history.update(id: recordID, status: "FAILED", error: error.localizedDescription)
                return
            }
        }

        // 2) 构建 nodeInfoList
        let nodes = buildNodes(model: model, values: resolvedValues, cfg: cfg)
        guard !nodes.isEmpty else {
            appendLog("❌ 没有可提交的节点参数，请检查必填项")
            history.update(id: recordID, status: "FAILED", error: "缺少必填参数")
            return
        }

        // 3) 建任务
        appendLog("提交任务...")
        progressText = "提交任务中..."
        let taskID: String
        do {
            if model.kind == "ai_app" {
                taskID = try await client.runAIApp(appID: model.appID ?? "", nodes: nodes,
                                                   instanceType: model.instanceType)
            } else {
                taskID = try await client.runWorkflow(workflowID: model.workflowID ?? "", nodes: nodes,
                                                      instanceType: model.instanceType)
            }
        } catch {
            appendLog("❌ 提交失败: \(error.localizedDescription)")
            progressText = "提交失败"
            history.update(id: recordID, status: "FAILED", error: error.localizedDescription)
            return
        }
        history.update(id: recordID, status: "RUNNING", taskID: taskID)
        appendLog("✅ 任务已提交: \(taskID)")

        // 4) 轮询（可取消）
        let policy = pollPolicy(model: model, cfg: cfg)
        let deadline = Date().addingTimeInterval(Double(policy.timeoutSec))
        var lastStatus = ""
        while true {
            if Task.isCancelled { break }
            if Date() > deadline {
                appendLog("❌ 任务超时（\(policy.timeoutSec)s）")
                progressText = "超时"
                history.update(id: recordID, status: "FAILED", error: "任务超时")
                return
            }
            let result: TaskResult
            do {
                result = try await client.getOutputs(taskID: taskID)
            } catch {
                appendLog("查询出错: \(error.localizedDescription)")
                try? await Task.sleep(nanoseconds: UInt64(policy.intervalSec) * 1_000_000_000)
                continue
            }
            if result.status.rawValue != lastStatus {
                lastStatus = result.status.rawValue
                appendLog("状态: \(lastStatus)")
                progressText = lastStatus
            }
            if result.status == .success {
                // 5) 下载结果
                let files = await downloadOutputs(result.outputs, client: client, model: model, cfg: cfg)
                history.update(id: recordID, status: "SUCCESS", outputFiles: files)
                break
            } else if result.status == .failed {
                let reason = result.failedReason ?? "未知原因"
                appendLog("❌ 任务失败: \(reason)")
                progressText = "失败"
                history.update(id: recordID, status: "FAILED", error: reason)
                return
            } else if result.status == .cancelled || Task.isCancelled {
                appendLog("已取消")
                history.update(id: recordID, status: "CANCELLED")
                return
            }
            do {
                try await Task.sleep(nanoseconds: UInt64(policy.intervalSec) * 1_000_000_000)
            } catch { break }
        }
        progressText = "完成"
    }

    /// 供外部生成并跟踪（返回可被 cancel 的 Task）。
    func startTracked(model: ModelSpec, values: [String: String], media: [MediaInput],
                      onFinish: @escaping (String) -> Void) -> UUID {
        let rid = UUID()
        let task = Task { [weak self] in
            guard let self else { return }
            await self.generate(model: model, values: values, media: media)
            onFinish(self.progressText)
        }
        runningTasks[rid] = task
        return rid
    }

    func cancel(id: UUID) {
        runningTasks[id]?.cancel()
        runningTasks.removeValue(forKey: id)
    }

    func cancelAll() {
        runningTasks.values.forEach { $0.cancel() }
        runningTasks.removeAll()
        appendLog("已发送取消请求")
    }

    // MARK: - 私有

    private func buildNodes(model: ModelSpec, values: [String: String], cfg: AppConfig) -> [NodeInfo] {
        var nodes: [NodeInfo] = []
        for p in model.params {
            var value = values[p.key] ?? ""
            if value.isEmpty, let from = p.defaultFrom {
                value = resolveDefault(from, cfg: cfg)
            }
            if value.isEmpty, let d = p.default { value = d }
            if p.required && value.isEmpty {
                appendLog("⚠️ 缺少必填项: \(p.label)")
                continue
            }
            if value.isEmpty { continue }
            nodes.append(NodeInfo(nodeId: p.nodeID, fieldName: p.fieldName, fieldValue: value))
        }
        return nodes
    }

    private func resolveDefault(_ dotted: String, cfg: AppConfig) -> String {
        switch dotted {
        case "generation.large_motion.prompt": return cfg.generation.largeMotion.prompt
        case "generation.large_motion.frame_rate": return String(cfg.generation.largeMotion.frameRate)
        case "generation.large_motion.seed": return String(cfg.generation.largeMotion.seed)
        default: return ""
        }
    }

    private func pollPolicy(model: ModelSpec, cfg: AppConfig) -> PollPolicy {
        if model.category == "tts" { return cfg.polling.tts }
        if model.kind == "workflow" || model.id.contains("video") { return cfg.polling.video }
        return cfg.polling.normal
    }

    private func downloadOutputs(_ outputs: [OutputItem], client: APIClient,
                                 model: ModelSpec, cfg: AppConfig) async -> [String] {
        guard !outputs.isEmpty else {
            appendLog("⚠️ 成功但无输出文件")
            return []
        }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent(cfg.output.directory, isDirectory: true)
        let stamp = Self.timestamp()
        var saved: [String] = []
        for (i, item) in outputs.enumerated() {
            guard let url = URL(string: item.fileUrl) else { continue }
            let ext = url.pathExtension.isEmpty ? (item.fileType.isEmpty ? "bin" : item.fileType) : url.pathExtension
            let dest = dir.appendingPathComponent("\(model.id)_\(stamp)_\(i).\(ext)")
            do {
                try await client.download(url: url, to: dest)
                saved.append(dest.path)
                appendLog("⬇️ 已下载: \(dest.lastPathComponent)")
            } catch {
                appendLog("❌ 下载失败: \(error.localizedDescription)")
            }
        }
        NotificationCenter.default.post(name: .downloadsFinished, object: saved)
        return saved
    }

    private static func timestamp() -> String {
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date())
    }
}

extension Notification.Name {
    static let downloadsFinished = Notification.Name("downloadsFinished")
}
