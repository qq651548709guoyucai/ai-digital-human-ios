import SwiftUI

/// 集中的模型 ID 管理页：一次把所有模型的应用 ID / 工作流 ID 填好。
struct ModelIDsView: View {
    @EnvironmentObject var idStore: ModelIDStore
    let registry: ModelRegistry

    /// 正在编辑的草稿，边输边存
    @State private var drafts: [String: String] = [:]

    private var orderedCategories: [String] {
        registry.config.categories
            .sorted { $0.value.order < $1.value.order }
            .map { $0.key }
    }

    var body: some View {
        List {
            Section {
                Text("从 runninghub.cn 复制 AI 应用 ID（纯数字）或工作流 ID，粘贴到这里即可。\n填完立刻生效，不需要重新安装 App。留空表示暂不配置。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            ForEach(orderedCategories, id: \.self) { cat in
                let items = registry.models(category: cat)
                if !items.isEmpty {
                    Section(registry.categoryLabel(cat)) {
                        ForEach(items) { m in
                            row(m)
                        }
                    }
                }
            }

            Section {
                Button("清空全部 ID", role: .destructive) {
                    idStore.clearAll()
                    drafts = [:]
                }
            }
        }
        .navigationTitle("模型 ID")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func row(_ m: ModelSpec) -> some View {
        let configured = idStore.isConfigured(m)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(m.name).font(.subheadline)
                Text(m.kind == "ai_app" ? "应用" : "工作流")
                    .font(.caption2)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Color.secondary.opacity(0.15))
                    .cornerRadius(4)
                Spacer()
                Image(systemName: configured ? "checkmark.circle.fill" : "circle.dashed")
                    .foregroundColor(configured ? .green : .secondary)
            }

            TextField(m.kind == "ai_app" ? "App ID" : "Workflow ID",
                      text: Binding(
                        get: { drafts[m.id] ?? idStore.id(for: m.id) },
                        set: { drafts[m.id] = $0 }))
                .font(.system(.caption, design: .monospaced))
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .keyboardType(.numbersAndPunctuation)
                .onChange(of: drafts[m.id] ?? "") { _, new in
                    idStore.set(new, for: m.id)
                }
        }
        .padding(.vertical, 2)
    }
}
