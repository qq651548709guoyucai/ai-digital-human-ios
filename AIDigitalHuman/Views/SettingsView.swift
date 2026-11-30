import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var configStore: ConfigStore
    @EnvironmentObject var idStore: ModelIDStore
    @State private var registry = ModelRegistry()
    @State private var keyStatus: String = ""
    @State private var checking = false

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

    var body: some View {
        Form {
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
                Text("iOS 版不依赖旧卡号授权。模型 ID 在 App 内的 models.json，需替换为真实 RunningHub App/Workflow ID 后可用。")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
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
}
