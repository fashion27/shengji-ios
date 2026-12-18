import Foundation

/// 与网页 0.7–0.8 对齐的课堂业务常量。
public enum ClassroomConstants {
    public static let tailSec: Double = 30
    public static let frontSec: Double = 30
    public static let frontMinSec: Double = 60
    public static let frontNoOutlineSec: Double = 180
    public static let frontMaxChars = 3800
    public static let moreSec: Double = 60
    public static let moreMax: Int = 2
    public static let followSec: Double = 30
    public static let followMax: Int = 3
    public static let recapSec: Double = 180
    public static let recentSec: Double = 600
    public static let outlineIntervalSec: TimeInterval = 180
    public static let outlineMaxChars: Int = 800
    public static let outlineFeedMaxChars: Int = 6000
    public static let notesMaxChars: Int = 3000
    public static let notesStoreMaxChars: Int = 60000
    public static let gateWaitSec: TimeInterval = 2.5
    public static let lockAlertFallbackSec: TimeInterval = 1.2
    public static let nameCooldownSec: TimeInterval = 20
    public static let nameStableSec: TimeInterval = 0.6
    public static let nameStableSecV2: TimeInterval = 0.25
    public static let preGapSec: TimeInterval = 30
    public static let preMax: Int = 60
    public static let preTTLSec: TimeInterval = 90
    public static let movieHintSec: TimeInterval = 600
    public static let slowSec: TimeInterval = 3
    public static let manualCourseTTLSec: TimeInterval = 5400
    public static let pendingShowSec: TimeInterval = 60
}

/// 规范化中转 HTTP 基础地址并构造接口 URL。
public enum RelayHTTPURL {
    public static func base(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        guard s.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }

        let lower = s.lowercased()
        if lower.hasPrefix("wss://") {
            s = "https://" + s.dropFirst("wss://".count)
        } else if lower.hasPrefix("ws://") {
            s = "http://" + s.dropFirst("ws://".count)
        } else if !lower.hasPrefix("https://") && !lower.hasPrefix("http://") {
            if s.contains("://") { return nil }
            s = "https://" + s
        }

        guard var comps = URLComponents(string: s),
              let host = comps.host, !host.isEmpty
        else { return nil }

        var path = comps.path
        while path.hasSuffix("/") {
            path.removeLast()
        }
        if path.hasSuffix("/live") {
            path = String(path.dropLast("/live".count))
        }
        comps.path = path
        comps.query = nil
        comps.fragment = nil
        return comps.url
    }

    public static func endpoint(_ rawBase: String, path: String, query: [URLQueryItem] = []) -> URL? {
        guard let root = base(rawBase),
              var comps = URLComponents(url: root, resolvingAgainstBaseURL: false)
        else { return nil }
        let suffix = path.hasPrefix("/") ? path : "/" + path
        comps.path = comps.path + suffix
        if !query.isEmpty {
            comps.queryItems = query
        }
        return comps.url
    }
}

/// 追问链中的一轮问答。
public struct QAItem: Codable, Equatable {
    public let q: String
    public let a: String

    public init(q: String, a: String) {
        self.q = q
        self.a = a
    }
}

/// /ask 请求体（JSON，实时文字模式，字段与网页 buildReq 的 live 分支一致）。
public struct AskBody: Encodable, Equatable {
    public let mode: String
    public let kind: String
    public let subject: String
    public var front: String?
    public var tail: String?
    public var notesHash: String?
    public var notes: String?
    public var recent: String?
    public var prev: [QAItem]?
    public var outline: String?
    public var pre: Bool?
    public var names: [String]?
    public var movie: Bool?
    /// 只允许普通回答或备答携带。本机原图、文件名和授权信息不进请求体。
    public private(set) var img: String?
    /// nil 关闭，空字典启用文本筛选。只传原文的 UTF-16 区间，不附加字幕副本。
    public var focus: [String: [[Int]]]?
    /// 请中转多给一行「备用：」换个开头。旧中转忽略这个字段，照常四行。
    public var alt: Bool?
    /// 上一节提纲：深想带完整的，快答只在有对比线索时带一小段
    public var prevOutline: String?
    /// 深想：已经显示的快答
    public var draft: QAItem?
    /// 深想「换两个角度」：不要再用的角度
    public var avoid: [String]?

