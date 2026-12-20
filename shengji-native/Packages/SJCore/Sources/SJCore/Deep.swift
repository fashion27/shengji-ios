import Foundation

// 第二批：深想（快答之后的补充）、跨节取材。
// 中转 kind=deep 的输出协议：
//   接着说：……
//   角度：标签｜……   （0–3 行）
//   修正：……  原话：……  圆场：……   （只有中转核对过原话才会有）

public struct DeepAngle: Equatable {
    public let label: String
    public let text: String

    public init(label: String, text: String) {
        self.label = label
        self.text = text
    }

    /// 发给中转「不要再用的角度」时的写法
    public var avoidKey: String { label.isEmpty ? text : "\(label)｜\(text)" }
}

public struct ParsedDeep: Equatable {
    public var more: String = ""
    public var angles: [DeepAngle] = []
    public var fix: String = ""
    public var quote: String = ""
    public var save: String = ""

    public init(more: String = "", angles: [DeepAngle] = [], fix: String = "", quote: String = "", save: String = "") {
        self.more = more
        self.angles = angles
        self.fix = fix
        self.quote = quote
        self.save = save
    }

    public var isEmpty: Bool { more.isEmpty && angles.isEmpty && fix.isEmpty }
}

private enum DeepRegex {
    static let line = try! NSRegularExpression(pattern: #"^\s*(接着说|角度|修正|原话|圆场)\s*[:：]\s*(.*)$"#)
    static let cue = try! NSRegularExpression(pattern: #"上节课|上一节|上次课|上次|上周|前一节|这两部|这两段|这两个片段|两部片|两段|对比|前后两|刚才那部|之前那部"#)
}

/// 解析深想输出；未写完的末行（流式）也照样解析，标签不认识的行丢掉
public func parseDeep(_ text: String) -> ParsedDeep {
    var out = ParsedDeep()
    for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
        let line = String(raw)
        let ns = line as NSString
        guard let m = DeepRegex.line.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { continue }
        let label = ns.substring(with: m.range(at: 1))
        let value = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { continue }
        switch label {
        case "接着说": if out.more.isEmpty { out.more = value }
        case "角度":
            guard out.angles.count < 3 else { continue }
            let parts = value.split(separator: "｜", maxSplits: 1).map {
                String($0).trimmingCharacters(in: .whitespaces)
            }
            if parts.count == 2, !parts[1].isEmpty {
                out.angles.append(DeepAngle(label: parts[0], text: parts[1]))
            } else {
                out.angles.append(DeepAngle(label: "", text: value))
            }
        case "修正": if out.fix.isEmpty { out.fix = value }
        case "原话": if out.quote.isEmpty { out.quote = value }
        default: if out.save.isEmpty { out.save = value }
        }
    }
    // 中转已核对；这里再兜底：修正缺原话就不显示
    if out.fix.isEmpty || out.quote.isEmpty {
        out.fix = ""
        out.quote = ""
        out.save = ""
    }
    return out
}

/// 上一节课：同一门课（清洗后同名）、已下课、在本节开始前 14 天内、有效录音不少于 15 分钟、有提纲。
public func previousLesson(_ sessions: [ClassSession], before current: ClassSession,
                           maxAge: TimeInterval = 14 * 24 * 3600, minSeconds: TimeInterval = 15 * 60) -> ClassSession? {
    let key = courseKey(current.title)
    guard !key.isEmpty else { return nil }
    return sessions
        .filter { s in
            s.id != current.id && s.ended && s.startedAt < current.startedAt
                && current.startedAt.timeIntervalSince(s.startedAt) <= maxAge
                && courseKey(s.title) == key
                && recordedSeconds(s) >= minSeconds
                && !(s.outline?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
        .max { $0.startedAt < $1.startedAt }
}

/// 各段录音时长之和（没结束的段不算）
public func recordedSeconds(_ s: ClassSession) -> TimeInterval {
    s.parts.reduce(0) { sum, p in
        guard let end = p.endedAt, end > p.startedAt else { return sum }
        return sum + end.timeIntervalSince(p.startedAt)
    }
}

/// 快答要不要带上一节的线索：老师提到上节课、对比两段，或上一节末尾有放片
public func wantsPreviousClue(question: String, previousOutline: String) -> Bool {
    let ns = question as NSString
    if DeepRegex.cue.firstMatch(in: question, range: NSRange(location: 0, length: ns.length)) != nil { return true }
    return previousOutline.contains("【片段】")
}

/// 快答带的线索：有放片就优先带放片那几行，否则带提纲最后一段；最多 maxChars 字（取末尾）
public func previousClue(_ outline: String, maxChars: Int = 150) -> String {
    let lines = outline.split(separator: "\n").map(String.init)
    let clips = lines.filter { $0.contains("【片段】") }
    let picked = (clips.isEmpty ? Array(lines.suffix(2)) : clips).joined(separator: "\n")
    return picked.count <= maxChars ? picked : String(picked.suffix(maxChars))
}
