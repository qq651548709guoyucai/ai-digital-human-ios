import SwiftUI
import PhotosUI

/// AI 唱歌：选一首歌 + 音色 + 人像 → RVC 翻唱 → 数字人对口型 → 出唱歌视频。
struct SingingView: View {
    @EnvironmentObject var generator: Generator

    @State private var voiceLabel = SingingVoices.all.first?.label ?? ""
    @State private var customVoice = ""
    @State private var useCustomVoice = false
    @State private var songURL: URL?
    @State private var imageItem: PhotosPickerItem?
    @State private var showSongPicker = false
    @State private var prompt = ""
    @State private var preparing = false
    @State private var runTask: Task<Void, Never>?

    private var selectedVoice: String {
        if useCustomVoice { return customVoice.trimmingCharacters(in: .whitespacesAndNewlines) }
        return SingingVoices.all.first { $0.label == voiceLabel }?.value ?? ""
    }

    private var ready: Bool {
        !selectedVoice.isEmpty && songURL != nil && imageItem != nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("选一首歌、一个音色和一张人像，自动跑：RVC 翻唱（把歌换成这个音色）→ 数字人对口型 → 出唱歌视频。")
                    .font(.caption)
                    .foregroundColor(.secondary)

                // 音色
                card {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("音色").font(.subheadline)
                        Picker("音色", selection: $useCustomVoice) {
                            Text("内置音色").tag(false)
                            Text("自定义音色").tag(true)
                        }
                        .pickerStyle(.segmented)

                        if useCustomVoice {
                            TextField("填入音色 .pth 路径（训练好自己的模型后用）", text: $customVoice)
                                .font(.system(.caption, design: .monospaced))
                                .textFieldStyle(.roundedBorder)
                            Text("训练好你自己的音色模型后，把完整路径填这里即可用你的声音唱。")
                                .font(.caption2)
                                .foregroundColor(.orange)
                        } else {
                            Picker("选择音色", selection: $voiceLabel) {
                                ForEach(SingingVoices.all, id: \.label) { v in
                                    Text(v.label).tag(v.label)
                                }
                            }
                            .pickerStyle(.menu)
                        }
                    }
                }

                // 素材
                card {
                    VStack(alignment: .leading, spacing: 14) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("歌曲音频").font(.subheadline)
                            Button {
                                showSongPicker = true
                            } label: {
                                Label(songURL == nil ? "选择一首歌（MP3/WAV/M4A）"
                                                     : "已选：\(songURL!.lastPathComponent)",
                                      systemImage: "music.note")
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

                        Divider()

                        VStack(alignment: .leading, spacing: 6) {
                            Text("画面提示词（可选）").font(.subheadline)
                            TextField("留空用默认：唱歌对口型、自然表情", text: $prompt, axis: .vertical)
                                .lineLimit(2...4)
                                .font(.caption)
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                }

                // 开始
                Button {
                    start()
                } label: {
                    HStack {
                        if preparing || generator.isRunning { ProgressView().tint(.white) }
                        Text(generator.isRunning ? "生成中…" : "开始 AI 唱歌")
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(ready ? Color.pink : Color.gray)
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
        .sheet(isPresented: $showSongPicker) {
            AudioPicker { url in
                showSongPicker = false
                songURL = Self.importAudio(from: url)
            }
        }
    }

    /// 把选中的歌曲复制进 App 沙盒，避免外部授权失效后变回「未选择」。
    private static func importAudio(from url: URL) -> URL? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        let dir = docs.appendingPathComponent("inputs", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var name = url.lastPathComponent
        if name.isEmpty { name = "song.m4a" }
        let dst = dir.appendingPathComponent(name)
        try? fm.removeItem(at: dst)
        do { try fm.copyItem(at: url, to: dst); return dst } catch { return url }
    }

    private var readinessHint: String {
        if selectedVoice.isEmpty { return "还没选音色" }
        if songURL == nil { return "还没选歌曲" }
        if imageItem == nil { return "还没选人像" }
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

    private func start() {
        guard let song = songURL, let item = imageItem else { return }
        preparing = true
        runTask = Task {
            defer { preparing = false }
            guard let data = try? await item.loadTransferable(type: Data.self) else {
                generator.appendLog("❌ 读取相册图片失败")
                return
            }
            let isPNG = data.starts(with: [0x89, 0x50, 0x4E, 0x47])
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("singing-image-\(UUID().uuidString).\(isPNG ? "png" : "jpg")")
            do { try data.write(to: tmp) } catch {
                generator.appendLog("❌ 写入临时图片失败: \(error.localizedDescription)")
                return
            }
            await generator.generateSinging(song: song, voice: selectedVoice,
                                            image: tmp, prompt: prompt)
        }
    }
}