    public init(
        mode: String = "text",
        kind: String,
        subject: String,
        front: String? = nil,
        tail: String? = nil,
        notesHash: String? = nil,
        notes: String? = nil,
        recent: String? = nil,
        prev: [QAItem]? = nil,
        outline: String? = nil,
        pre: Bool? = nil,
        names: [String]? = nil,
        movie: Bool? = nil,
        focus: [String: [[Int]]]? = nil,
        img: String? = nil
    ) {
        self.mode = mode
        self.kind = kind
        self.subject = subject
        self.front = front
        self.tail = tail
        self.notesHash = notesHash
        self.notes = notes
        self.recent = recent
        self.prev = prev
        self.outline = outline
        self.pre = pre
        self.names = names
        self.movie = movie
        self.focus = focus
        self.img = mode == "text" && kind == "answer" ? Self.nonEmpty(img) : nil
    }

    public func attachingJPEG(_ encoded: String?) -> AskBody {
        var copy = self
        copy.img = mode == "text" && kind == "answer" ? Self.nonEmpty(encoded) : nil
        return copy
    }

    public static func answer(
        subject: String,
        front: String,
        tail: String,
        notesHash: String? = nil,
        notes: String? = nil,
        recent: String? = nil,
        outline: String? = nil,
        pre: Bool = false,
        focus: [String: [[Int]]]? = nil,
        img: String? = nil,
        prevOutline: String? = nil
    ) -> AskBody {
        var body = AskBody(
            kind: "answer",
            subject: subject,
            front: front,
            tail: tail,
            notesHash: nonEmpty(notesHash),
            notes: nonEmpty(notesHash) == nil ? nonEmpty(notes) : nil,
            recent: nonEmpty(recent),
            outline: nonEmpty(outline),
            pre: pre ? true : nil,
            focus: focus,
            img: img
        )
        body.alt = true
        body.prevOutline = nonEmpty(prevOutline)
        return body
    }

    /// 深想：快答出完后发。带快答草稿、上一节提纲；换角度时带上要避开的角度
    public static func deep(
        subject: String,
        front: String,
        tail: String,
        draft: QAItem,
        notesHash: String? = nil,
        notes: String? = nil,
        recent: String? = nil,
        outline: String? = nil,
        prevOutline: String? = nil,
        avoid: [String] = [],
        focus: [String: [[Int]]]? = nil
    ) -> AskBody {
        var body = AskBody(
            kind: "deep",
            subject: subject,
            front: front,
            tail: tail,
            notesHash: nonEmpty(notesHash),
            notes: nonEmpty(notesHash) == nil ? nonEmpty(notes) : nil,
            recent: nonEmpty(recent),
            outline: nonEmpty(outline)
        )
        body.draft = draft
        body.prevOutline = nonEmpty(prevOutline)
        body.avoid = avoid.isEmpty ? nil : avoid
        // 与快答同一份字幕坐标：中转据此不把影片、音乐、旁聊当老师原话
        body.focus = focus
        return body
    }

    public static func followup(
        subject: String,
        tail: String,
        prev: [QAItem],
        notesHash: String? = nil,
        notes: String? = nil,
        recent: String? = nil,
        outline: String? = nil,
        focus: [String: [[Int]]]? = nil
    ) -> AskBody {
        let shortOutline = outline.flatMap { let s = outlineLast($0, maxChars: 150); return s.isEmpty ? nil : s }
        return AskBody(
            kind: "followup",
            subject: subject,
            front: "",
            tail: tail,
            notesHash: nonEmpty(notesHash),
            notes: nonEmpty(notesHash) == nil ? nonEmpty(notes) : nil,
            recent: nonEmpty(recent),
            prev: prev,
            outline: shortOutline,
            focus: focus
        )
    }

