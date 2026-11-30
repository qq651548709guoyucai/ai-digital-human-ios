import SwiftUI
import Photos
import AVKit

struct HistoryView: View {
    @State private var records = HistoryStore.shared.all()
    @State private var previewURL: URL?
    @State private var message = ""

    // 删除相关状态
    @State private var editMode: EditMode = .inactive
    @State private var selectedIDs = Set<UUID>()
    @State private var deleteRequest: DeleteRequest?

    var body: some View {
        List {
            if records.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "tray").font(.largeTitle).foregroundColor(.secondary)
                    Text("暂无历史记录").foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding()
            }

            ForEach(records) { r in
                HStack(alignment: .center, spacing: 8) {
                    if editMode.isEditing {
                        Image(systemName: selectedIDs.contains(r.id) ? "checkmark.circle.fill" : "circle")
                            .foregroundColor(selectedIDs.contains(r.id) ? .blue : .secondary)
                            .onTapGesture { toggle(r.id) }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(r.modelName).font(.headline)
                            Spacer()
                            statusBadge(r.status)
                        }
                        Text("任务ID: \(r.taskID.isEmpty ? "—" : r.taskID)")
                            .font(.caption2).foregroundColor(.secondary)
                        Text(r.createdAt, style: .date)
                            .font(.caption2).foregroundColor(.secondary)
                        if !r.error.isEmpty {
                            Text(r.error).font(.caption)
                                .foregroundColor(r.status == "INTERRUPTED" ? .orange : .red)
                        }
                        if r.status == "INTERRUPTED" && !r.taskID.isEmpty && !editMode.isEditing {
                            Button("重新查询") { resync(r) }
                                .font(.caption).buttonStyle(.bordered).controlSize(.small)
                        }

                        if !r.outputFiles.isEmpty {
                            Divider()
                            ForEach(r.outputFiles, id: \.self) { path in
                                fileRow(path)
                            }
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if editMode.isEditing { toggle(r.id) }
                    }
                }
                .padding(.vertical, 6)
            }
            .onDelete { offsets in
                let ids = offsets.compactMap { records.indices.contains($0) ? records[$0].id : nil }
                if !ids.isEmpty { deleteRequest = DeleteRequest(ids: Set(ids)) }
            }
        }
        .environment(\.editMode, $editMode)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                if editMode.isEditing {
                    Button(selectedIDs.count == records.count ? "取消全选" : "全选") {
                        selectedIDs = selectedIDs.count == records.count ? [] : Set(records.map { $0.id })
                    }
                } else {
                    Button("清空") {
                        deleteRequest = DeleteRequest(ids: nil)
                    }
                    .disabled(records.isEmpty)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 12) {
                    if editMode.isEditing {
                        Button(role: .destructive) {
                            if selectedIDs.isEmpty {
                                message = "请先勾选要删除的记录"
                            } else {
                                deleteRequest = DeleteRequest(ids: selectedIDs)
                            }
                        } label: {
                            Image(systemName: "trash")
                        }
                    }
                    Button(editMode.isEditing ? "完成" : "编辑") {
                        withAnimation {
                            editMode = editMode.isEditing ? .inactive : .active
                            if !editMode.isEditing { selectedIDs.removeAll() }
                        }
                    }
                }
            }
        }
        .confirmationDialog(
            deleteRequest?.ids == nil ? "清空全部历史？" : "删除选中记录？",
            isPresented: Binding(
                get: { deleteRequest != nil },
                set: { if !$0 { deleteRequest = nil } }),
            presenting: deleteRequest
        ) { req in
            Button("删除记录，保留视频文件", role: .destructive) { performDelete(req, alsoDeleteFiles: false) }
            Button("删除记录并删除视频文件", role: .destructive) { performDelete(req, alsoDeleteFiles: true) }
            Button("取消", role: .cancel) { deleteRequest = nil }
        } message: { req in
            Text(req.ids == nil
                ? "将清空全部 \(records.count) 条记录。若选择删除文件，视频/音频也会从手机里移除（不可恢复）。"
                : "将删除 \(req.ids?.count ?? 0) 条记录。若选择删除文件，对应视频/音频也会从手机里移除（不可恢复）。")
        }
        .sheet(isPresented: Binding(
            get: { previewURL != nil },
            set: { if !$0 { previewURL = nil } })) {
            if let url = previewURL {
                MediaPreview(url: url)
            }
        }
        .alert("提示", isPresented: Binding(
            get: { !message.isEmpty },
            set: { if !$0 { message = "" } })) {
            Button("好") { message = "" }
        } message: {
            Text(message)
        }
        .onReceive(NotificationCenter.default.publisher(for: .downloadsFinished)) { _ in
            records = HistoryStore.shared.all()
            if let last = records.first, let f = last.outputFiles.first {
                message = "已完成。\n可在「文件 App → 我的 iPhone → 荣荣数字人助手 → outputs」里找到，也可以在这里直接存相册。\n\(URL(fileURLWithPath: f).lastPathComponent)"
            }
        }
        .onAppear { records = HistoryStore.shared.all() }
    }

    // MARK: - 删除

    private struct DeleteRequest: Identifiable {
        let id = UUID()
        let ids: Set<UUID>?   // nil 表示清空全部
    }

    private func toggle(_ id: UUID) {
        if selectedIDs.contains(id) { selectedIDs.remove(id) } else { selectedIDs.insert(id) }
    }

    private func performDelete(_ req: DeleteRequest, alsoDeleteFiles: Bool) {
        if let ids = req.ids {
            HistoryStore.shared.remove(ids: ids, alsoDeleteFiles: alsoDeleteFiles)
            selectedIDs.subtract(ids)
        } else {
            HistoryStore.shared.removeAll(alsoDeleteFiles: alsoDeleteFiles)
            selectedIDs.removeAll()
        }
        records = HistoryStore.shared.all()
        deleteRequest = nil
        message = alsoDeleteFiles ? "已删除记录及本地文件" : "已删除记录（视频文件已保留在文件 App 里）"
    }

    // MARK: - 输出文件行

    @ViewBuilder
    private func fileRow(_ path: String) -> some View {
        let url = URL(fileURLWithPath: path)
        let exists = FileManager.default.fileExists(atPath: path)

        HStack(spacing: 12) {
            Image(systemName: isVideo(url) ? "play.rectangle" : (isAudio(url) ? "waveform" : "photo"))
                .foregroundColor(.blue)

            VStack(alignment: .leading, spacing: 2) {
                Text(url.lastPathComponent).font(.caption).lineLimit(1)
                Text(exists ? sizeText(url) : "文件已删除")
                    .font(.caption2).foregroundColor(.secondary)
            }

            Spacer()

            if exists && !editMode.isEditing {
                Button {
                    previewURL = url
                } label: {
                    Image(systemName: "eye").font(.body)
                }
                .buttonStyle(.borderless)

                ShareLink(item: url) {
                    Image(systemName: "square.and.arrow.up").font(.body)
                }
                .buttonStyle(.borderless)

                Button {
                    saveToAlbum(url)
                } label: {
                    Image(systemName: "square.and.arrow.down").font(.body)
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - 重新查询云端状态（用于 App 重启后中断的记录）

    private func resync(_ r: TaskRecord) {
        guard !r.taskID.isEmpty else { message = "该记录无任务号，无法同步"; return }
        message = "正在查询云端…"
        Task {
            let cfg = ConfigStore().config
            let eps = (cfg.api.backend == "local" && !cfg.api.local.endpoints.isEmpty)
                ? cfg.api.local.endpoints : ModelRegistry().config.api.endpoints
            let client = APIClient(
                apiKey: cfg.api.apiKey,
                baseURL: cfg.api.backend == "local" ? cfg.api.local.baseURL : cfg.api.baseURL,
                endpoints: eps)
            do {
                let res = try await client.getOutputs(taskID: r.taskID)
                let files = res.outputs.map { $0.fileUrl }
                HistoryStore.shared.update(id: r.id, status: res.status.rawValue,
                    error: res.status == .failed ? (res.failedReason ?? "失败") : "",
                    outputFiles: files.isEmpty ? nil : files)
                records = HistoryStore.shared.all()
                message = "已同步：\(res.status.rawValue)"
            } catch {
                message = "查询失败：\(error.localizedDescription)"
            }
        }
    }

    // MARK: - 保存到相册

    private func saveToAlbum(_ url: URL) {
        if isAudio(url) {
            message = "音频不能存相册，请用中间的分享按钮导出到「文件」或微信"
            return
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async {
                    message = "没有相册写入权限，请到 设置 → 隐私 → 照片 里打开"
                }
                return
            }
            PHPhotoLibrary.shared().performChanges {
                if isVideo(url) {
                    _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                } else {
                    _ = PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: url)
                }
            } completionHandler: { ok, err in
                DispatchQueue.main.async {
                    message = ok ? "✅ 已保存到相册" : "保存失败：\(err?.localizedDescription ?? "未知错误")"
                }
            }
        }
    }

    // MARK: - 工具

    private func isVideo(_ url: URL) -> Bool {
        ["mp4", "mov", "m4v"].contains(url.pathExtension.lowercased())
    }

    private func isAudio(_ url: URL) -> Bool {
        ["mp3", "wav", "flac", "m4a", "aac"].contains(url.pathExtension.lowercased())
    }

    private func sizeText(_ url: URL) -> String {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let bytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let mb = Double(bytes) / 1_048_576.0
        return mb > 1 ? String(format: "%.1f MB", mb) : String(format: "%.0f KB", Double(bytes) / 1024)
    }

    @ViewBuilder
    private func statusBadge(_ status: String) -> some View {
        let (text, color): (String, Color) = {
            switch status {
            case "SUCCESS": return ("成功", .green)
            case "FAILED": return ("失败", .red)
            case "INTERRUPTED": return ("中断", .orange)
            case "CANCELLED": return ("取消", .orange)
            case "RUNNING": return ("运行中", .blue)
            default: return (status, .gray)
            }
        }()
        Text(text).font(.caption).padding(.horizontal, 8).padding(.vertical, 2)
            .background(color.opacity(0.15)).foregroundColor(color).cornerRadius(6)
    }
}

// MARK: - 预览（视频用 AVPlayer，图片直接显示，音频用播放器）

private struct MediaPreview: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss

    private var ext: String { url.pathExtension.lowercased() }

    var body: some View {
        NavigationStack {
            Group {
                if ["mp4", "mov", "m4v"].contains(ext) {
                    VideoPlayer(player: AVPlayer(url: url))
                } else if ["mp3", "wav", "flac", "m4a", "aac"].contains(ext) {
                    VStack(spacing: 20) {
                        Image(systemName: "waveform").font(.system(size: 56)).foregroundColor(.blue)
                        Text(url.lastPathComponent).font(.caption).foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let img = UIImage(contentsOfFile: url.path) {
                    ScrollView {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                    }
                } else {
                    Text("无法预览此文件").foregroundColor(.secondary)
                }
            }
            .navigationTitle(url.lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}
