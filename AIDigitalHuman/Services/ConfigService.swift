import Foundation
import UIKit

/// 后端配置 + 版本管理服务
final class ConfigService: ObservableObject {
    static let shared = ConfigService()

    private let baseURL = "http://47.100.207.19/card/api"

    @Published var appName: String = "荣荣数字人助手"
    @Published var noticeText: String = ""
    @Published var updateUrl: String = ""
    /// 版本检查结果
    @Published var versionState: VersionState = .checking
    /// 版本被停用时弹出的提示框开关
    @Published var showUpdateAlert = false

    enum VersionState: Equatable {
        case checking
        case allowed
        case blocked(note: String, url: String, force: Bool)
    }

    /// 当前 App 版本号（从 Info.plist 读）
    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    // MARK: - 拉配置（说明文字 / 软件名 / 更新地址）

    func loadConfig() async {
        guard let url = URL(string: baseURL + "/config") else { return }
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let ok = j["ok"] as? Bool, ok else { return }
            let name = j["appName"] as? String ?? appName
            let notice = j["noticeText"] as? String ?? noticeText
            let u = j["updateUrl"] as? String ?? updateUrl
            await MainActor.run {
                self.appName = name
                self.noticeText = notice
                self.updateUrl = u
            }
        } catch { /* 无网则用本地默认值 */ }
    }

    // MARK: - 版本检查（是否被停用 / 强制更新）

    func checkVersion() async {
        guard let url = URL(string: baseURL + "/version/check") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["version": currentVersion])
        req.timeoutInterval = 15
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                await passThrough(); return
            }
            let allowed = j["allowed"] as? Bool ?? true
            let force = j["forceUpdate"] as? Bool ?? false
            let note = j["updateNote"] as? String ?? ""
            let u = j["updateUrl"] as? String ?? ""
            let name = j["appName"] as? String ?? appName
            await MainActor.run {
                self.appName = name
                if !u.isEmpty { self.updateUrl = u }
                if allowed {
                    self.versionState = .allowed
                } else {
                    self.versionState = .blocked(note: note, url: u, force: force)
                    // 版本被停用：弹出提示框（全屏拦截页仍在底层兜底）
                    self.showUpdateAlert = true
                }
            }
        } catch {
            // 无网时放行，避免误锁
            await passThrough()
        }
    }

    private func passThrough() async {
        await MainActor.run { self.versionState = .allowed }
    }

    /// 打开更新地址
    func openUpdateURL() {
        var s = updateUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, let url = URL(string: s) else { return }
        if !s.hasPrefix("http://") && !s.hasPrefix("https://") {
            s = "https://" + s
        }
        guard let finalURL = URL(string: s) else { return }
        UIApplication.shared.open(finalURL)
    }
}