    public static func recap(subject: String, tail: String, outline: String? = nil,
                             focus: [String: [[Int]]]? = nil) -> AskBody {
        AskBody(
            kind: "recap",
            subject: subject,
            front: "",
            tail: tail,
            outline: nonEmpty(outline),
            focus: focus
        )
    }

    public static func gate(subject: String, tail: String, names: [String]) -> AskBody {
        AskBody(
            kind: "gate",
            subject: subject,
            tail: tail,
            names: names
        )
    }

    public static func outline(subject: String, oldOutline: String, tail: String, movie: Bool,
                               focus: [String: [[Int]]]? = nil) -> AskBody {
        AskBody(
            kind: "outline",
            subject: subject,
            tail: tail,
            outline: oldOutline,
            movie: movie,
            focus: focus
        )
    }

    private static func nonEmpty(_ s: String?) -> String? {
        guard let s, !s.isEmpty else { return nil }
        return s
    }
}

/// /ask NDJSON 流事件。
public enum AskStreamEvent: Equatable {
    case stage(String, partial: Bool)
    case delta(String)
    case error(message: String, code: String?, fatal: Bool)
    case done(ms: Int?)
    case ignored

    /// 无法解析的非空记录（非法 JSON、非法 UTF-8、不是对象）：当作出错，整次请求不能算成功。
    /// 合法对象里没有约定字段的（以后加的扩展）照旧忽略
    public static let corrupt = AskStreamEvent.error(message: "回复数据损坏", code: "corrupt", fatal: false)

    public static func parse(line: String) -> AskStreamEvent {
        if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .ignored }
        guard line != NDJSONLineDecoder.corruptLine,
              let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data, options: []),
              let dict = obj as? [String: Any]
        else { return corrupt }

        // 四审 F05：已知字段先判类型。给了却类型不对（{"d":42}、{"e":[]}、{"done":"yes"}）算坏记录，
        // 不能当成“没有这个字段”忽略掉；null 当没有。只有心跳、用量和纯扩展对象可以略过
        func wrong(_ key: String, _ ok: (Any) -> Bool) -> Bool {
            guard let raw = dict[key], !(raw is NSNull) else { return false }
            return !ok(raw)
        }
        // 五审 M05：JSONSerialization 的 true/false 和 0/1 都是 NSNumber，`is Bool`、`is NSNumber` 会互相桥接。
        // 按 CF 类型分开：{"done":1}、{"ms":false} 都算坏记录
        let isString: (Any) -> Bool = { $0 is String }
        let isBool: (Any) -> Bool = { jsonBool($0) != nil }
        let isNumber: (Any) -> Bool = { jsonNumber($0) != nil }
        if wrong("e", isString) || wrong("d", isString) || wrong("s", isString) || wrong("code", isString)
            || wrong("done", isBool) || wrong("fatal", isBool) || wrong("partial", isBool) || wrong("ms", isNumber) {
            return corrupt
        }

        if let err = dict["e"] as? String {
            let code = dict["code"] as? String
            let fatal = dict["fatal"].flatMap(jsonBool) ?? false
            return .error(message: err, code: code, fatal: fatal)
        }
        if let piece = dict["d"] as? String {
            return .delta(piece)
        }
        if let stage = dict["s"] as? String {
            let partial = dict["partial"].flatMap(jsonBool) ?? false
            return .stage(stage, partial: partial)
        }
        if dict["done"].flatMap(jsonBool) == true {
            let ms = dict["ms"].flatMap(jsonNumber).flatMap { Int(exactly: $0.doubleValue) }
            return .done(ms: ms)
        }
        return .ignored
    }

    /// JSON 里的布尔值；数字 0/1 不算
    static func jsonBool(_ raw: Any) -> Bool? {
        guard !(raw is String), let num = raw as? NSNumber else { return nil }
        return CFGetTypeID(num) == CFBooleanGetTypeID() ? num.boolValue : nil
    }

    /// JSON 里的数值；true/false 不算
    static func jsonNumber(_ raw: Any) -> NSNumber? {
        guard !(raw is String), let num = raw as? NSNumber else { return nil }
        return CFGetTypeID(num) == CFBooleanGetTypeID() ? nil : num
    }
}

