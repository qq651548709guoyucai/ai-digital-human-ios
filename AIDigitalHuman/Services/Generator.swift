import Foundation
import Combine
import AVFoundation
import Photos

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
        history.add(TaskRecord(id: recordID, modelID: model.id, modelName: model.name, status: "RUNNING"))

        // 必填项本地校验：缺任意必填参数直接拦下，不浪费一次网络请求
        var missing: [String] = []
        for p in model.params where p.required {
            let typed = (values[p.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let hasMedia = media.contains { $0.paramKey == p.key }
            if typed.isEmpty && !hasMedia { missing.append(p.label) }
        }
        if !missing.isEmpty {
            let msg = "缺少必填项：" + missing.joined(separator: "、")
            appendLog("❌ " + msg)
            progressText = "缺少必填项"
            history.update(id: recordID, status: "FAILED", error: msg)
            return
        }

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
        // 云端排队可能很久，超时下限放宽到 30 分钟（配置里更短也按 30 分钟算）
        let effectiveTimeout = max(policy.timeoutSec, 1800)
        let deadline = Date().addingTimeInterval(Double(effectiveTimeout))
        var lastStatus = ""
        while true {
            if Task.isCancelled { break }
            if Date() > deadline {
                appendLog("❌ 任务超时（\(effectiveTimeout)s）")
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

    // MARK: - 一键成片：文案 → 语音克隆 → 数字人对口型 → 视频

    /// 全自动串起来：先跑 TTS 拿音频，再把音频喂给数字人模型，最后下载视频。
    /// AI 唱歌：上传一首歌 + 选音色 → RVC 翻唱生成歌声 → 数字人对口型 → 出唱歌视频。
    /// 两个 RunningHub 应用 ID 已内置验证通过，用户无需填写。
    func generateSinging(song: URL, voice: String, image: URL, prompt: String) async {
        // 内置应用：RVC 翻唱（出歌声）+ 数字人对口型（出视频）
        let rvc = ModelSpec(id: "sing_rvc", name: "RVC翻唱", category: "singing",
                            kind: "ai_app", appID: "2073040724471406593", instanceType: "plus")
        let lip = ModelSpec(id: "sing_lipsync", name: "数字人唱歌", category: "singing",
                            kind: "ai_app", appID: "1991507472798138370", instanceType: "plus")

        let cfg = configStore.config
        guard !cfg.api.apiKey.trimmingCharacters(in: .whitespaces).isEmpty else {
            appendLog("❌ 请先在设置里填写 RunningHub API Key")
            progressText = "缺少 Key"
            return
        }

        isRunning = true
        defer { isRunning = false }
        let client = APIClient(
            apiKey: cfg.api.apiKey,
            baseURL: cfg.api.backend == "local" ? cfg.api.local.baseURL : cfg.api.baseURL,
            endpoints: (cfg.api.backend == "local" && !cfg.api.local.endpoints.isEmpty)
                ? cfg.api.local.endpoints : registry.config.api.endpoints
        )

        let recordID = UUID()
        history.add(TaskRecord(id: recordID, modelID: "singing", modelName: "AI唱歌 · \(voice)", status: "RUNNING"))
        appendLog("=== AI 唱歌开始 ===")
        appendLog("音色：\(voice)")

        // ① 上传歌曲
        progressText = "① 上传歌曲"
        appendLog("① 上传歌曲…")
        let songName: String
        do {
            songName = try await client.upload(fileURL: song).fileName
        } catch {
            appendLog("❌ 歌曲上传失败: \(error.localizedDescription)")
            progressText = "上传失败"
            history.update(id: recordID, status: "FAILED", error: "歌曲上传失败")
            return
        }

        // ② RVC 翻唱 → 得到"用该音色唱的歌"
        progressText = "② 合成歌声"
        appendLog("② RVC 翻唱合成歌声…")
        let rvcNodes = [
            NodeInfo(nodeId: "1", fieldName: "model_name", fieldValue: voice),
            NodeInfo(nodeId: "2", fieldName: "audio", fieldValue: songName)
        ]
        let rvcTaskID: String
        do {
            rvcTaskID = try await submit(client: client, model: rvc, nodes: rvcNodes)
        } catch {
            appendLog("❌ 歌声任务提交失败: \(error.localizedDescription)")
            progressText = "提交失败"
            history.update(id: recordID, status: "FAILED", error: error.localizedDescription)
            return
        }
        appendLog("   歌声任务: \(rvcTaskID)")

        let sungOutputs: [OutputItem]
        do {
            sungOutputs = try await waitOutputs(client: client, taskID: rvcTaskID,
                                                policy: cfg.polling.tts, label: "歌声")
        } catch {
            appendLog("❌ 歌声合成失败: \(error.localizedDescription)")
            progressText = "歌声失败"
            history.update(id: recordID, status: "FAILED", error: error.localizedDescription)
            return
        }
        guard let sungOut = sungOutputs.first, let sungRemote = URL(string: sungOut.fileUrl) else {
            appendLog("❌ 歌声任务没有返回音频")
            history.update(id: recordID, status: "FAILED", error: "无歌声输出")
            return
        }
        appendLog("✅ 歌声完成: \(sungRemote.lastPathComponent)")

        // ③ 下载歌声 → 回传（RunningHub 节点只认本账号的 fileName）
        progressText = "③ 回传歌声"
        let sungExt = sungRemote.pathExtension.isEmpty ? "wav" : sungRemote.pathExtension
        let localSung = FileManager.default.temporaryDirectory
            .appendingPathComponent("singing-\(UUID().uuidString).\(sungExt)")
        do {
            try await client.download(url: sungRemote, to: localSung)
        } catch {
            appendLog("❌ 歌声下载失败: \(error.localizedDescription)")
            history.update(id: recordID, status: "FAILED", error: "歌声下载失败")
            return
        }
        let sungName: String
        do {
            sungName = try await client.upload(fileURL: localSung).fileName
        } catch {
            appendLog("❌ 歌声回传失败: \(error.localizedDescription)")
            history.update(id: recordID, status: "FAILED", error: "歌声回传失败")
            return
        }

        // ④ 上传人像
        progressText = "④ 上传人像"
        appendLog("④ 上传人像…")
        let imageName: String
        do {
            imageName = try await client.upload(fileURL: image).fileName
        } catch {
            appendLog("❌ 人像上传失败: \(error.localizedDescription)")
            history.update(id: recordID, status: "FAILED", error: "人像上传失败")
            return
        }

        // ⑤ 数字人对口型（人像 + 歌声 → 唱歌视频）
        progressText = "⑤ 生成唱歌视频"
        appendLog("⑤ 提交数字人唱歌任务…")
        let singPrompt = prompt.isEmpty
            ? "A person singing a song, with mouth movements and facial expressions matching the singing, natural head movements, close-up shot."
            : prompt
        let lipNodes = [
            NodeInfo(nodeId: "12", fieldName: "image", fieldValue: imageName),
            NodeInfo(nodeId: "14", fieldName: "audio", fieldValue: sungName),
            NodeInfo(nodeId: "27", fieldName: "positive_prompt", fieldValue: singPrompt)
        ]
        let lipTaskID: String
        do {
            lipTaskID = try await submit(client: client, model: lip, nodes: lipNodes)
        } catch {
            appendLog("❌ 视频任务提交失败: \(error.localizedDescription)")
            progressText = "提交失败"
            history.update(id: recordID, status: "FAILED", error: error.localizedDescription)
            return
        }
        appendLog("   任务号: \(lipTaskID)")
        history.update(id: recordID, status: "RUNNING", taskID: lipTaskID)

        let videos: [OutputItem]
        do {
            videos = try await waitOutputs(client: client, taskID: lipTaskID,
                                           policy: cfg.polling.video, label: "视频")
        } catch {
            appendLog("❌ 视频生成失败: \(error.localizedDescription)")
            progressText = "失败"
            history.update(id: recordID, status: "FAILED", error: error.localizedDescription)
            return
        }

        // ⑥ 下载成品
        progressText = "⑥ 下载视频"
        let files = await downloadOutputs(videos, client: client, model: lip, cfg: cfg)
        history.update(id: recordID, status: "SUCCESS", outputFiles: files)
        appendLog("✅ 全部完成")
        progressText = "完成"
    }

    func generateOneShot(digitalHuman inputDH: ModelSpec,
                         tts inputTTS: ModelSpec,
                         text: String,
                         referenceAudio: URL,
                         image: URL) async {
        let dh = idStore.resolve(inputDH)
        let ttsModel = idStore.resolve(inputTTS)

        guard !dh.isPlaceholder, !ttsModel.isPlaceholder else {
            appendLog("❌ 模型 ID 未配置，请先在「设置 → 模型 ID」里填写")
            progressText = "缺少 ID"
            return
        }
        let cfg = configStore.config
        guard !cfg.api.apiKey.trimmingCharacters(in: .whitespaces).isEmpty else {
            appendLog("❌ 请先在设置里填写 RunningHub API Key")
            progressText = "缺少 Key"
            return
        }

        isRunning = true
        defer { isRunning = false }

        let client = APIClient(
            apiKey: cfg.api.apiKey,
            baseURL: cfg.api.backend == "local" ? cfg.api.local.baseURL : cfg.api.baseURL,
            endpoints: (cfg.api.backend == "local" && !cfg.api.local.endpoints.isEmpty)
                ? cfg.api.local.endpoints : registry.config.api.endpoints
        )

        let recordID = UUID()
        history.add(TaskRecord(id: recordID, modelID: dh.id, modelName: "一键成片 · \(dh.name)", status: "RUNNING"))
        appendLog("=== 一键成片开始 ===")
        appendLog("语音：\(ttsModel.name)")
        appendLog("数字人：\(dh.name)")

        // 参考音色时长体检：太长会拖慢克隆甚至超时
        if let asset = try? await AVURLAsset(url: referenceAudio).load(.duration) {
            let sec = Int(asset.seconds.rounded())
            if sec > 60 {
                appendLog("⚠️ 参考音色时长 \(sec)s，建议 10~30s；太长会显著拖慢语音克隆")
            } else {
                appendLog("参考音色时长 \(sec)s")
            }
        }

        // ① 上传参考音色
        progressText = "① 上传参考音色"
        appendLog("① 上传参考音色…")
        let refName: String
        do {
            refName = try await client.upload(fileURL: referenceAudio).fileName
        } catch {
            appendLog("❌ 参考音色上传失败: \(error.localizedDescription)")
            progressText = "上传失败"
            history.update(id: recordID, status: "FAILED", error: "参考音色上传失败")
            return
        }

        // ② 语音克隆
        progressText = "② 合成语音"
        appendLog("② 合成语音…")
        let ttsValues = ["text": text, "reference_audio": refName]
        let ttsNodes = buildNodes(model: ttsModel, values: ttsValues, cfg: cfg)
        guard !ttsNodes.isEmpty else {
            appendLog("❌ 语音参数为空，检查文案是否填写")
            history.update(id: recordID, status: "FAILED", error: "语音参数为空")
            return
        }

        let ttsTaskID: String
        do {
            ttsTaskID = try await submit(client: client, model: ttsModel, nodes: ttsNodes)
        } catch {
            appendLog("❌ 语音任务提交失败: \(error.localizedDescription)")
            progressText = "提交失败"
            history.update(id: recordID, status: "FAILED", error: error.localizedDescription)
            return
        }
        appendLog("   语音任务: \(ttsTaskID)")

        let audioOutputs: [OutputItem]
        do {
            audioOutputs = try await waitOutputs(client: client, taskID: ttsTaskID,
                                                 policy: cfg.polling.tts, label: "语音")
        } catch {
            appendLog("❌ 语音合成失败: \(error.localizedDescription)")
            progressText = "语音失败"
            history.update(id: recordID, status: "FAILED", error: error.localizedDescription)
            return
        }
        guard let audioOut = audioOutputs.first, let audioRemote = URL(string: audioOut.fileUrl) else {
            appendLog("❌ 语音任务没有返回音频")
            history.update(id: recordID, status: "FAILED", error: "无音频输出")
            return
        }
        appendLog("✅ 语音完成: \(audioRemote.lastPathComponent)")

        // ③ 把音频拉回本地再上传（RunningHub 节点只认本账号的 fileName）
        progressText = "③ 回传音频"
        let ext = audioRemote.pathExtension.isEmpty ? "mp3" : audioRemote.pathExtension
        let localAudio = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneshot-\(UUID().uuidString).\(ext)")
        do {
            try await client.download(url: audioRemote, to: localAudio)
        } catch {
            appendLog("❌ 音频下载失败: \(error.localizedDescription)")
            history.update(id: recordID, status: "FAILED", error: "音频下载失败")
            return
        }

        let audioName: String
        do {
            audioName = try await client.upload(fileURL: localAudio).fileName
        } catch {
            appendLog("❌ 音频回传失败: \(error.localizedDescription)")
            history.update(id: recordID, status: "FAILED", error: "音频回传失败")
            return
        }

        // ④ 上传人像图
        progressText = "④ 上传人像"
        appendLog("④ 上传人像…")
        let imageName: String
        do {
            imageName = try await client.upload(fileURL: image).fileName
        } catch {
            appendLog("❌ 人像上传失败: \(error.localizedDescription)")
            history.update(id: recordID, status: "FAILED", error: "人像上传失败")
            return
        }

        // ⑤ 数字人对口型
        progressText = "⑤ 生成视频"
        appendLog("⑤ 提交数字人任务…")
        let dhValues = ["reference_image": imageName, "audio": audioName,
                        "text": text, "prompt": cfg.generation.largeMotion.prompt]
        let dhNodes = buildNodes(model: dh, values: dhValues, cfg: cfg)
        let dhTaskID: String
        do {
            dhTaskID = try await submit(client: client, model: dh, nodes: dhNodes)
        } catch {
            appendLog("❌ 数字人任务提交失败: \(error.localizedDescription)")
            progressText = "提交失败"
            history.update(id: recordID, status: "FAILED", error: error.localizedDescription)
            return
        }
        appendLog("   任务号: \(dhTaskID)")
        history.update(id: recordID, status: "RUNNING", taskID: dhTaskID)

        let videos: [OutputItem]
        do {
            videos = try await waitOutputs(client: client, taskID: dhTaskID,
                                           policy: pollPolicy(model: dh, cfg: cfg), label: "视频")
        } catch {
            appendLog("❌ 视频生成失败: \(error.localizedDescription)")
            progressText = "失败"
            history.update(id: recordID, status: "FAILED", error: error.localizedDescription)
            return
        }

        // ⑥ 下载成品
        progressText = "⑥ 下载视频"
        let files = await downloadOutputs(videos, client: client, model: dh, cfg: cfg)
        history.update(id: recordID, status: "SUCCESS", outputFiles: files)
        appendLog("✅ 全部完成")
        progressText = "完成"
    }

    /// 统一提交入口
    private func submit(client: APIClient, model: ModelSpec, nodes: [NodeInfo]) async throws -> String {
        if model.kind == "ai_app" {
            return try await client.runAIApp(appID: model.appID ?? "", nodes: nodes,
                                             instanceType: model.instanceType)
        }
        return try await client.runWorkflow(workflowID: model.workflowID ?? "", nodes: nodes,
                                            instanceType: model.instanceType)
    }

    /// 轮询到出结果；网络抖动会重试，任务失败/超时/取消抛错。
    private func waitOutputs(client: APIClient, taskID: String,
                             policy: PollPolicy, label: String) async throws -> [OutputItem] {
        let effectiveTimeout = max(policy.timeoutSec, 1800)
        let deadline = Date().addingTimeInterval(Double(effectiveTimeout))
        var netErrors = 0
        var polls = 0
        var emptySuccess = 0
        var lastSeen = ""
        while true {
            if Task.isCancelled { throw APIError.cancelled }
            if Date() > deadline {
                throw APIError.network("\(label)超时（\(effectiveTimeout)s）")
            }
            do {
                let r = try await client.getOutputs(taskID: taskID)
                if r.status.rawValue != lastSeen {
                    lastSeen = r.status.rawValue
                    appendLog("\(label)状态：\(lastSeen)")
                }
                switch r.status {
                case .success:
                    if r.outputs.isEmpty {
                        // 已成功但输出地址还没就绪，再等几轮
                        emptySuccess += 1
                        progressText = "\(label)：已完成，等待输出地址"
                        if emptySuccess >= 6 { return [] }
                    } else {
                        return r.outputs
                    }
                case .failed:
                    throw APIError.network("\(label)任务失败：\(r.failedReason ?? "未知原因")")
                case .cancelled:
                    throw APIError.cancelled
                default:
                    polls += 1
                    let waited = polls * max(policy.intervalSec, 1)
                    progressText = "\(label)：\(r.status.rawValue)（已等待 \(waited)s）"
                }
                netErrors = 0
            } catch let e as APIError {
                if case .cancelled = e { throw e }
                if case .network(let m) = e, m.contains("任务失败") { throw e }
                netErrors += 1
                appendLog("⚠️ \(label)查询异常（第 \(netErrors) 次）: \(e.localizedDescription)")
                if netErrors >= 8 { throw APIError.network("\(label)连续查询失败") }
            } catch {
                netErrors += 1
                if netErrors >= 8 { throw error }
            }
            try? await Task.sleep(nanoseconds: UInt64(policy.intervalSec) * 1_000_000_000)
        }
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
                saveToAlbum(dest)
            } catch {
                appendLog("❌ 下载失败: \(error.localizedDescription)")
            }
        }
        NotificationCenter.default.post(name: .downloadsFinished, object: saved)
        return saved
    }

    /// 下载完成后自动把视频/图片存入系统相册；音频不存。
    private func saveToAlbum(_ url: URL) {
        let ext = url.pathExtension.lowercased()
        let isVideo = ["mp4", "mov", "m4v"].contains(ext)
        let isImage = ["jpg", "jpeg", "png", "heic", "webp"].contains(ext)
        guard isVideo || isImage else { return }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async {
                    self.appendLog("📷 相册权限未开，去 设置→隐私→照片 打开")
                }
                return
            }
            PHPhotoLibrary.shared().performChanges {
                if isVideo {
                    _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                } else {
                    _ = PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: url)
                }
            } completionHandler: { ok, err in
                DispatchQueue.main.async {
                    if ok {
                        self.appendLog("📷 已存入相册: \(url.lastPathComponent)")
                    } else {
                        self.appendLog("📷 存相册失败: \(err?.localizedDescription ?? "未知错误")")
                    }
                }
            }
        }
    }

    private static func timestamp() -> String {
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date())
    }
}

extension Notification.Name {
    static let downloadsFinished = Notification.Name("downloadsFinished")
}
