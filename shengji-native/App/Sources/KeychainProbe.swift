import Foundation
import Security

/// 钥匙串自检。只用默认访问组：**不设 kSecAttrAccessGroup**（侧载重签会改 Team ID 和 Bundle ID）。
enum KeychainProbe {
    private static let service = "shengji.verify.selftest"

    struct Step { let name: String; let status: OSStatus; let ok: Bool }

    static func message(_ s: OSStatus) -> String {
        (SecCopyErrorMessageString(s, nil) as String?) ?? "未知"
    }

    private static func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    /// 写 → 读 → 删 一个临时条目，返回每一步的 OSStatus
    static func roundTrip() -> [Step] {
        let acc = "probe"
        let value = Data(UUID().uuidString.utf8)
        _ = SecItemDelete(base(acc) as CFDictionary)

        var add = base(acc)
        add[kSecValueData as String] = value
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let sAdd = SecItemAdd(add as CFDictionary, nil)

        var q = base(acc)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let sRead = SecItemCopyMatching(q as CFDictionary, &out)
        let same = (out as? Data) == value

        let sDel = SecItemDelete(base(acc) as CFDictionary)
        return [Step(name: "写入", status: sAdd, ok: sAdd == errSecSuccess),
                Step(name: "读回", status: sRead, ok: sRead == errSecSuccess && same),
                Step(name: "删除", status: sDel, ok: sDel == errSecSuccess)]
    }

    /// 「杀掉 App 重开后还在」：第一次写入时间，以后每次打开读出来
    static func persistentMarker() -> (Date?, OSStatus) {
        let acc = "first-launch"
        var q = base(acc)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let s = SecItemCopyMatching(q as CFDictionary, &out)
        if s == errSecSuccess, let d = out as? Data, let t = Double(String(decoding: d, as: UTF8.self)) {
            return (Date(timeIntervalSince1970: t), s)
        }
        if s != errSecItemNotFound { return (nil, s) }
        var add = base(acc)
        add[kSecValueData as String] = Data(String(Date().timeIntervalSince1970).utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return (nil, SecItemAdd(add as CFDictionary, nil))
    }
}