/// 实时字幕条（供提纲、窗口切分和前端显示使用）。
public struct TranscriptSentence: Codable, Equatable {
    public let seq: Int
    public var text: String
    public var atMs: Int64
    public var fin: Bool
    public var movie: Bool
    // 只在本课内存中保留，不写入字幕、归档或恢复数据。
    public var suspectedMusic = false
    public var suspectedAside = false
    private enum CodingKeys: String, CodingKey { case seq, text, atMs, fin, movie }

    public init(seq: Int, text: String, atMs: Int64, fin: Bool, movie: Bool = false) {
        self.seq = seq
        self.text = text
        self.atMs = atMs
        self.fin = fin
        self.movie = movie
    }
}

/// 与网页 splitTranscript 一致：按到达时间切「前段」与「末尾」。
public func splitTranscript(
    sentences: [TranscriptSentence],
    nowMs: Int64,
    tailSec: Double = ClassroomConstants.tailSec,
    frontSec: Double = ClassroomConstants.frontSec
) -> (front: String, tail: String) {
    let tx = askTranscript(sentences: sentences, nowMs: nowMs, tailSec: tailSec,
                           frontSec: frontSec, focusEnabled: false)
    return (tx.front, tx.tail)
}

private struct AskSegment {
    var text = ""
    var spans: [[Int]] = []
    var offset = 0

    mutating func append(_ sentence: TranscriptSentence, marking: Bool) {
        text.append(contentsOf: sentence.text)
        guard marking else { return }
        let length = sentence.text.utf16.count
        defer { offset += length }
        guard sentence.fin, sentence.movie || sentence.suspectedMusic || sentence.suspectedAside else { return }
        // 保留类型 3 作为非法输入；影片和本机音乐提示优先。
        let kind = sentence.movie ? 1 : (sentence.suspectedMusic ? 2 : 4)
        if let last = spans.last, last[2] == kind, last[0] + last[1] == offset {
            let idx = spans.count - 1
            spans[idx][1] += length
        } else if spans.count < 16 {
            spans.append([offset, length, kind])
        }
    }
}

/// 切片和标记在同一轮拼接完成，重复台词无需搜索定位。多听时始终使用原文。
public func askTranscript(
    sentences: [TranscriptSentence],
    nowMs: Int64,
    tailSec: Double = ClassroomConstants.tailSec,
    frontSec: Double = ClassroomConstants.frontSec,
    more: Int = 0,
    focusEnabled: Bool
) -> (front: String, tail: String, focus: [String: [[Int]]]?) {
    let marking = focusEnabled && more == 0
    let tailFrom = nowMs - Int64(tailSec * 1000)
    let extra = Double(max(0, more)) * ClassroomConstants.moreSec
    let frontFrom = tailFrom - Int64((frontSec + extra) * 1000)
    var front = AskSegment()
    var tail = AskSegment()
    for s in sentences where !s.text.isEmpty {
        if s.atMs >= tailFrom {
            tail.append(s, marking: marking)
        } else if s.atMs >= frontFrom {
            front.append(s, marking: marking)
        }
    }
    var marks: [String: [[Int]]] = [:]
    if !front.spans.isEmpty { marks["front"] = front.spans }
    if !tail.spans.isEmpty { marks["tail"] = tail.spans }
    return (front.text, tail.text, marking ? marks : nil)
}

private let roundQuestionTag = "【本回合原问题】"

/// 原始转写可能包含提示标签。替换后的标量数和 UTF-16 长度完全相同。
private func quoteQuestionTag(_ text: String) -> String {
    text.replacingOccurrences(of: roundQuestionTag, with: "「本回合原问题」", options: .literal)
}

private func questionHeader(_ anchor: String?) -> String {
    guard let anchor else { return "" }
    let line = anchor.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    var question = ""
    var room = 300
    for ch in quoteQuestionTag(line) {
        room -= ch.unicodeScalars.count
        if room < 0 { break }
        question.append(ch)
    }
    return question.isEmpty ? "" : roundQuestionTag + question + "\n"
}

