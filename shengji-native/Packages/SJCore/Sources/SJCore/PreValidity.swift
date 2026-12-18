import Foundation

/// 只在当前备答存活期间保留请求使用的字幕。点名句和题目可能属于不同编号。
public struct PreValidity {
    private let line: String
    private let evidence: [String: String]
    private let quantities: Set<String>
    // 2.4 与 24 不能因为去掉句号而变成同一个数。
    private static let spaces = try! NSRegularExpression(pattern: #"[\s，。、！？,!?：:；;"“”'‘’」』]+|(?<![0-9])\.|\.(?![0-9])"#)
    private static let correction = try! NSRegularExpression(pattern: #"纠正|更正|改正|改为|改成|改问|改用|改到|换一?(?:个问题|道题)|换个角度|改一下|不问|不是这个|我指的是|下一[个道]?(?:问题|问|题)|说错|问错|错了|听错|口误|作废|撤回|重问|重新问|不是.*(?:而是|是问|我问)|我问的是|应该是"#)
    private static let changed = try! NSRegularExpression(pattern: #"不对|什么是|是什么|怎么|如何|为何|多少|有哪些|有什么|区别|为什么|哪一|谁是|请问|(?:解释|分析|比较|简述|说明|推导|列举|举例|定义).{2}"#)
    // 只比较带单位的量和明确给出的参数，不把组号、页码和学生编号当作换题。
    // 限定数字长度和起点，避免长连续数字在每个位置反复回溯。
    private static let quantity = try! NSRegularExpression(pattern: #"(?i)(?<![0-9.])(?:[-+−]?[0-9]{1,16}(?:\.[0-9]{1,12})?|[零〇一二两三四五六七八九十百千]{1,12})(?:fps|khz|hz|ms|mm|cm|px|帧|赫兹|毫秒|秒|毫米|厘米|像素|度|%|％)|(?:(?:帧率|焦距|光圈|时长|采样率|系数|参数|取值|数值)(?:等于|为|是|=)?|[a-z][a-z0-9_]{0,10}=)[-+−]?[0-9]{1,16}(?:\.[0-9]{1,12})?(?![0-9.]|fps|khz|hz|ms|mm|cm|px|帧|赫兹|毫秒|秒|毫米|厘米|像素|度|%|％)"#)

    public init(key: String, text: String, evidence: [String: String] = [:]) {
        let trigger = Self.compact(text)
        var lines = evidence.mapValues(Self.compact).filter { !$0.value.isEmpty }
        lines[key] = trigger
        self.line = trigger
        self.evidence = lines
        self.quantities = Self.values(in: lines.values.joined(separator: "\n"))
    }

    /// 与 more=0 的 answer 共用一次取时，排除未送入请求的旧句和已撤回的空句。
    public init(key: String, text: String, sentences: [TranscriptSentence],
                indexByKey: [String: Int], nowMs: Int64) {
        let from = nowMs - Int64((ClassroomConstants.tailSec + ClassroomConstants.frontSec) * 1000)
        var lines: [String: String] = [:]
        for (id, index) in indexByKey where sentences.indices.contains(index) {
            let s = sentences[index]
            if s.atMs >= from && !s.text.isEmpty { lines[id] = s.text }
        }
        self.init(key: key, text: text, evidence: lines)
    }

    static func compact(_ text: String) -> String {
        spaces.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
    }

    private static func values(in text: String) -> Set<String> {
        let s = text as NSString
        let hits = quantity.matches(in: text, range: NSRange(location: 0, length: s.length))
        return Set(hits.map { s.substring(with: $0.range).lowercased() })
    }

    public func invalidated(by text: String, key: String, names: [String], excluded: Bool = false) -> Bool {
        // 新的影片或音乐句不参与换题。原申请已用到的字幕被改判为排除时，原答仍须作废。
        if excluded { return evidence[key] != nil }
        let updated = Self.compact(text)
        if let old = evidence[key] {
            if updated.isEmpty { return true }
            if updated == old { return false }
            return !updated.hasPrefix(old) || !EpisodeRules.interaction(String(updated.dropFirst(old.count)))
        }
        if updated.isEmpty { return false }
        if updated == line { return false }
        let cue = EpisodeRules.withoutName(updated, names: names)
        if cue.isEmpty || cue == EpisodeRules.withoutName(line, names: names) || EpisodeRules.interaction(cue) { return false }
        if EpisodeRules.matches(cue, Self.correction) || EpisodeRules.introducesQuestion(cue) { return true }
        if EpisodeRules.isAside(cue) { return false }
        if EpisodeRules.isFollowUp(cue) || !Self.values(in: cue).isSubset(of: quantities) { return true }
        return isQuestion(text) || text.contains("？") || text.contains("?")
            || EpisodeRules.matches(cue, Self.changed)
    }
}
