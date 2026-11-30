import Foundation
import UIKit

/// 卡密授权服务（单例）：激活 / 联网验证 / 设备绑定 / 本地缓存。
/// 后端：http://47.100.207.19/card/api （阿里云 + nginx 反代 FastAPI）
final class LicenseService: ObservableObject {
    static let shared = LicenseService()

    private let defaults = UserDefaults.standard
    private let baseURL = "http://47.100.207.19/card/api"

    @Published var status: Status = .checking

    enum Status: Equatable {
        case checking
        case activated(plan: String, expiresAt: Double, daysLeft: Int)
        case locked(reason: String)
    }

    /// 设备唯一标识：存 Keychain 的稳定 UUID（卸载重装 / 重签 / 更新软件都不变）
    /// 旧版本曾用 IDFV，重装就会变，导致卡密设备不匹配——已改为 Keychain 持久化。
    var deviceID: String {
        DeviceID.current()
    }

    var cardKey: String { defaults.string(forKey: "card_key") ?? "" }
    private var expiresAt: Double { defaults.double(forKey: "card_expires_at") }
    var plan: String { defaults.string(forKey: "card_plan") ?? "" }

    var isActivatedLocal: Bool {
        !cardKey.isEmpty && expiresAt > Date().timeIntervalSince1970 * 1000
    }

    var isGateOpen: Bool {
        if case .activated = status { return true }
        return false
    }

    init() {
        // 无卡密 → 直接锁；有卡密 → 保持 checking，等 verify
        if cardKey.isEmpty {
            status = .locked(reason: "请输入卡密激活后使用")
        }
    }

    /// 激活卡密（一卡一机，绑定本机 deviceID）
    func activate(cardKey input: String) async -> (Bool, String) {
        let key = input.trimmingCharacters(in: .whitespaces).uppercased()
        guard !key.isEmpty else { return (false, "请输入卡密") }
        do {
            let body: [String: Any] = ["cardKey": key, "deviceID": deviceID]
            let (data, code) = try await post("/activate", body)
            if let ok = data["ok"] as? Bool, ok {
                let plan = data["plan"] as? String ?? ""
                let exp = (data["expiresAt"] as? Double) ?? 0
                let dl = (data["daysLeft"] as? Int) ?? 0
                defaults.set(key, forKey: "card_key")
                defaults.set(exp, forKey: "card_expires_at")
                defaults.set(plan, forKey: "card_plan")
                await MainActor.run { self.status = .activated(plan: plan, expiresAt: exp, daysLeft: dl) }
                return (true, "激活成功，套餐 \(planName(plan))，有效期 \(dl) 天")
            }
            let err = (data["error"] as? String) ?? "激活失败（HTTP \(code)）"
            return (false, err)
        } catch {
            return (false, "网络错误：\(error.localizedDescription)")
        }
    }

    /// 联网校验当前授权是否有效（启动时调用）
    func verify() async -> Bool {
        guard !cardKey.isEmpty else {
            await MainActor.run { self.status = .locked(reason: "请输入卡密激活后使用") }
            return false
        }
        do {
            let body: [String: Any] = ["cardKey": cardKey, "deviceID": deviceID]
            let (data, _) = try await post("/verify", body)
            if let valid = data["valid"] as? Bool, valid {
                let plan = data["plan"] as? String ?? self.plan
                let exp = (data["expiresAt"] as? Double) ?? expiresAt
                let dl = (data["daysLeft"] as? Int) ?? 0
                defaults.set(exp, forKey: "card_expires_at")
                await MainActor.run { self.status = .activated(plan: plan, expiresAt: exp, daysLeft: dl) }
                return true
            }
            let err = (data["error"] as? String) ?? "授权无效"
            clear()
            await MainActor.run { self.status = .locked(reason: err) }
            return false
        } catch {
            // 无网时：本地未过期则宽松放行（离线宽限）
            if isActivatedLocal {
                let dl = Int((expiresAt - Date().timeIntervalSince1970 * 1000) / 86400000)
                await MainActor.run { self.status = .activated(plan: plan, expiresAt: expiresAt, daysLeft: max(0, dl)) }
                return true
            }
            await MainActor.run { self.status = .locked(reason: "无法连接服务器，且本地无有效授权") }
            return false
        }
    }

    func clear() {
        defaults.removeObject(forKey: "card_key")
        defaults.removeObject(forKey: "card_expires_at")
        defaults.removeObject(forKey: "card_plan")
    }

    /// 换卡 / 退出登录
    func logout() {
        clear()
        status = .locked(reason: "请输入卡密激活后使用")
    }

    func planName(_ p: String) -> String {
        switch p {
        case "day": return "日卡"
        case "week": return "周卡"
        case "month": return "月卡"
        default: return p
        }
    }

    private func post(_ path: String, _ body: [String: Any]) async throws -> ([String: Any], Int) {
        guard let url = URL(string: baseURL + path) else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        req.timeoutInterval = 15
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        return (json, code)
    }
}