/// 中转按 Unicode 标量截取，筛选区间按 UTF-16 计数。先裁剪再拼区间，保证丢掉的
/// 旧句既不占 16 个可用标记，也不参与之后的备答撤回判断。
private func answerSegment(_ lines: [TranscriptSentence], prefix: String, limit: Int,
                           marking: Bool, evidence: inout Set<Int>,
                           pieces: inout [Int: String]) -> (prefix: String, body: AskSegment) {
    var head = prefix
    var skip = 0
    let text: String = lines.map(\.text).joined()
    if text.unicodeScalars.count + head.unicodeScalars.count > limit {
        if !head.isEmpty { head += "……" }
        var room = limit - head.unicodeScalars.count
        // 按拼接后的完整字素从末尾回取，跨句的组合 emoji 也不能只剩一半。
        var start = text.endIndex
        while start > text.startIndex && room > 0 {
            let previous = text.index(before: start)
            room -= text[previous].unicodeScalars.count
            if room < 0 { break }
            start = previous
        }
        skip = text.unicodeScalars.distance(from: text.startIndex, to: start)
    }
    var segment = AskSegment()
    segment.offset = head.utf16.count
    for var line in lines {
        if skip > 0 {
            let scalars = line.text.unicodeScalars
            let amount = scalars.count
            if amount <= skip { skip -= amount; continue }
            line.text = String(scalars.dropFirst(skip))
            skip = 0
        }
        segment.append(line, marking: marking)
        if line.text.contains(where: { !$0.isWhitespace }) {
            evidence.insert(line.seq)
            // 实际送出的那段（最早一句可能只送了后半段）
            pieces[line.seq] = line.text
        }
    }
    return (head, segment)
}

/// 仅回合答题扩展前文。普通提问维持已有窗口；多听和关闭筛选时保留正文且不发区间。
/// evidenceSeqs 只对应实际送出的正文；evidenceTexts 是每句实际送出的那段（超长裁掉开头时只有后半段，五审 S02）。
/// 锚点来自哪些句子由调用方另存。
public func answerWindow(
    sentences: [TranscriptSentence], nowMs: Int64, outlineUpto: Int?,
    anchor: String?, anchorAtMs: Int64?, more: Int, focusEnabled: Bool
) -> (front: String, tail: String, focus: [String: [[Int]]]?, evidenceSeqs: Set<Int>, evidenceTexts: [Int: String]) {
    let header = questionHeader(anchor)
    let tailFrom = nowMs - Int64(ClassroomConstants.tailSec * 1000)
    var frontFrom = tailFrom - Int64(ClassroomConstants.frontSec * 1000)
    if !header.isEmpty {
        frontFrom = tailFrom - Int64(ClassroomConstants.frontMinSec * 1000)
        if let upto = outlineUpto, upto > 0 {
            if let first = sentences.first(where: { $0.seq > upto && !$0.text.isEmpty }) {
                frontFrom = min(frontFrom, first.atMs)
            }
        } else {
            frontFrom = min(frontFrom, nowMs - Int64(ClassroomConstants.frontNoOutlineSec * 1000))
        }
        if let at = anchorAtMs { frontFrom = min(frontFrom, at - 30_000) }
    }
    let extra = min(max(0, more), ClassroomConstants.moreMax)
    frontFrom -= Int64(Double(extra) * ClassroomConstants.moreSec * 1000)
    let marking = focusEnabled && extra == 0
    var before: [TranscriptSentence] = []
    var after: [TranscriptSentence] = []
    for s in sentences where !s.text.isEmpty {
        if s.atMs >= tailFrom { after.append(s) }
        else if s.atMs >= frontFrom { before.append(s) }
    }

    var used = Set<Int>()
    var pieces: [Int: String] = [:]
    let front = answerSegment(before, prefix: header,
                              limit: header.isEmpty ? 4000 : ClassroomConstants.frontMaxChars,
                              marking: marking, evidence: &used, pieces: &pieces)
    let tail = answerSegment(after, prefix: "", limit: 2000, marking: marking, evidence: &used, pieces: &pieces)
    var marks: [String: [[Int]]] = [:]
    if !front.body.spans.isEmpty { marks["front"] = front.body.spans }
    if !tail.body.spans.isEmpty { marks["tail"] = tail.body.spans }
    // 标签可能恰好跨两条字幕，甚至跨前后段。只对正文做一次等长替换。
    let body = quoteQuestionTag(front.body.text + tail.body.text) as NSString
    let split = front.body.text.utf16.count
    return (front.prefix + body.substring(to: split), body.substring(from: split), marking ? marks : nil, used, pieces)
}

