import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct GenerateView: View {
    @EnvironmentObject var configStore: ConfigStore
    @EnvironmentObject var generator: Generator
    @EnvironmentObject var idStore: ModelIDStore
    let registry: ModelRegistry

    @State private var mode = "digital_human"
    @State private var selectedModelID: String = ""
    @State private var textValues: [String: String] = [:]
    @State private var mediaItems: [String: PhotosPickerItem] = [:]
    @State private var audioFileURL: [String: URL] = [:]
    @State private var audioImporterKey: String? = nil
    @State private var draftID: String = ""

    private var models: [ModelSpec] {
        registry.models(category: mode)
    }

    /// 原始模型（可能带占位符 ID）
    private var rawModel: ModelSpec? {
        registry.model(id: selectedModelID)
    }

    /// 套用了用户填写的 ID 之后的模型
    private var selectedModel: ModelSpec? {
        rawModel.map { idStore.resolve($0) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // 模式切换
                Picker("模式", selection: $mode) {
                    Text("数字人对口型").tag("digital_human")
                    Text("语音克隆 TTS").tag("tts")
                }
                .pickerStyle(.segmented)
                .onChange(of: mode) { _, new in switchMode(new) }

                // 模型选择
                VStack(alignment: .leading, spacing: 6) {
                    Text("模型").font(.subheadline).foregroundColor(.secondary)
                    Picker("模型", selection: $selectedModelID) {
                        ForEach(models) { m in
                            Text(m.name + (idStore.isConfigured(m) ? "" : "（未填 ID）")).tag(m.id)
                        }
                    }
                    .pickerStyle(.menu)
                    .onChange(of: selectedModelID) { _, new in
                        draftID = idStore.id(for: new)
                    }
                }

                // 未填 ID 时，就地输入
                if let raw = rawModel, !idStore.isConfigured(raw) {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(raw.kind == "ai_app" ? "填写 AI 应用 ID" : "填写工作流 ID",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.caption).foregroundColor(.orange)

                        HStack(spacing: 8) {
                            TextField(raw.kind == "ai_app" ? "App ID" : "Workflow ID",
                                      text: $draftID)
                                .textFieldStyle(.roundedBorder)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                                .keyboardType(.numbersAndPunctuation)

                            Button("保存") {
                                idStore.set(draftID, for: raw.id)
                                if idStore.isConfigured(raw) {
                                    generator.appendLog("✅ 已保存 \(raw.name) 的 ID：\(draftID)")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(draftID.trimmingCharacters(in: .whitespaces).isEmpty)
                        }

                        Text("在 runninghub.cn 打开对应的应用 / 工作流，从地址栏或 API 示例里复制这串数字 ID。填完立刻生效，不用重新装 App。")
                            .font(.caption2).foregroundColor(.secondary)
                    }
                    .padding(12)
                    .background(Color.orange.opacity(0.10))
                    .cornerRadius(10)
                }

                if let model = selectedModel {
                    // 动态参数表单（hidden 类型不显示，仅提交固定值）
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(model.params.filter { $0.type != "hidden" }) { p in
                            paramRow(p)
                        }
                    }
                    .padding()
                    .background(Color(.secondarySystemBackground))
                    .cornerRadius(12)

                    // 生成按钮
                    Button {
                        startGeneration(model: model)
                    } label: {
                        HStack {
                            if generator.isRunning {
                                ProgressView().tint(.white)
                            }
                            Text(generator.isRunning ? "生成中..." : "开始生成")
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(model.isPlaceholder ? Color.gray : Color.blue)
                        .foregroundColor(.white)
                        .cornerRadius(10)
                    }
                    .disabled(generator.isRunning || model.isPlaceholder)

                    Button("取消全部") { generator.cancelAll() }
                        .foregroundColor(.red)
                        .disabled(!generator.isRunning)
                }

                // 进度与日志
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("进度").font(.subheadline).foregroundColor(.secondary)
                        Spacer()
                        Text(generator.progressText).font(.caption).foregroundColor(.blue)
                    }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(generator.log, id: \.self) { line in
                                Text(line).font(.caption2).foregroundColor(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .frame(height: 160)
                    .padding(8)
                    .background(Color(.secondarySystemBackground))
                    .cornerRadius(8)
                }
            }
            .padding()
        }
        .onAppear { initState() }
        .fileImporter(isPresented: Binding(
            get: { audioImporterKey != nil },
            set: { if !$0 { audioImporterKey = nil } }),
            allowedContentTypes: [.audio, .item]) { result in
                if case .success(let url) = result, let key = audioImporterKey {
                    audioFileURL[key] = url
                }
            }
    }

    // MARK: - 参数行

    @ViewBuilder
    private func paramRow(_ p: ParamSpec) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(p.label)
                if p.required { Text("*").foregroundColor(.red) }
            }
            .font(.subheadline)

            switch p.type {
            case "textarea":
                TextEditor(text: Binding(
                    get: { textValues[p.key] ?? p.default ?? "" },
                    set: { textValues[p.key] = $0 }))
                    .frame(height: 80)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.gray.opacity(0.3)))

            case "integer":
                TextField("数字", text: Binding(
                    get: { textValues[p.key] ?? p.default ?? "" },
                    set: { textValues[p.key] = $0 }))
                    .keyboardType(.numberPad)
                    .textFieldStyle(.roundedBorder)

            case "image":
                PhotosPicker(selection: Binding(
                    get: { mediaItems[p.key] },
                    set: { mediaItems[p.key] = $0 }),
                    matching: .images) {
                        HStack {
                            Image(systemName: "photo")
                            Text(mediaItems[p.key] != nil ? "已选择图片（点击更换）" : "选择参考图片")
                        }
                        .foregroundColor(.blue)
                    }

            case "audio":
                Button {
                    audioImporterKey = p.key
                } label: {
                    HStack {
                        Image(systemName: "waveform")
                        Text(audioFileURL[p.key] != nil ? "已选择音频（点击更换）" : "选择驱动音频")
                    }
                    .foregroundColor(.blue)
                }

            default:
                TextField("输入", text: Binding(
                    get: { textValues[p.key] ?? p.default ?? "" },
                    set: { textValues[p.key] = $0 }))
                    .textFieldStyle(.roundedBorder)
            }
        }
    }

    // MARK: - 行为

    private func initState() {
        mode = configStore.config.generation.lastMode
        switchMode(mode)
    }

    private func switchMode(_ new: String) {
        let lastID = new == "tts"
            ? configStore.config.generation.lastTTSModel
            : configStore.config.generation.lastDigitalHumanModel
        if models.contains(where: { $0.id == lastID }) {
            selectedModelID = lastID
        } else {
            selectedModelID = models.first?.id ?? ""
        }
        configStore.config.generation.lastMode = new
        configStore.save()
    }

    private func startGeneration(model: ModelSpec) {
        configStore.config.generation.lastText = textValues["text"] ?? ""
        if model.category == "tts" {
            configStore.config.generation.lastTTSModel = model.id
        } else {
            configStore.config.generation.lastDigitalHumanModel = model.id
        }
        configStore.save()

        Task {
            // 先把相册图片导出到临时文件
            var media: [MediaInput] = []
            for (key, item) in mediaItems {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    // PhotosPickerItem 没有 selectedContentType，改用文件头魔数判断 PNG
                    let isPNG = data.starts(with: [0x89, 0x50, 0x4E, 0x47])
                    let ext = isPNG ? "png" : "jpg"
                    let tmp = FileManager.default.temporaryDirectory
                        .appendingPathComponent("\(key)-\(UUID().uuidString).\(ext)")
                    if (try? data.write(to: tmp)) != nil {
                        media.append(MediaInput(localURL: tmp, paramKey: key, kind: "image"))
                    }
                }
            }
            for (key, url) in audioFileURL {
                let gotAccess = url.startAccessingSecurityScopedResource()
                defer { if gotAccess { url.stopAccessingSecurityScopedResource() } }
                let tmp = FileManager.default.temporaryDirectory
                    .appendingPathComponent("\(key)-\(UUID().uuidString).\(url.pathExtension)")
                if let data = try? Data(contentsOf: url), (try? data.write(to: tmp)) != nil {
                    media.append(MediaInput(localURL: tmp, paramKey: key, kind: "audio"))
                }
            }
            await generator.generate(model: model, values: textValues, media: media)
        }
    }
}
