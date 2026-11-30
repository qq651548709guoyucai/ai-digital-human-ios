import SwiftUI

/// 授权闸门：启动时联网 verify，通过显示主界面，未激活/过期/被封显示激活页。
struct LicenseGate<Content: View>: View {
    @ObservedObject var license = LicenseService.shared
    let content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        ZStack {
            content.opacity(license.isGateOpen ? 1 : 0)

            if !license.isGateOpen {
                switch license.status {
                case .checking:
                    VStack(spacing: 14) {
                        ProgressView()
                        Text("正在验证授权…").font(.subheadline).foregroundColor(.secondary)
                    }
                case .locked(let reason):
                    ActivationView()
                        .transition(.opacity)
                case .activated:
                    EmptyView()
                }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: license.isGateOpen)
        .task {
            await license.verify()
        }
    }
}
