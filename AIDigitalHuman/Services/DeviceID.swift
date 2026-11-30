import Foundation
import Security

/// 稳定的设备标识：存到 Keychain，卸载重装 / 重签后仍保留。
/// 相比 identifierForVendor（重装或换签名会变），Keychain 里的 UUID 能跨版本升级保持稳定，
/// 避免每次更新软件后卡密因设备ID变化而失效。
enum DeviceID {
    private static let service = "com.doghelper.aidigitalhuman"
    private static let account = "stable-device-id"

    /// 获取当前设备稳定ID（不存在则生成并写入 Keychain）
    static func current() -> String {
        if let existing = read() { return existing }
        let fresh = UUID().uuidString
        save(fresh)
        // 极端情况下写失败（如 Keychain 被清空）：退而求其次用 IDFV，保证有值
        return read() ?? fresh
    }

    private static func read() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let str = String(data: data, encoding: .utf8), !str.isEmpty else { return nil }
        return str
    }

    @discardableResult
    private static func save(_ value: String) -> Bool {
        let data = Data(value.utf8)
        let add: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        // 先删旧再写，避免重复
        SecItemDelete(add as CFDictionary)
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}
