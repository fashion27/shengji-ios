import Foundation
import Security

/// 中转设置持久化：地址和口令存钥匙串（复用 Day 1 默认访问组写法，不设 kSecAttrAccessGroup），
/// 称呼、课程名和录音会话对照开关存 UserDefaults。
enum RelaySettings {
    private static let service = "shengji.verify.settings"
    private static let urlAccount = "relay-url"
    private static let passAccount = "relay-pass"

    private static let namesKey = "sj.verify.names"
    private static let subjectKey = "sj.verify.subject"
    private static let recordCategoryKey = "sj.verify.useRecordCategory"

    struct Snapshot: Equatable {
        var url: String
        var pass: String
        var namesRaw: String
        var subject: String
        var useRecordCategory: Bool
    }

    static func load() -> (Snapshot, OSStatus) {
        let (url, s1) = readKeychain(account: urlAccount)
        let (pass, s2) = readKeychain(account: passAccount)
        let status = (s1 != errSecSuccess && s1 != errSecItemNotFound) ? s1
            : ((s2 != errSecSuccess && s2 != errSecItemNotFound) ? s2 : errSecSuccess)

        let defaults = UserDefaults.standard
        let snap = Snapshot(
            url: url ?? "",
            pass: pass ?? "",
            namesRaw: defaults.string(forKey: namesKey) ?? "",
            subject: defaults.string(forKey: subjectKey) ?? "",
            useRecordCategory: defaults.bool(forKey: recordCategoryKey)
        )
        return (snap, status)
    }

    @discardableResult
    static func save(_ snap: Snapshot) -> OSStatus {
        let s1 = writeKeychain(account: urlAccount, value: snap.url.trimmingCharacters(in: .whitespacesAndNewlines))
        let s2 = writeKeychain(account: passAccount, value: snap.pass)

        let defaults = UserDefaults.standard
        defaults.set(snap.namesRaw, forKey: namesKey)
        defaults.set(snap.subject, forKey: subjectKey)
        defaults.set(snap.useRecordCategory, forKey: recordCategoryKey)

        if s1 != errSecSuccess { return s1 }
        return s2
    }

    private static func baseQuery(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private static func readKeychain(account: String) -> (String?, OSStatus) {
        var q = baseQuery(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        guard status == errSecSuccess, let data = out as? Data else {
            return (nil, status)
        }
        return (String(decoding: data, as: UTF8.self), status)
    }

    private static func writeKeychain(account: String, value: String) -> OSStatus {
        let delQuery = baseQuery(account)
        _ = SecItemDelete(delQuery as CFDictionary)
        if value.isEmpty {
            return errSecSuccess
        }
        var add = baseQuery(account)
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil)
    }
}
