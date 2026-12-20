import Foundation

public struct ParsedAnswer: Equatable {
    public var question: String
    public var keywords: [String]
    public var answer: String
    public var basis: String
    /// 可选的「备用：」一行：换个说法的开头。只有请求里带 alt 时中转才会给，旧中转没有。
    public var alt: String

    public init(question: String = "", keywords: [String] = [], answer: String = "", basis: String = "", alt: String = "") {
        self.question = question
        self.keywords = keywords
        self.answer = answer
        self.basis = basis
        self.alt = alt
    }
}

public enum BasisKind: String, Equatable {
    case none = ""
    case ok
    case doc
    case screen
    case warn
}

public struct LeadSplit: Equatable {
    public let lead: String
    public let rest: String

    public init(lead: String, rest: String) {
        self.lead = lead
        self.rest = rest
    }
}

public struct ParsedRecap: Equatable {
    public var now: String
    public var points: [String]

    public init(now: String = "", points: [String] = []) {
        self.now = now
        self.points = points
    }
}

public enum GateVerdict: String, Equatable {
    case yes
    case no
    case unsure
}

public struct OutlineItem: Codable, Equatable {
    public let a: Int
    public let b: Int
    public let topic: String
    public let points: [String]
    public let movie: Bool

    public init(a: Int, b: Int, topic: String, points: [String], movie: Bool) {
        self.a = a
        self.b = b
        self.topic = topic
        self.points = points
        self.movie = movie
    }
}

public struct ParsedOutline: Equatable {
    public let text: String
    public let items: [OutlineItem]

    public init(text: String, items: [OutlineItem]) {
        self.text = text
        self.items = items
    }
}

public struct OutlineFeedResult: Equatable {
    public let text: String
    public let upto: Int
    public let n: Int
    public let movie: Bool

    public init(text: String, upto: Int, n: Int, movie: Bool) {
        self.text = text
        self.upto = upto
        self.n = n
        self.movie = movie
    }
}

