import Foundation

/// 只识别整句催答。带有新题干的「还有什么方法能……？」不能沿用旧题。
public enum EpisodeRules {
    private static let nudge = try! NSRegularExpression(pattern: #"^(?:嗯|好|那么|那|来|请|麻烦)*(?:同学)?(?:这个问题|刚才的问题|这道题)?(?:你|你们|谁|哪位同学)?(?:来|再)?(?:来|回答|说说看|说说|讲讲|谈谈|想想|想一想|试试|补充|继续|怎么看|怎么想|觉得呢|还有吗|还有呢|还有没有|还有谁|有谁再补充|谁补充|下一位同学|下一位|下一个同学|下一个|换个同学|接着说|再找一个|再叫一个|对不对|是不是|为什么|然后呢|这个问题|刚才的问题)(?:一下|看|这个问题|刚才的问题|吧|呢|吗|啊|好不好|可以吗)*$"#)
    private static let filler = try! NSRegularExpression(pattern: #"^(?:(?:同学们|大家|你们|我们|都|这个|这里|刚才|这样|已经|这一步|这一点|这部分|现在|能|能不能|是不是)*(?:对不对|是不是|好不好|行不行|明白了吗|明白吗|听懂了吗|懂了吗|清楚了吗|清楚吗|知道吗|看懂了吗|听懂吗|看到了吗|看懂吗|对吗|是吗|是吧|好吗|行吗|可以吗|有没有|是不是啊|对吧|怎么说呢|怎么行呢|怎么可能|有什么用呢)|难道.+)$"#)
    private static let transition = try! NSRegularExpression(pattern: #"^(?:接下来|下面|现在|先)?(?:我|我们)(?:再|先|来|给大家|给你们|分别|接着|一起)*(?:讲一下|讲讲|说一下|说说|看一下|看看|介绍|演示)"#)
    private static let signal = try! NSRegularExpression(pattern: #"^(?:请坐|坐下|非常好|说得对|说得很好|很对|答得不错|答得很好|补充得很好|(?:还有)?(?:谁|哪位同学)(?:能|来|再)?(?:回答|说说|补充)|还有(?:其他|别的)?(?:人|同学)(?:再)?(?:补充|回答)?|请?(?:第[0-9一二三四五六七八九十]+组|下一位|换一位)(?:同学)?你?(?:来|请)?回答|举手|请举手|你认为呢|再补充一点|换个人)(?:一下)?(?:这个问题)?(?:吧|啊|呢|吗)?$"#)
    private static let introduced = try! NSRegularExpression(pattern: #"^(?:请大家|请看).*(?:为什么|为何|如何|怎么|什么是|是什么|有哪些|多少|有什么区别)|^请大家(?:来|试着)?(?:比较|解释|分析|推导|举例|简述|计算).{2}"#)
    private static let concrete = try! NSRegularExpression(pattern: #"什么|为何|为什么|怎样|如何|怎么|哪一|哪些|几种|多少|有何|区别|原因|解释|分析|比较|简述|说明|推导|列举|举例|定义|求出|计算"#)
    private static let followUp = try! NSRegularExpression(pattern: #"^(?!.*(?:还在|正在|我们|我在|有人|同学们))(?:(?:(?:那么|至于|换成|如果是|那).{1,12}|.{2,6})呢|(?:那|那么)?(?:什么是|如何|怎么|哪种|哪个|多少|为何).{1,12})$"#)

    static func matches(_ text: String, _ rx: NSRegularExpression) -> Bool {
        rx.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    static func isNudge(_ text: String) -> Bool {
        text.count <= 24 && matches(text, nudge)
    }

    static func isAside(_ line: String) -> Bool {
        matches(line, filler) || matches(line, transition) || line.hasPrefix("请大家")
            || line.hasPrefix("请看") || line.contains("叫什么来着")
    }

    static func interaction(_ line: String) -> Bool {
        isNudge(line) || matches(line, signal)
    }

    // 「请看」不能单独打开回合，但后面明确换题时也不能继续用旧答案。
    static func introducesQuestion(_ line: String) -> Bool {
        !line.contains("叫什么来着") && matches(line, introduced)
    }

    static func withoutName(_ line: String, names: [String]) -> String {
        // 称呼互为前缀时优先去掉较长者，避免把剩下的名字当成题目。
        let count = names.reduce(0) { best, name in
            name.count > best && line.hasPrefix(name) ? name.count : best
        }
        return count == 0 ? line : String(line.dropFirst(count))
    }

    static func isFollowUp(_ line: String) -> Bool {
        line.count <= 18 && matches(line, followUp)
    }

    public enum Kind: String, Equatable { case question, candidate, interaction, aside, other }

    public static func classify(_ text: String, names: [String] = []) -> Kind {
        let line = withoutName(PreValidity.compact(text), names: names)
        guard !line.isEmpty else { return .other }
        if interaction(line) { return .interaction }
        if introducesQuestion(line) { return .candidate }
        if isAside(line) { return .aside }
        let direct = matches(line, concrete)
        let question = isQuestion(text) || text.contains("？") || text.contains("?")
        let length = line.filter { $0.isLetter || $0.isNumber }.count
        if direct && length >= 6 && (question || line.hasPrefix("请")) { return .question }
        // 短追问常无问号。只存本机候选，仍须等叫人或互动确认。
        return (question && length >= 2) || isFollowUp(line) ? .candidate : .other
    }
}

/// 暂存在本节课内。只保留最近的题目，旧题不会在换题或撤回后重新出现。
public struct EpisodeTracker {
    public struct Question {
        public let key: String
        public let text: String
        public let atMs: Int64
        public let evidence: [String: String]
        fileprivate let validity: PreValidity
    }
    public private(set) var current: Question?
    public private(set) var openedCount = 0
    private var candidate: Question?
    private var lastSignalMs: Int64 = 0
    private var previous: (key: String, text: String, atMs: Int64)?
    // 与控制器的字幕缓冲同一数量级，只保存句子编号，不保存旧题正文。
    private var superseded: [String] = []
    private var seenSignals: [String] = []

    public init() {}

    public mutating func reset() {
        current = nil
        candidate = nil
        previous = nil
    }

    @discardableResult
    public mutating func expire(atMs: Int64) -> Bool {
        if let pending = candidate, atMs - pending.atMs > 45_000 { candidate = nil }
        if current != nil && atMs - lastSignalMs >= 60_000 {
            reset()
            return true
        }
        return false
    }

    /// 叫人或点评可以确认一个弱候选。重复催答只续期，不产生预生成请求。
    public mutating func signal(atMs: Int64) {
        expire(atMs: atMs)
        if let pending = candidate {
            current = pending
            candidate = nil
            // 限制的是自动预生成。额度用完仍要让手动提问和正式点名找到原题。
            if openedCount < 15 { openedCount += 1 }
        }
        if current != nil { lastSignalMs = atMs }
    }

    private mutating func confirm(key: String, atMs: Int64) -> Bool {
        guard !seenSignals.contains(key) else { return false }
        seenSignals.append(key)
        if seenSignals.count > 400 { seenSignals.removeFirst(100) }
        let before = openedCount
        signal(atMs: atMs)
        return openedCount > before
    }

    /// 新实义问句或首次获得互动佐证的候选才返回 true。调用方仍要检查会话预算。
    @discardableResult
    public mutating func observe(key: String, text: String, final: Bool, atMs: Int64,
                                 names: [String] = [], excluded: Bool = false) -> Bool {
        expire(atMs: atMs)
        guard !superseded.contains(key) else { return false }
        if previous?.key == key { previous = nil }
        let before = openedCount
        if let question = current ?? candidate {
            if excluded && question.evidence[key] != nil { reset() }
            else if !excluded && question.validity.invalidated(by: text, key: key, names: names) {
                // 改写当前句允许重新定稿；另一句已经替题时，旧编号的迟到修订不能换回去。
                if question.key != key && question.evidence[key] == nil {
                    superseded.append(question.key)
                    if superseded.count > 400 { superseded.removeFirst(100) }
                }
                reset()
            } else if key == question.key {
                if final && !excluded, let original = question.evidence[key] {
                    let old = PreValidity.compact(original), updated = PreValidity.compact(text)
                    if updated.hasPrefix(old), EpisodeRules.interaction(String(updated.dropFirst(old.count))) {
                        return confirm(key: key, atMs: atMs)
                    }
                }
                return false
            } else if final && !excluded, let original = question.evidence[question.key],
                      EpisodeRules.withoutName(PreValidity.compact(text), names: names) ==
                        EpisodeRules.withoutName(PreValidity.compact(original), names: names) {
                if current != nil { _ = confirm(key: key, atMs: atMs) }
                return false
            }
        }
        guard final, !excluded, !text.isEmpty else { return false }
        let kind = EpisodeRules.classify(text, names: names)
        switch kind {
        case .aside: previous = nil; return false
        case .interaction:
            return confirm(key: key, atMs: atMs)
        case .other:
            guard !EpisodeRules.withoutName(PreValidity.compact(text), names: names).isEmpty else { return false }
            previous = (key, String(text.suffix(160)), atMs)
            return false
        case .question, .candidate:
            var evidence = [key: text]
            var anchor = text
            if let p = previous, p.key != key, (0...15_000).contains(atMs - p.atMs),
               PreValidity.compact(text).count < 12 {
                evidence[p.key] = p.text
                anchor = p.text + " " + text
            }
            previous = nil
            let q = Question(key: key, text: anchor, atMs: atMs, evidence: evidence,
                             validity: PreValidity(key: key, text: text, evidence: evidence))
            candidate = q
            current = nil
            guard kind == .question else { return false }
            signal(atMs: atMs)
            return openedCount > before
        }
    }
}
