import Foundation

/// 定稿字幕的称呼匹配：支持多称呼解析、按 "gen:sentenceId" 去重、同称呼冷却防连震。
public struct NameMatcher {
    public let names: [String]
    public let cooldown: TimeInterval

    private var seenKeys: Set<String> = []
    private var seenOrder: [String] = []
    private var lastHitAt: [String: Date] = [:]

    /// 逗号（中英文）、顿号、分号、空格与换行分隔，去空并保序去重。
    public static func parse(_ raw: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",，、;；").union(.whitespacesAndNewlines)
        var result: [String] = []
        var seen = Set<String>()
        for piece in raw.components(separatedBy: separators) {
            let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, seen.insert(trimmed).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    public init(raw: String, cooldown: TimeInterval = 20) {
        self.names = Self.parse(raw)
        self.cooldown = cooldown
    }

    /// 只认 fin == true；同一 key 只判一次；同一称呼在 cooldown 秒内只命中一次。
    public mutating func hit(key: String, text: String, fin: Bool, now: Date) -> String? {
        guard fin, !names.isEmpty, !text.isEmpty else { return nil }
        guard !seenKeys.contains(key) else { return nil }

        seenKeys.insert(key)
        seenOrder.append(key)
        if seenOrder.count > 2000 {
            for oldKey in seenOrder.prefix(500) {
                seenKeys.remove(oldKey)
            }
            seenOrder.removeFirst(500)
        }

        for name in names where text.contains(name) {
            if let previous = lastHitAt[name], now.timeIntervalSince(previous) < cooldown {
                continue
            }
            lastHitAt[name] = now
            return name
        }
        return nil
    }
}
