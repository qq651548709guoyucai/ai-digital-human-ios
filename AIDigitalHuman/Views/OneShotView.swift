import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// 一键成片：文案 + 参考音色 + 人像 → 自动配音 → 自动对口型 → 出视频。
/// 免去「先做 TTS、再手动把音频搬去数字人」的两步操作。
struct OneShotView: View {
    @EnvironmentObject var configStore: ConfigStore
    @EnvironmentObject var generator: Generator
    @EnvironmentObject var idStore: ModelIDStore
    let registry: ModelRegistry

    @State private var ttsModelID = ""
    @State private var dhModelID = ""
    @State private var text = ""
    @State private var refAudio: URL?
    @State private var imageItem: PhotosPickerItem?
    @State private var showAudioPicker = false
    @State private var preparing = false
    @State private var runTask: Task<Void, Never>?

    private var ttsModels: [ModelSpec] { registry.models(category: "tts") }
    private var dhModels: [ModelSpec] { registry.models(category: "digital_human") }
    private var ttsModel: ModelSpec? { registry.model(id: ttsModelID) }
    private var dhModel: ModelSpec? { registry.model(id: dhModelID) }

    private var ready: Bool {
        guard let t = ttsModel, let d = dhModel else { return false }
        return idStore.isConfigured(t) && idStore.isConfigured(d)
            && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && refAudio != nil && imageItem != nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("填文案、给一段参考音色、选一张人像，剩下的自动跑：语音克隆 → 对口型 → 出视频。")
                    .font(.caption)
                    .foregroundColor(.secondary)

                // 模型
                card {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("配音模型", selection: $ttsModelID) {
                            ForEach(ttsModels) { m in
                                Text(m.name + (idStore.isConfigured(m) ? "" : "（未填 ID）")).tag(m.id)
                            }
                        }
                        .pickerStyle(.menu)

                        Divider()

                        Picker("数字人模型", selection: $dhModelID) {
                            ForEach(dhModels) { m in
                                Text(m.name + (idStore.isConfigured(m) ? "" : "（未填 ID）")).tag(m.id)
                            }
                        }
                        .pickerStyle(.menu)
                    }
                }

                // 素材
                card {
                    VStack(alignment: .leading, spacing: 14) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("配音文案").font(.subheadline)
                            TextEditor(text: $text)
                                .frame(height: 110)
                                .overlay(RoundedRectangle(cornerRadius: 6)
                                    .stroke(Color.gray.opacity(0.3)))
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 6) {
                            Text("参考音色").font(.subheadline)
                            Button {
                                showAudioPicker = true
                            } label: {
                                Label(refAudio == nil ? "选择一段音频（10 秒以上最好）"
                                                      : "已选：\(refAudio!.lastPathComponent)",
                                      systemImage: "waveform")
                                    .font(.subheadline)
                            }
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 6) {
                            Text("人像图片").font(.subheadline)
                            PhotosPicker(selection: $imageItem, matching: .images) {
                                Label(imageItem == nil ? "从相册选择人像" : "已选择（点击更换）",
                                      systemImage: "photo")
                                    .font(.subheadline)
                            }
                        }
                    }
                }

                // 开始
                Button {
                    start()
                } label: {
                    HStack {
                        if preparing || generator.isRunning { ProgressView().tint(.white) }
                        Text(generator.isRunning ? "生成中…" : "开始一键成片")
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(ready ? Color.blue : Color.gray)
                    .foregroundColor(.white)
                    .cornerRadius(10)
                }
                .disabled(!ready || generator.isRunning || preparing)

                if !ready {
                    Text(readinessHint)
                        .font(.caption2)
                        .foregroundColor(.orange)
                }

                Button("取消") {
                    runTask?.cancel()
                    generator.cancelAll()
                }
                .foregroundColor(.red)
                .disabled(!generator.isRunning)

                // 进度
                card {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("进度").font(.subheadline).foregroundColor(.secondary)
                            Spacer()
                            Text(generator.progressText).font(.caption).foregroundColor(.blue)
                        }
                        ScrollView {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(generator.log.suffix(200), id: \.self) { line in
                                    Text(line).font(.caption2)
                                        .foregroundColor(.secondary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                        .frame(height: 200)
                    }
                }
            }
            .padding()
        }
        .onAppear(perform: initState)
        .fileImporter(isPresented: $showAudioPicker, allowedContentTypes: [.audio, .item]) { result in
            if case .success(let url) = result {
                refAudio = Self.importAudio(from: url)
            }
        }
    }

    /// 把用户选中的音频复制进 App 沙盒，避免外部文件授权失效后变回「未选择」。
    private static func importAudio(from url: URL) -> URL? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        let dir = docs.appendingPathComponent("inputs", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        var name = url.lastPathComponent
        if name.isEmpty { name = "ref.m4a" }
        let dst = dir.appendingPathComponent(name)
        try? fm.removeItem(at: dst)
        do {
            try fm.copyItem(at: url, to: dst)
            return dst
        } catch {
            return url
        }
    }

    private var readinessHint: String {
        if ttsModel == nil || dhModel == nil { return "还没有可用的模型" }
        if let t = ttsModel, !idStore.isConfigured(t) { return "配音模型还没填 ID" }
        if let d = dhModel, !idStore.isConfigured(d) { return "数字人模型还没填 ID" }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "还没写文案" }
        if refAudio == nil { return "还没选参考音色" }
        if imageItem == nil { return "还没选人像图片" }
        return ""
    }

    @ViewBuilder
    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemBackground))
            .cornerRadius(12)
    }

    private func initState() {
        if ttsModelID.isEmpty {
            ttsModelID = ttsModels.first?.id ?? ""
        }
        if dhModelID.isEmpty {
            dhModelID = dhModels.first?.id ?? ""
        }
        if text.isEmpty {
            text = configStore.config.generation.lastText
        }
    }

    private func start() {
        guard let d = dhModel, let t = ttsModel,
              let audio = refAudio, let item = imageItem else { return }
        configStore.config.generation.lastText = text
        configStore.save()

        preparing = true
        runTask = Task {
            defer { preparing = false }
            guard let data = try? await item.loadTransferable(type: Data.self) else {
                generator.appendLog("❌ 读取相册图片失败")
                return
            }
            let isPNG = data.starts(with: [0x89, 0x50, 0x4E, 0x47])
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("oneshot-image-\(UUID().uuidString).\(isPNG ? "png" : "jpg")")
            do {
                try data.write(to: tmp)
            } catch {
                generator.appendLog("❌ 写入临时图片失败: \(error.localizedDescription)")
                return
            }
            await generator.generateOneShot(digitalHuman: d, tts: t, text: text,
                                            referenceAudio: audio, image: tmp)
        }
    }
}
