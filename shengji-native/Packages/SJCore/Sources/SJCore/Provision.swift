import Foundation

/// 读 App 包里的 embedded.mobileprovision（CMS/PKCS#7 二进制，里面包着一段 XML plist）。
/// 按字节截出 `<plist` 到 `</plist>` 再解析，拿到 ExpirationDate。
/// 模拟器和未签名包里没有这个文件，一律返回 nil，不崩溃。
public enum Provision {
    public static func plistData(from data: Data) -> Data? {
        guard let start = data.range(of: Data("<plist".utf8)),
              let end = data.range(of: Data("</plist>".utf8), options: [], in: start.lowerBound..<data.endIndex)
        else { return nil }
        return data.subdata(in: start.lowerBound..<end.upperBound)
    }

    public static func expiration(from data: Data) -> Date? {
        guard let p = plistData(from: data),
              let obj = try? PropertyListSerialization.propertyList(from: p, options: [], format: nil),
              let dict = obj as? [String: Any]
        else { return nil }
        return dict["ExpirationDate"] as? Date
    }

    public static func expiration(at url: URL?) -> Date? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return expiration(from: data)
    }

    /// App 自己的描述文件路径（没有就是 nil）
    public static var bundledURL: URL? {
        Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
    }
}

/// 到期状态：剩 warnSeconds（默认 2 天）以内算「快过期」，顶部亮红条。
public enum ExpiryStatus: Equatable {
    case unsigned
    case ok(secondsLeft: TimeInterval)
    case soon(secondsLeft: TimeInterval)
    case expired

    public static let defaultWarn: TimeInterval = 2 * 86_400

    public static func of(expiration: Date?, now: Date, warnSeconds: TimeInterval = defaultWarn) -> ExpiryStatus {
        guard let expiration else { return .unsigned }
        let left = expiration.timeIntervalSince(now)
        if left <= 0 { return .expired }
        if left <= warnSeconds { return .soon(secondsLeft: left) }
        return .ok(secondsLeft: left)
    }

    public var showsRedBanner: Bool {
        switch self {
        case .soon, .expired: return true
        default: return false
        }
    }

    /// 给人看的文字
    public var text: String {
        switch self {
        case .unsigned: return "未签名（模拟器或没有描述文件）"
        case .expired: return "已过期，请连上电脑续签"
        case .ok(let s): return "还剩 \(ExpiryStatus.span(s))"
        case .soon(let s): return "快过期了：还剩 \(ExpiryStatus.span(s))，连上电脑续签"
        }
    }

    static func span(_ s: TimeInterval) -> String {
        let h = Int(s / 3600)
        if h >= 48 { return "\(h / 24) 天" }
        if h >= 1 { return "\(h) 小时" }
        return "\(max(1, Int(s / 60))) 分钟"
    }
}
