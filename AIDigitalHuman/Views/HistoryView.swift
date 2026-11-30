import SwiftUI

struct HistoryView: View {
    @State private var records = HistoryStore.shared.all()
    @State private var refresh = UUID()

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
                VStack(alignment: .leading, spacing: 6) {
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
                        Text(r.error).font(.caption).foregroundColor(.red)
                    }
                    if !r.outputFiles.isEmpty {
                        Text("输出 \(r.outputFiles.count) 个文件")
                            .font(.caption).foregroundColor(.blue)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .downloadsFinished)) { _ in
            records = HistoryStore.shared.all()
        }
        .onAppear { records = HistoryStore.shared.all() }
    }

    @ViewBuilder
    private func statusBadge(_ status: String) -> some View {
        let (text, color): (String, Color) = {
            switch status {
            case "SUCCESS": return ("成功", .green)
            case "FAILED": return ("失败", .red)
            case "CANCELLED": return ("取消", .orange)
            case "RUNNING": return ("运行中", .blue)
            default: return (status, .gray)
            }
        }()
        Text(text).font(.caption).padding(.horizontal, 8).padding(.vertical, 2)
            .background(color.opacity(0.15)).foregroundColor(color).cornerRadius(6)
    }
}
