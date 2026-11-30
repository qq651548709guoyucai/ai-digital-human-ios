import SwiftUI

/// 卡密激活页（首次 / 锁定后显示）
struct ActivationView: View {
    @ObservedObject var license = LicenseService.shared
    @ObservedObject var appConfig = ConfigService.shared
    @State private var cardKey = ""
    @State private var loading = false
    @State private var msg = ""
    @State private var ok = false

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "person.badge.shield.checkmark.fill")
                .font(.system(size: 56)).foregroundColor(.blue)
            Text(appConfig.appName).font(.title2).bold()
            Text("请输入卡密激活后使用").font(.subheadline).foregroundColor(.secondary)

            TextField("XXXX-XXXX-XXXX-XXXX", text: $cardKey)
                .textInputAutocapitalization(.characters)
                .disableAutocorrection(true)
                .padding(12)
                .background(Color(.systemGray6))
                .cornerRadius(10)
                .padding(.horizontal)

            if loading { ProgressView() }
            if !msg.isEmpty {
                Text(msg).font(.callout)
                    .foregroundColor(ok ? .green : .red)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }

            Button {
                Task {
                    loading = true; msg = ""
                    let (success, m) = await license.activate(cardKey: cardKey)
                    loading = false
                    ok = success; msg = m
                }
            } label: {
                Text(loading ? "激活中…" : "激活")
                    .frame(maxWidth: .infinity).padding(.vertical, 14)
                    .background(cardKey.isEmpty ? Color.gray : Color.blue)
                    .foregroundColor(.white).cornerRadius(10)
            }
            .padding(.horizontal)
            .disabled(loading || cardKey.trimmingCharacters(in: .whitespaces).isEmpty)

            Spacer()
            VStack(spacing: 4) {
                Text("设备ID（报给卖家排错用）").font(.caption2).foregroundColor(.secondary)
                Text(license.deviceID)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }
            Text("一卡一机 · 激活后绑定本机")
                .font(.caption2).foregroundColor(.secondary)

            Button {
                Task {
                    await appConfig.loadConfig()
                    // checkVersion 若发现版本被停用，会自动弹出更新页
                    await appConfig.checkVersion()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.circle")
                    Text("检查更新")
                }
                .font(.caption)
                .foregroundColor(.blue)
            }
            .padding(.top, 4)
        }
        .padding()
        .onAppear { Task { await appConfig.loadConfig() } }
    }
}