/// 与网页 Live.recentText(sec) 一致。
public func recentTranscript(sentences: [TranscriptSentence], nowMs: Int64, sec: Double) -> String {
    let from = nowMs - Int64(sec * 1000)
    return sentences.filter { $0.atMs >= from && !$0.text.isEmpty }.map(\.text).joined()
}

/// 课程资料相关性挑选（无 notesHash 时兜底，与网页/中转 pickNotes 同算法）。
public func pickNotes(_ notes: String, query: String, maxChars: Int = ClassroomConstants.notesMaxChars) -> String {
    let text = notes
        .replacingOccurrences(of: "\r\n", with: "\n")
        .replacingOccurrences(of: "\r", with: "\n")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    guard text.count > maxChars else { return text }

    let paraSplit = try! NSRegularExpression(pattern: #"\n\s*\n|\n(?=#)"#)
    let ns = text as NSString
    let matches = paraSplit.matches(in: text, range: NSRange(location: 0, length: ns.length))
    var rawParas: [String] = []
    var last = 0
    for m in matches {
        let piece = ns.substring(with: NSRange(location: last, length: m.range.location - last))
        rawParas.append(piece)
        last = m.range.location + m.range.length
    }
    rawParas.append(ns.substring(from: last))

    var paras: [String] = []
    for p in rawParas {
        let s = p.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { continue }
        var idx = s.startIndex
        while idx < s.endIndex {
            let end = s.index(idx, offsetBy: 600, limitedBy: s.endIndex) ?? s.endIndex
            paras.append(String(s[idx..<end]))
            idx = end
        }
    }

    let qGrams = textGrams(query)
    let scored: [(Int, String, Int)] = paras.enumerated().map { i, p in
        let sc = qGrams.isEmpty ? 0 : textGrams(p).intersection(qGrams).count
        return (i, p, sc)
    }
    let ordered = scored.sorted { lhs, rhs in
        if lhs.2 != rhs.2 { return lhs.2 > rhs.2 }
        return lhs.0 < rhs.0
    }

    var picked: [(Int, String)] = []
    var used = 0
    for (i, p, _) in ordered {
        if used >= maxChars { break }
        let room = maxChars - used - (picked.isEmpty ? 0 : 1)
        if room <= 0 { break }
        let chunk = String(p.prefix(room))
        picked.append((i, chunk))
        used += chunk.count + (picked.count > 1 ? 1 : 0)
    }
    picked.sort { $0.0 < $1.0 }
    return String(picked.map(\.1).joined(separator: "\n").prefix(maxChars))
}

private func textGrams(_ s: String) -> Set<String> {
    let lower = s.lowercased()
    var out = Set<String>()
    let wordRx = try! NSRegularExpression(pattern: #"[a-z0-9]{2,}"#)
    let ns = lower as NSString
    for m in wordRx.matches(in: lower, range: NSRange(location: 0, length: ns.length)) {
        out.insert(ns.substring(with: m.range))
    }
    var run: [Character] = []
    func flushRun() {
        if run.count >= 2 {
            for i in 0..<(run.count - 1) {
                out.insert(String([run[i], run[i + 1]]))
            }
        }
        run.removeAll(keepingCapacity: true)
    }
    for ch in lower {
        let isCJK = ch.unicodeScalars.count == 1 && (0x3400...0x9FFF).contains(ch.unicodeScalars.first!.value)
        if isCJK {
            run.append(ch)
        } else {
            flushRun()
        }
    }
    flushRun()
    return out
}