private enum ParserRegex {
    static let answerHeader = try! NSRegularExpression(pattern: #"^(问题|关键词|回答|备用|依据)\s*[:：]\s*(.*)$"#)
    static let keywordSep = try! NSRegularExpression(pattern: #"[、,，;；/|\s]+"#)
    static let partialLabel = try! NSRegularExpression(pattern: #"^(问|问题|关|关键|关键词|回|回答|备|备用|依|依据)$"#)
    static let sentence = try! NSRegularExpression(pattern: #"[^。！？!?\n]+(?:[。！？!?]+[”"」』）)]?)?"#)
    static let leadSentence = try! NSRegularExpression(pattern: #"^[\s\S]*?[。！？!?]+[”"」』）)]?"#)
    static let recapNow = try! NSRegularExpression(pattern: #"^在讲\s*[:：]\s*(.*)$"#)
    static let recapPoint = try! NSRegularExpression(pattern: #"^要点\s*\d*\s*[:：]\s*(.*)$"#)
    static let gatePrefix = try! NSRegularExpression(pattern: #"^[\s"“'「【]+"#)
    static let outlineBullet = try! NSRegularExpression(pattern: #"^(?:[-*•·]|\d+[.、)])\s*(?=(?:【片段】)?\s*\d)"#)
    static let outlineLine = try! NSRegularExpression(pattern: #"^(【片段】)?\s*(\d{1,3})\s*[-–—~至]\s*(\d{1,3})\s*分?\s*[｜|]\s*([^｜|]+?)\s*(?:[｜|]\s*(.*))?$"#)
    static let nameCues = try! NSRegularExpression(pattern: #"请|来|回答|说说|讲讲|谈谈|你觉得|你认为|起来"#)
    static let qPunct = try! NSRegularExpression(pattern: #"[，。！？、,.!?：:；;"“”'‘’]"#)
    static let qEnd = try! NSRegularExpression(pattern: #"[？?][”"」』]?$|吗[。！!？?]?$"#)
    static let qWords = try! NSRegularExpression(pattern: #"谁来|哪位|说说|谈谈|举个例|为什么|怎么理解|有什么区别"#)
}

/// 与网页 parseAnswer 逐字一致：解析四行格式并过滤流式末尾未写完的标签前缀。
/// 原生多认一个可选的「备用：」行（网页不发 alt，中转不会给网页这一行）。
public func parseAnswer(_ text: String) -> ParsedAnswer {
    var result = ParsedAnswer()
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    let lastOpen = !text.hasSuffix("\n")
    var cur: String?

    for (i, raw) in lines.enumerated() {
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let ns = line as NSString
        if let m = ParserRegex.answerHeader.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
            let label = ns.substring(with: m.range(at: 1))
            let val = ns.substring(with: m.range(at: 2))
            cur = label
            switch label {
            case "问题":
                result.question = val
            case "关键词":
                result.keywords = splitByRegex(val, ParserRegex.keywordSep).filter { !$0.isEmpty }
            case "回答":
                result.answer = val
            case "备用":
                result.alt = val
            default:
                result.basis = val
            }
        } else if !line.isEmpty, cur == "回答" {
            if lastOpen && i == lines.count - 1 && regexMatches(line, ParserRegex.partialLabel) {
                continue
            }
            result.answer += (result.answer.isEmpty ? "" : "\n") + line
        }
    }
    return result
}

/// 答案页按句分行：每句一行，便于站着扫读。保留句末标点和引号，空白句丢掉。
public func answerSentences(_ text: String) -> [String] {
    let ns = text as NSString
    return ParserRegex.sentence.matches(in: text, range: NSRange(location: 0, length: ns.length))
        .map { ns.substring(with: $0.range).trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
}

public func basisKind(_ basis: String) -> BasisKind {
    basis.isEmpty ? .none : AnswerEvidence(basis).kind
}

/// 与网页 splitLead 逐字一致：拆出第一句「保命句」和剩余补充。
public func splitLead(_ answer: String) -> LeadSplit {
    let t = answer.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { return LeadSplit(lead: "", rest: "") }
    let ns = t as NSString
    guard let m = ParserRegex.leadSentence.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)) else {
        return LeadSplit(lead: t, rest: "")
    }
    let matched = ns.substring(with: m.range)
    let lead = matched
        .replacingOccurrences(of: #"\s*\n\s*"#, with: "", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    let restRaw = ns.substring(from: m.range.location + m.range.length)
    let rest = restRaw.replacingOccurrences(of: #"^\s+"#, with: "", options: .regularExpression)
    return LeadSplit(lead: lead, rest: rest)
}

/// 流里的首句已经成句：后面已有下文，或以句末标点结尾（可带一个收尾引号）。
/// 数字后的“.”可能是小数点（“系数是2.” 后面还有“4。”），要等下一个字或成功结束。
/// 前台播报、锁屏通知、首句计时共用（五审 S03）
public func leadSentenceComplete(_ split: LeadSplit) -> Bool {
    guard !split.lead.isEmpty else { return false }
    if !split.rest.isEmpty { return true }
    var chars = Array(split.lead)
    if let last = chars.last, "”\"」』）)".contains(last) { chars.removeLast() }
    guard let last = chars.last else { return false }
    if "。！？!?".contains(last) { return true }
    if last == "." { return chars.count >= 2 && !chars[chars.count - 2].isNumber }
    return false
}

/// 与网页 parseRecap 逐字一致。
public func parseRecap(_ text: String) -> ParsedRecap {
    var result = ParsedRecap()
    for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let ns = line as NSString
        let full = NSRange(location: 0, length: ns.length)
        if let m = ParserRegex.recapNow.firstMatch(in: line, range: full) {
            result.now = ns.substring(with: m.range(at: 1))
            continue
        }
        if let m = ParserRegex.recapPoint.firstMatch(in: line, range: full) {
            let pt = ns.substring(with: m.range(at: 1))
            if !pt.isEmpty {
                result.points.append(pt)
            }
        }
    }
    return result
}

/// 与网页 parseGate 逐字一致：认不出的一律当 unsure（放行）。
public func parseGate(_ text: String) -> GateVerdict {
    let ns = text as NSString
    let cleaned = ParserRegex.gatePrefix.stringByReplacingMatches(
        in: text,
        range: NSRange(location: 0, length: ns.length),
        withTemplate: ""
    )
    if cleaned.hasPrefix("不确定") { return .unsure }
    if cleaned.hasPrefix("否") || cleaned.hasPrefix("不是") { return .no }
    if cleaned.hasPrefix("是") { return .yes }
    return .unsure
}

/// 与网页 parseOutline 逐字一致：超 800 字从最早整行裁剪。
public func parseOutline(_ raw: String) -> ParsedOutline? {
    var items: [OutlineItem] = []
    let rawLines = raw
        .replacingOccurrences(of: "\r\n", with: "\n")
        .split(separator: "\n", omittingEmptySubsequences: false)

    for sub in rawLines {
        let trimmed = sub.trimmingCharacters(in: .whitespacesAndNewlines)
        let ns0 = trimmed as NSString
        let line = ParserRegex.outlineBullet.stringByReplacingMatches(
            in: trimmed,
            range: NSRange(location: 0, length: ns0.length),
            withTemplate: ""
        )
        let ns = line as NSString
        guard let m = ParserRegex.outlineLine.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else {
            continue
        }
        let movie = m.range(at: 1).location != NSNotFound
        guard let a = Int(ns.substring(with: m.range(at: 2))),
              let b = Int(ns.substring(with: m.range(at: 3)))
        else { continue }
        let topic = String(ns.substring(with: m.range(at: 4)).trimmingCharacters(in: .whitespacesAndNewlines).prefix(20))
        let rawPts = m.range(at: 5).location != NSNotFound ? ns.substring(with: m.range(at: 5)) : ""
        let pts = rawPts
            .components(separatedBy: CharacterSet(charactersIn: "；;"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .prefix(3)
        items.append(OutlineItem(a: a, b: b, topic: topic, points: Array(pts), movie: movie))
    }

    guard !items.isEmpty else { return nil }

    var lines = items.map { item in
        "\(item.movie ? "【片段】" : "")\(item.a)-\(item.b)｜\(item.topic)｜\(item.points.joined(separator: "；"))"
    }
    // 超长时先删最早的普通行；【片段】行是跨节对比的依据，最后才删
    while lines.count > 1 && lines.joined(separator: "\n").count > ClassroomConstants.outlineMaxChars {
        let drop = items.firstIndex(where: { !$0.movie }) ?? 0
        lines.remove(at: drop)
        items.remove(at: drop)
    }
    var text = lines.joined(separator: "\n")
    if text.count > ClassroomConstants.outlineMaxChars {
        text = String(text.suffix(ClassroomConstants.outlineMaxChars))
    }
    return ParsedOutline(text: text, items: items)
}

public func outlineTopic(_ text: String) -> String {
    guard let parsed = parseOutline(text), let last = parsed.items.last else { return "" }
    return last.topic
}

public func outlineLast(_ text: String, maxChars: Int = 150) -> String {
    let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
    guard let last = lines.last else { return "" }
    return String(last.prefix(maxChars))
}

/// 与网页 outlineFeed 逐字一致：只取 fin && seq > upto，带 [分钟] 与 【片段】 前缀。
public func outlineFeed(
    sentences: [TranscriptSentence],
    upto: Int,
    t0Ms: Int64,
    maxChars: Int = ClassroomConstants.outlineFeedMaxChars
) -> OutlineFeedResult {
    let filtered = sentences.filter { $0.fin && $0.seq > upto && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var lines = filtered.map { s -> String in
        let diff = s.atMs - t0Ms
        let min = diff >= 0 ? Int(diff / 60000) : 0
        return "\(s.movie ? "【片段】" : "")[\(min)] \(s.text.trimmingCharacters(in: .whitespacesAndNewlines))"
    }
    let limit = maxChars > 0 ? maxChars : ClassroomConstants.outlineFeedMaxChars
    while lines.count > 1 && lines.joined(separator: "\n").count > limit {
        lines.removeFirst()
    }
    let nextUpto = filtered.last?.seq ?? upto
    let hasMovie = filtered.contains(where: \.movie)
    return OutlineFeedResult(text: lines.joined(separator: "\n"), upto: nextUpto, n: filtered.count, movie: hasMovie)
}

/// 下课补记用：从最早没合并的定稿开始，按时间顺序取到 maxChars 为止，upto 只推进到真正取到的那一句。
/// 积压超长时分几次补齐，不像上课中那样丢掉最早的。
public func outlineBacklog(
    sentences: [TranscriptSentence],
    upto: Int,
    t0Ms: Int64,
    maxChars: Int = ClassroomConstants.outlineFeedMaxChars
) -> OutlineFeedResult {
    let filtered = sentences.filter { $0.fin && $0.seq > upto && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var lines: [String] = []
    var taken: [TranscriptSentence] = []
    var total = 0
    for s in filtered {
        let diff = s.atMs - t0Ms
        let min = diff >= 0 ? Int(diff / 60000) : 0
        let line = "\(s.movie ? "【片段】" : "")[\(min)] \(s.text.trimmingCharacters(in: .whitespacesAndNewlines))"
        let added = line.count + (lines.isEmpty ? 0 : 1)
        if !lines.isEmpty && total + added > maxChars { break }
        lines.append(line)
        taken.append(s)
        total += added
    }
    return OutlineFeedResult(text: lines.joined(separator: "\n"), upto: taken.last?.seq ?? upto,
                             n: taken.count, movie: taken.contains(where: \.movie))
}

/// 一次提纲请求要合并的几句。lines 是实际发出的正文快照，确认成功后只把正文没变的记为已整理
public struct OutlineBatch: Equatable {
    public let text: String
    public let lines: [OutlineLine]
    public let movie: Bool
    /// 去掉 [分钟]、【片段】前缀后的字数：短结论也补，不受分钟数字位数影响
    public let content: Int
    /// 这批含早于已并进提纲的内容（下课补前面漏掉的），提示模型插回对应位置
    public let backfill: Bool
    /// 超长单句只发了开头：key → 发出的 Unicode 标量数。确认后只销掉发出的部分，剩下的留着下一批
    public let parts: [String: Int]

    public init(text: String, lines: [OutlineLine], movie: Bool, content: Int, backfill: Bool, parts: [String: Int] = [:]) {
        self.text = text
        self.lines = lines
        self.movie = movie
        self.content = content
        self.backfill = backfill
        self.parts = parts
    }
}

/// 插补说明。标【补】的行才需要插回前面；全批都是旧内容时也只标这些行
public let outlineBackfillNote = "（标【补】的是前面漏掉的内容，请按分钟插回提纲对应位置，不要接在最后）"

/// 单独成句时不算内容的语气词
let outlineFillers: Set<Character> = ["嗯", "啊", "哦", "噢", "呃", "额", "唔", "哈", "欸", "诶", "哎", "呀", "嘛", "呢", "吧"]

/// 有意义的字数：字母和数字；整句只有语气词（“嗯”“啊啊”）算 0。剩一个有意义的字也算内容
public func outlineMeaningful(_ text: String) -> Int {
    let chars = text.filter { $0.isLetter || $0.isNumber }
    if !chars.isEmpty, chars.allSatisfy({ outlineFillers.contains($0) }) { return 0 }
    return chars.count
}

/// 更正说明。标【更正】的行是已整理内容里老师后来改口或撤回的句子
public let outlineFixNote = "（标【更正】的是已整理进提纲的内容里老师后来改口或撤回的句子，请把提纲对应位置改正或删去）"

/// 把待更正的句子写成请求里的几行（按时间顺序，带分钟）；没有就是空串
public func outlineFixText(_ fixes: [OutlineFix], t0Ms: Int64) -> String {
    guard !fixes.isEmpty else { return "" }
    let rows = fixes.sorted { ($0.atMs, $0.key) < ($1.atMs, $1.key) }.map { f -> String in
        let diff = f.atMs - t0Ms
        let min = diff >= 0 ? Int(diff / 60000) : 0
        let old = f.old.trimmingCharacters(in: .whitespacesAndNewlines)
        let new = f.new.trimmingCharacters(in: .whitespacesAndNewlines)
        return new.isEmpty ? "【更正】[\(min)] “\(old)”这句已撤回" : "【更正】[\(min)] “\(old)”改为“\(new)”"
    }
    return ([outlineFixNote] + rows).joined(separator: "\n")
}

/// 中转按 Unicode 标量（Python 的 len）裁剪，这里用同一口径计长度
@inline(__always) func scalarCount(_ s: String) -> Int { s.unicodeScalars.count }

/// 从待整理的句子里取一批。上课中 newestFirst：先取最新的，超长丢最早的（它们留在待整理里，下课再补）；
/// 下课补记按时间从最早取。输出按时间顺序。
/// 总长（含插补说明、前缀、换行）按 Unicode 标量不超过 maxChars，中转不会再裁；
/// 一句就超长时只发开头一段（parts 记下发了多少），不发半截却整句销账
public func outlineBatch(
    pending: [OutlineLine],
    t0Ms: Int64,
    newestFirst: Bool,
    latestMergedAtMs: Int64? = nil,
    maxChars: Int = ClassroomConstants.outlineFeedMaxChars
) -> OutlineBatch {
    let sorted = pending
        .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        .sorted { ($0.atMs, $0.seq) < ($1.atMs, $1.seq) }
    func isOld(_ s: OutlineLine) -> Bool { latestMergedAtMs.map { s.atMs < $0 } == true }
    func prefix(_ s: OutlineLine) -> String {
        let diff = s.atMs - t0Ms
        let min = diff >= 0 ? Int(diff / 60000) : 0
        return "\(isOld(s) ? "【补】" : "")\(s.movie ? "【片段】" : "")[\(min)] "
    }
    func body(_ s: OutlineLine) -> String { s.text.trimmingCharacters(in: .whitespacesAndNewlines) }
    // 有旧内容就预留插补说明的长度（说明加一个换行）
    let anyOld = sorted.contains(where: isOld)
    let budget = max(0, maxChars - (anyOld ? scalarCount(outlineBackfillNote) + 1 : 0))
    var taken: [OutlineLine] = []
    var parts: [String: Int] = [:]
    var total = 0
    let order = newestFirst ? Array(sorted.reversed()) : sorted
    for s in order {
        let row = prefix(s) + body(s)
        let added = scalarCount(row) + (taken.isEmpty ? 0 : 1)
        if total + added <= budget {
            taken.append(s)
            total += added
            continue
        }
        if taken.isEmpty {
            // 第一句就放不下：按标量切出能放下的开头
            var room = budget - scalarCount(prefix(s))
            // 不让切剩的部分只落下一个有意义的字：往前多留一点给下一片。
            // 五审 S05：能放下 20 个字才切；为了不剩单字，切点可以再往前挪到 10
            let scalars = Array(body(s).unicodeScalars)
            func restMeaningful(_ n: Int) -> Int {
                outlineMeaningful(String(String.UnicodeScalarView(scalars[min(n, scalars.count)...])))
            }
            let fits = room >= 20
            while room > 10, room < scalars.count, restMeaningful(room) == 1 { room -= 1 }
            if fits, room >= 10, room >= scalars.count || restMeaningful(room) != 1 {
                taken.append(s)
                parts[s.key] = room
                total = budget
            }
        }
        break
    }
    if newestFirst { taken.reverse() }
    let backfill = taken.contains(where: isOld)
    var lines = taken.map { s -> String in
        if let n = parts[s.key] {
            return prefix(s) + String(String.UnicodeScalarView(body(s).unicodeScalars.prefix(n)))
        }
        return prefix(s) + body(s)
    }
    if backfill { lines.insert(outlineBackfillNote, at: 0) }
    let content = taken.reduce(0) { sum, s in
        let t = parts[s.key].map { String(String.UnicodeScalarView(body(s).unicodeScalars.prefix($0))) } ?? s.text
        return sum + outlineMeaningful(t)
    }
    return OutlineBatch(text: lines.joined(separator: "\n"), lines: taken, movie: taken.contains(where: \.movie),
                        content: content, backfill: backfill, parts: parts)
}

/// 这批发出后有没有句子被撤回、改写或退回未定稿：有就整份结果作废（提纲正文是按旧输入写的），
/// 保留上一份有效提纲和待整理的句子。发出后新来的无关字幕不影响
public func outlineBatchValid(pending: [String: OutlineLine], sent: OutlineBatch) -> Bool {
    sent.lines.allSatisfy { pending[$0.key]?.text == $0.text }
}

/// 提纲确认成功后记账：只有正文和发出时一样的句子算已整理；发出后又被修订、撤回的留着下次再并。
/// 只发了开头的超长句：待整理里留下没发的后半段（同一身份），不算已整理
@discardableResult
public func outlineCommit(pending: inout [String: OutlineLine], sent: OutlineBatch) -> [OutlineLine] {
    var merged: [OutlineLine] = []
    for line in sent.lines where pending[line.key]?.text == line.text {
        if let n = sent.parts[line.key] {
            let body = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let rest = String(String.UnicodeScalarView(body.unicodeScalars.dropFirst(n)))
            var left = line
            left.text = rest
            pending[line.key] = rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : left
            continue
        }
        pending[line.key] = nil
        merged.append(line)
    }
    return merged
}

/// 超长句分片记账（F13）：按原文 Unicode 标量区间记已发出多少。
/// sentText 是这次发出时的待整理正文（原文 [prev, 末尾) 这段，开头可能有空白），n 是分批时 trim 后实际发出的标量数。
/// 分批前 trim 掉的开头空白也算已消耗。返回新的已消耗数；原文对不上（改写过）返回 nil
public func outlinePartialAdvance(full: String, prev: Int, sentText: String, n: Int) -> Int? {
    let scalars = Array(sentText.unicodeScalars)
    let all = Array(full.unicodeScalars)
    // 五审 S05：不只比长度，后半段要逐字对上；n 要落在发出的正文里
    guard prev >= 0, all.count == prev + scalars.count, Array(all[prev...]) == scalars else { return nil }
    let skipped = scalars.prefix { $0.properties.isWhitespace }.count
    let body = sentText.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count
    guard n >= 1, n <= body else { return nil }
    return prev + skipped + n
}

/// 原文去掉已发出的前 sent 个标量后剩下的部分
public func outlineRemainder(full: String, sent: Int) -> String {
    String(String.UnicodeScalarView(full.unicodeScalars.dropFirst(sent)))
}

public func nameCue(_ text: String) -> Bool {
    regexMatches(text, ParserRegex.nameCues)
}

public func looksForeign(_ text: String) -> Bool {
    var latin = 0
    var cjk = 0
    for scalar in text.unicodeScalars {
        let v = scalar.value
        if (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v) {
            latin += 1
        } else if (0x3400...0x9FFF).contains(v) {
            cjk += 1
        }
    }
    let total = latin + cjk
    return total >= 20 && latin >= 12 && Double(latin) / Double(total) > 0.5
}

public func isQuestion(_ text: String) -> Bool {
    let compact = text.replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
    let ns = compact as NSString
    let body = ParserRegex.qPunct.stringByReplacingMatches(
        in: compact,
        range: NSRange(location: 0, length: ns.length),
        withTemplate: ""
    )
    guard body.count >= 6 else { return false }
    return regexMatches(compact, ParserRegex.qEnd) || regexMatches(compact, ParserRegex.qWords)
}

private func regexMatches(_ text: String, _ rx: NSRegularExpression) -> Bool {
    let ns = text as NSString
    return rx.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) != nil
}

private func splitByRegex(_ text: String, _ rx: NSRegularExpression) -> [String] {
    let ns = text as NSString
    let matches = rx.matches(in: text, range: NSRange(location: 0, length: ns.length))
    var out: [String] = []
    var last = 0
    for m in matches {
        out.append(ns.substring(with: NSRange(location: last, length: m.range.location - last)))
        last = m.range.location + m.range.length
    }
    out.append(ns.substring(from: last))
    return out
}
