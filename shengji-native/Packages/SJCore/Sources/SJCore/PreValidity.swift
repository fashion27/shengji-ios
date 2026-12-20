import Foundation

/// 只在当前备答存活期间保留请求使用的字幕。点名句和题目可能属于不同编号。
public struct PreValidity {
    private let line: String
    private let evidence: [String: String]
    private let quantities: Set<String>
    // 2.4 与 24 不能因为去掉句号而变成同一个数。
    private static let spaces = try! NSRegularExpression(pattern: #"[\s，。、！？,!?：:；;"“”'‘’」』]+|(?<![0-9])\.|\.(?![0-9])"#)
    private static let correction = try! NSRegularExpression(pattern: #"纠正|更正|改正|改为|改成|改问|改用|改到|换一?(?:个问题|道题)|换个角度|改一下|不问|不是这个|我指的是|下一[个道]?(?:问题|问|题)|说错|问错|错了|听错|口误|作废|撤回|重问|重新问|不是.*(?:而是|是问|我问)|我问的是|应该是"#)
    // 老师给原题加了新限制（“先不谈主题，就看声音”）：旧答案按旧要求写的，作废
    private static let constraint = try! NSRegularExpression(pattern: #"先不(?:谈|说|讲|管|考虑|看)|暂时不(?:谈|说|讲|考虑)|撇开|抛开|(?:不谈|不说|不管|不考虑).{0,10}(?:只|就|单)(?:看|说|谈|讲)|只(?:从|谈|讲|说).{1,10}(?:角度|方面|层面)"#)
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

    /// 去掉空白和标点（保留小数点）。答案页也用它比较题目有没有改
    public static func compact(_ text: String) -> String {
        spaces.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
    }

    private static func values(in text: String) -> Set<String> {
        let s = text as NSString
        let hits = quantity.matches(in: text, range: NSRange(location: 0, length: s.length))
        return Set(hits.map { s.substring(with: $0.range).lowercased() })
    }

    private static let digits = try! NSRegularExpression(pattern: #"[-+−]?[0-9]+(?:\.[0-9]+)?|[零〇一二两三四五六七八九十百千万]{2,}"#)
    private static let negation = try! NSRegularExpression(pattern: #"[不没未别非无]"#)

    private static func all(_ rx: NSRegularExpression, in text: String) -> [String] {
        let s = text as NSString
        return rx.matches(in: text, range: NSRange(location: 0, length: s.length)).map { s.substring(with: $0.range) }.sorted()
    }

    /// 数字连同符号和完整单位，按出现顺序（30秒 与 30毫秒、800/600 对调都不一样）
    private static let numberWithUnit = try! NSRegularExpression(pattern:
        #"[-+−]?[0-9]+(?:\.[0-9]+)?(?:[a-zA-Z%％‰]+|毫秒|秒|分钟|小时|毫米|厘米|千米|公里|公尺|公分|米|像素|帧|度|倍|年|月|日|号|个|次|元|块|页|层|行|列|千克|公斤|毫克|克|斤|吨|毫升|升|安|伏|瓦|焦|牛|帕|欧)?|[零〇一二两三四五六七八九十百千万]+(?:毫秒|秒|分钟|小时|毫米|厘米|千米|公里|公尺|公分|米|像素|帧|度|倍|年|月|日|号|个|次|元|块|页|层|行|列|千克|公斤|毫克|克|斤|吨|毫升|升|安|伏|瓦|焦|牛|帕|欧)|[零〇一二两三四五六七八九十百千万]{2,}"#)
    private static let opposites: [(String, String)] = [("增加", "减少"), ("升高", "降低"), ("加快", "减慢"), ("左边", "右边"),
        ("向左", "向右"), ("顺时针", "逆时针"), ("开启", "关闭"), ("打开", "关闭"), ("上升", "下降"), ("变大", "变小"), ("放大", "缩小")]

    private static func ordered(_ rx: NSRegularExpression, in text: String) -> [String] {
        let s = text as NSString
        return rx.matches(in: text, range: NSRange(location: 0, length: s.length)).map { s.substring(with: $0.range) }
    }

    /// 答案用过的一句字幕被修订（含中间稿到定稿），和当时送出的原文比：
    /// 只补了标点、在原文后面接着说完（不带新的数字、否定、更正或限制、相反词）算同一题；
    /// 改了中间的词、对调数值、改单位、加否定、撤回成空，或者无从确认的改动，都算题目变了
    public static func revisionChangesQuestion(old: String, new: String) -> Bool {
        let o = compact(old), n = compact(new)
        if o == n { return false }
        if n.isEmpty { return true }
        guard n.hasPrefix(o) else { return true }
        let added = String(n.dropFirst(o.count))
        // 四审 F06：数字连单位的完整有序列表要和原文一样。原文末尾的数被接长（“8”→“800”、“30”→“30秒”），
        // 或接着说出新的量（“镜头距主体”→“……三米时”、中文数词带单位也算）都算改了题
        if ordered(numberWithUnit, in: o) != ordered(numberWithUnit, in: n) { return true }
        if !all(digits, in: added).isEmpty || !all(negation, in: added).isEmpty { return true }
        // 跨在新旧分界上的词也要看：“要关”→“要关闭”、“只”→“只从声音角度”。
        // 五审 M06：在完整新文里找，只要匹配结束在原文之后就算（“分析这段只从背景音乐”→“……角度分析”，“只从”离分界很远）
        let window = n
        let from = (o as NSString).length
        func crosses(_ rx: NSRegularExpression) -> Bool {
            let s = window as NSString
            return rx.matches(in: window, range: NSRange(location: 0, length: s.length)).contains { $0.range.upperBound > from }
        }
        if crosses(correction) || crosses(constraint) { return true }
        return opposites.contains { pair in
            [pair.0, pair.1].contains { word in
                var r = window.startIndex..<window.endIndex
                while let hit = window.range(of: word, range: r) {
                    if window.distance(from: window.startIndex, to: hit.upperBound) > o.count { return true }
                    r = hit.upperBound..<window.endIndex
                }
                return false
            }
        }
    }

    /// 老师在改题、更正（“刚才说错了”“我再更正一下”）
    public static func isCorrectionCue(_ text: String) -> Bool {
        let t = compact(text)
        return !t.isEmpty && EpisodeRules.matches(t, correction)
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
        if EpisodeRules.matches(cue, Self.correction) || EpisodeRules.matches(cue, Self.constraint)
            || EpisodeRules.introducesQuestion(cue) { return true }
        if EpisodeRules.isAside(cue) { return false }
        if EpisodeRules.isFollowUp(cue) || !Self.values(in: cue).isSubset(of: quantities) { return true }
        return isQuestion(text) || text.contains("？") || text.contains("?")
            || EpisodeRules.matches(cue, Self.changed)
    }
}
