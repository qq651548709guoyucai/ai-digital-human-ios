import SwiftUI

/// 版本闸门：最外层。检查版本是否被停用，停用则显示强制/提示更新页。
struct UpdateGate<Content: View>: View {
    @ObservedObject var config = ConfigService.shared
    let content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        ZStack {
            content.opacity(isBlocked ? 0 : 1)

            if isBlocked {
                UpdateBlockedView()
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: isBlocked)
        .task {
            async let c: Void = config.loadConfig()
            async let v: Void = config.checkVersion()
            _ = await (c, v)
        }
    }

    private var isBlocked: Bool {
        if case .blocked = config.versionState { return true }
        return false
    }
}

/// 版本被停用时的提示页
struct UpdateBlockedView: View {
    @ObservedObject var config = ConfigService.shared

    private var note: String {
        if case .blocked(let n, _, _) = config.versionState { return n }
        return "当前版本已停用，请更新到最新版本"
    }
    private var force: Bool {
        if case .blocked(_, _, let f) = config.versionState { return f }
        return false
    }

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "arrow.down.circle.dotted")
                .font(.system(size: 60))
                .foregroundStyle(.orange)
            Text("需要更新").font(.title.bold())
            Text(note)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            if !config.updateUrl.isEmpty {
                Button {
                    config.openUpdateURL()
                } label: {
                    HStack {
                        Image(systemName: "safari")
                        Text("前往更新")
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.blue)
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .padding(.horizontal, 40)
            }

            Text("当前版本 \(config.currentVersion)")
                .font(.caption2)
                .foregroundStyle(.secondary)

            // 非强制时允许跳过
            if !force {
                Button("暂时跳过") {
                    withAnimation { config.versionState = .allowed }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding()
    }
}
