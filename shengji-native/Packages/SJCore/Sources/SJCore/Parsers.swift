import Foundation

public struct ParsedAnswer: Equatable {
    public var question: String
    public var keywords: [String]
    public var answer: String
    public var basis: String

    public init(question: String = "", keywords: [String] = [], answer: String = "", basis: String = "") {
        self.question = question
        self.keywords = keywords
        self.answer = answer
        self.basis = basis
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
    static let answerHeader = try! NSRegularExpression(pattern: #"^(问题|关键词|回答|依据)\s*[:：]\s*(.*)$"#)
    static let keywordSep = try! NSRegularExpression(pattern: #"[、,，;；/|\s]+"#)
    static let partialLabel = try! NSRegularExpression(pattern: #"^(问|问题|关|关键|关键词|回|回答|依|依据)$"#)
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
    while lines.count > 1 && lines.joined(separator: "\n").count > ClassroomConstants.outlineMaxChars {
        lines.removeFirst()
        items.removeFirst()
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
