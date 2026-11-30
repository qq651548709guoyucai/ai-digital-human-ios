import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var configStore: ConfigStore
    @EnvironmentObject var idStore: ModelIDStore
    @State private var registry = ModelRegistry()
    @ObservedObject private var license = LicenseService.shared
    @ObservedObject private var appConfig = ConfigService.shared
    @State private var keyStatus: String = ""
    @State private var checking = false

    // 任务取回：云端已经跑完、但 App 没拿到结果的任务，用任务号直接查回来
    @State private var queryTaskID: String = ""
    @State private var querying = false
    @State private var queryMessage: String = ""
    @State private var queryLinks: [String] = []

    /// 只读快照，用于展示
    private var cfg: AppConfig { configStore.config }

    private var configuredCount: Int {
        registry.config.models.filter { idStore.isConfigured($0) }.count
    }

    /// 把任意 AppConfig 字段包成可写 Binding。
    /// AppConfig 是值类型，深层字段不能直接赋值（会报 'self' is immutable），
    /// 必须：取出副本 -> 改副本 -> 整体写回。
    private func bind<T>(_ kp: WritableKeyPath<AppConfig, T>) -> Binding<T> {
        Binding(
            get: { configStore.config[keyPath: kp] },
            set: { newValue in
                var c = configStore.config
                c[keyPath: kp] = newValue
                configStore.config = c
                configStore.save()
            }
        )
    }

    @ViewBuilder
    private var licenseSection: some View {
        switch license.status {
        case .activated(let plan, _, let dl):
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("状态：已激活").font(.subheadline).foregroundColor(.green)
                    Text("\(license.planName(plan)) · 剩余 \(dl) 天").font(.caption).foregroundColor(.secondary)
                }
                Spacer()
                Button("换卡") { license.logout() }
                    .buttonStyle(.bordered).controlSize(.small)
            }
        case .locked(let reason):
            VStack(alignment: .leading, spacing: 2) {
                Text("状态：未激活").font(.subheadline).foregroundColor(.red)
                if !reason.isEmpty { Text(reason).font(.caption).foregroundColor(.secondary) }
            }
        case .checking:
            HStack { ProgressView(); Text("验证中…").font(.caption) }
        }
        HStack {
            Text("设备ID").font(.caption2).foregroundColor(.secondary)
            Spacer()
            Text(license.deviceID).font(.system(size: 10, design: .monospaced)).foregroundColor(.secondary)
        }
    }

    var body: some View {
        Form {
            Section("授权") {
                licenseSection
            }
            Section("接口") {
                Picker("后端", selection: bind(\.api.backend)) {
                    Text("RunningHub").tag("runninghub")
                    Text("本地/自建").tag("local")
                }

                SecureField("RunningHub API Key", text: bind(\.api.apiKey))

                Picker("实例规格", selection: bind(\.api.instanceType)) {
                    ForEach(["default", "plus", "ultra"], id: \.self) { Text($0).tag($0) }
                }

                Button {
                    Task { await checkKey() }
                } label: {
                    HStack {
                        if checking { ProgressView() }
                        Text("校验连接")
                    }
                }
                .disabled(checking)

                if !keyStatus.isEmpty {
                    Text(keyStatus).font(.caption).foregroundColor(.secondary)
                }
            }

            Section("按任务号取回结果") {
                TextField("任务号，如 2127477668403433474", text: $queryTaskID)
                    .keyboardType(.numberPad)
                    .textInputAutocapitalization(.never)

                Button {
                    Task { await queryTask() }
                } label: {
                    HStack {
                        if querying { ProgressView() }
                        Text("查询")
                    }
                }
                .disabled(querying || queryTaskID.trimmingCharacters(in: .whitespaces).isEmpty)

                if !queryMessage.isEmpty {
                    Text(queryMessage).font(.caption).foregroundColor(.secondary)
                }

                ForEach(queryLinks, id: \.self) { link in
                    if let u = URL(string: link) {
                        Link(destination: u) {
                            Text(u.lastPathComponent.isEmpty ? link : u.lastPathComponent)
                                .lineLimit(1)
                                .font(.caption)
                        }
                    }
                }
            }

            Section("模型") {
                NavigationLink {
                    ModelIDsView(registry: registry)
                } label: {
                    HStack {
                        Text("模型 ID 配置")
                        Spacer()
                        Text("\(configuredCount)/\(registry.config.models.count)")
                            .foregroundColor(configuredCount > 0 ? .green : .orange)
                    }
                }
            }

            Section("本地后端（后端选 local 时生效）") {
                TextField("http://127.0.0.1:8000", text: bind(\.api.local.baseURL))
                    .keyboardType(.URL)
            }

            Section("轮询") {
                Stepper("普通间隔 \(cfg.polling.normal.intervalSec)s",
                        value: bind(\.polling.normal.intervalSec),
                        in: 1...60)
                Stepper("视频间隔 \(cfg.polling.video.intervalSec)s",
                        value: bind(\.polling.video.intervalSec),
                        in: 1...60)
            }

            Section("输出") {
                TextField("输出子目录", text: bind(\.output.directory))
            }

            Section("大幅动作参数") {
                TextEditor(text: bind(\.generation.largeMotion.prompt))
                    .frame(height: 60)
                Stepper("帧率 \(cfg.generation.largeMotion.frameRate)",
                        value: bind(\.generation.largeMotion.frameRate),
                        in: 1...60)
            }

            Section {
                Button("恢复默认配置") {
                    configStore.resetToBundled()
                    keyStatus = "已恢复默认"
                }
                .foregroundColor(.red)
            }

            Section("说明") {
                Text(appConfig.noticeText.isEmpty ? "荣荣数字人助手" : appConfig.noticeText)
                    .font(.caption).foregroundColor(.secondary)
            }
        }
        .onAppear { Task { await appConfig.loadConfig() } }
    }

    private func checkKey() async {
        checking = true
        defer { checking = false }
        let eps = (cfg.api.backend == "local" && !cfg.api.local.endpoints.isEmpty)
            ? cfg.api.local.endpoints : registry.config.api.endpoints
        let client = APIClient(
            apiKey: cfg.api.apiKey,
            baseURL: cfg.api.backend == "local" ? cfg.api.local.baseURL : cfg.api.baseURL,
            endpoints: eps)
        let (ok, msg) = await client.checkAPIKey()
        keyStatus = (ok ? "✅ " : "❌ ") + msg
    }

    /// 按任务号直接查云端状态与输出文件（v2 优先）
    private func queryTask() async {
        querying = true
        queryMessage = ""
        queryLinks = []
        defer { querying = false }

        let id = queryTaskID.trimmingCharacters(in: .whitespaces)
        guard !cfg.api.apiKey.trimmingCharacters(in: .whitespaces).isEmpty else {
            queryMessage = "❌ 请先填写 API Key"
            return
        }
        let eps = (cfg.api.backend == "local" && !cfg.api.local.endpoints.isEmpty)
            ? cfg.api.local.endpoints : registry.config.api.endpoints
        let client = APIClient(
            apiKey: cfg.api.apiKey,
            baseURL: cfg.api.backend == "local" ? cfg.api.local.baseURL : cfg.api.baseURL,
            endpoints: eps)

        do {
            let r = try await client.getOutputs(taskID: id)
            var text = "状态：\(r.status.rawValue)"
            if let reason = r.failedReason, !reason.isEmpty { text += "（\(reason)）" }
            if r.status == .success && r.outputs.isEmpty { text += "，但云端没有返回文件" }
            if !r.outputs.isEmpty { text += "，\(r.outputs.count) 个输出" }
            queryMessage = text
            queryLinks = r.outputs.map { $0.fileUrl }
        } catch {
            queryMessage = "❌ 查询失败：\(error.localizedDescription)"
        }
    }
}
