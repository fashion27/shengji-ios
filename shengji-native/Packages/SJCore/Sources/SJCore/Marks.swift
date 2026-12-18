import Foundation

public struct SessionPart: Codable, Equatable {
    public let idx: Int
    public let startedAt: Date
    public var endedAt: Date?
    public var file: String
    public var bytes: Int

    public init(idx: Int, startedAt: Date, endedAt: Date? = nil, file: String, bytes: Int = 0) {
        self.idx = idx
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.file = file
        self.bytes = bytes
    }
}

public struct SessionPause: Codable, Equatable {
    public let at: Date
    public var until: Date?

    public init(at: Date, until: Date? = nil) {
        self.at = at
        self.until = until
    }
}

public struct SessionOutline: Codable, Equatable {
    public var text: String
    public var at: Date
    public var upto: Int

    public init(text: String, at: Date, upto: Int) {
        self.text = text
        self.at = at
        self.upto = upto
    }
}

/// 一条课堂问答或点名判定记录（字段与网页 Class.mark() 一致）。
public struct Mark: Codable, Equatable, Identifiable {
    public let at: Date
    public let part: Int
    public let t: Int
    public let mode: String
    public let kind: String
    public var more: Int
    public var question: String
    public var answer: String
    public var basis: String
    public var error: String
    public var keywords: [String]
    public var pre: Bool
    public var img: Bool
    public var name: String?
    public var line: String?
    public var imageFile: String?
    public var offsetSec: Int?
    public var context: [String]?

    public var id: String {
        "\(Int64(at.timeIntervalSince1970 * 1000))-\(kind)-\(part)-\(t)"
    }

    public init(
        at: Date,
        part: Int,
        t: Int,
        mode: String = "live",
        kind: String,
        more: Int = 0,
        question: String = "",
        answer: String = "",
        basis: String = "",
        error: String = "",
        keywords: [String] = [],
        pre: Bool = false,
        img: Bool = false,
        name: String? = nil,
        line: String? = nil,
        imageFile: String? = nil,
        offsetSec: Int? = nil,
        context: [String]? = nil
    ) {
        self.at = at
        self.part = part
        self.t = max(0, t)
        self.mode = mode
        self.kind = kind
        self.more = more
        self.question = question
        self.answer = answer
        self.basis = basis
        self.error = error
        self.keywords = keywords
        self.pre = pre
        self.img = img
        self.name = name
        self.line = line
        self.imageFile = imageFile
        self.offsetSec = offsetSec
        self.context = context
    }
}

public struct ClassSession: Codable, Equatable, Identifiable {
    public let id: String
    public var title: String
    public let startedAt: Date
    public var parts: [SessionPart]
    public var marks: [Mark]
    public var pauses: [SessionPause]
    public var outline: SessionOutline?
    public var ended: Bool

    public init(
        id: String,
        title: String,
        startedAt: Date,
        parts: [SessionPart] = [],
        marks: [Mark] = [],
        pauses: [SessionPause] = [],
        outline: SessionOutline? = nil,
        ended: Bool = false
    ) {
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.parts = parts
        self.marks = marks
        self.pauses = pauses
        self.outline = outline
        self.ended = ended
    }

    /// 与网页相同的会话 ID 格式："s" + base36(毫秒时间戳)。
    public static func makeSessionId(now: Date = Date()) -> String {
        let ms = max(1, Int64((now.timeIntervalSince1970 * 1000).rounded()))
        return "s" + String(ms, radix: 36)
    }

    /// 按触发时刻所在的半开区间定位。整秒向下取整，段尾不足一秒仍可回听。
    public func markPosition(at time: Date) -> (part: Int, t: Int)? {
        guard let part = parts.last(where: { $0.startedAt <= time }) else { return nil }
        if let end = part.endedAt, time >= end { return nil }
        return (part.idx, Int(time.timeIntervalSince(part.startedAt)))
    }
}

/// 判断单条标记是否属于有效问答/回顾记录（排除 gate_no 与 photo）。
public func isRealMark(_ mark: Mark) -> Bool {
    mark.kind != "gate_no" && mark.kind != "photo"
}

/// 去掉 gate_no 和 photo 后的有效提问/回顾记录。
public func realMarks(_ marks: [Mark]) -> [Mark] {
    marks.filter(isRealMark)
}

/// 与网页 chainFrom 逐字一致：从第 idx 条重建问答链 [{q, a}]。
public func chainFrom(_ marks: [Mark], idx: Int, maxFollowups: Int) -> [QAItem] {
    func kindOf(_ m: Mark) -> String { m.kind.isEmpty ? "answer" : m.kind }
    func isOk(_ m: Mark) -> Bool {
        let k = kindOf(m)
        return m.error.isEmpty && (k == "answer" || k == "followup")
    }

    guard idx >= 0, idx < marks.count, isOk(marks[idx]) else { return [] }
    var i = idx
    while i >= 0 && !(kindOf(marks[i]) == "answer" && isOk(marks[i])) {
        if i < idx && kindOf(marks[i]) == "answer" {
            return []
        }
        i -= 1
    }
    guard i >= 0 else { return [] }

    var out = [QAItem(q: marks[i].question, a: marks[i].answer)]
    if marks.count > i + 1 {
        for j in (i + 1)..<marks.count {
            if out.count >= 1 + maxFollowups { break }
            let k = kindOf(marks[j])
            if k == "answer" { break }
            if k == "followup" && isOk(marks[j]) {
                out.append(QAItem(q: marks[j].question, a: marks[j].answer))
            }
        }
    }
    return out
}

/// 跨多段累计上课净时长（秒）：已完成段用 endedAt 扣除课间暂停，进行中的最后一段算到 now。
public func sessionElapsedSeconds(_ session: ClassSession, now: Date) -> Int {
    guard !session.parts.isEmpty else { return 0 }
    var total: TimeInterval = 0
    for (i, p) in session.parts.enumerated() {
        if let end = p.endedAt, end >= p.startedAt {
            total += end.timeIntervalSince(p.startedAt)
        } else if i == session.parts.count - 1 {
            total += max(0, now.timeIntervalSince(p.startedAt))
        } else {
            let nextStart = session.parts[i + 1].startedAt
            total += max(0, nextStart.timeIntervalSince(p.startedAt))
        }
    }
    return max(0, Int(total.rounded(.down)))
}

/// 净上课秒数格式化为 mm:ss（分钟不封顶，如 5712 → "95:12"）。
public func formatNetStamp(_ sec: Int) -> String {
    let clamped = max(0, sec)
    let m = clamped / 60
    let s = clamped % 60
    return String(format: "%02d:%02d", m, s)
}

/// 解析实时字幕文件单行 `[mm:ss] 正文`；格式不符返回 nil。
public func parseTranscriptLine(_ line: String) -> (sec: Int, text: String)? {
    guard line.hasPrefix("["), let closeIdx = line.firstIndex(of: "]") else {
        return nil
    }
    let stamp = line[line.index(after: line.startIndex)..<closeIdx]
    let comps = stamp.split(separator: ":", omittingEmptySubsequences: false)
    guard comps.count == 2,
          let m = Int(comps[0]),
          let s = Int(comps[1]),
          m >= 0, (0...59).contains(s),
          comps[0].allSatisfy(\.isNumber),
          comps[1].count == 2,
          comps[1].allSatisfy(\.isNumber)
    else {
        return nil
    }
    let afterBracket = line.index(after: closeIdx)
    var body = String(line[afterBracket...])
    if body.hasPrefix(" ") {
        body.removeFirst()
    }
    let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    return (m * 60 + s, trimmed)
}

/// sessionElapsedSeconds 的反函数：将扣掉暂停的净上课秒数还原为墙钟 Date。
/// 落在最后一段之后时按最后一段起点延伸；无任何分段时退回 session.startedAt + sec。
public func wallDate(forNetSeconds sec: Int, session: ClassSession) -> Date? {
    let target = Double(max(0, sec))
    guard !session.parts.isEmpty else {
        return session.startedAt.addingTimeInterval(target)
    }
    var acc: TimeInterval = 0
    for (i, p) in session.parts.enumerated() {
        let dur: TimeInterval
        if let end = p.endedAt, end >= p.startedAt {
            dur = end.timeIntervalSince(p.startedAt)
        } else if i == session.parts.count - 1 {
            return p.startedAt.addingTimeInterval(max(0, target - acc))
        } else {
            let nextStart = session.parts[i + 1].startedAt
            dur = max(0, nextStart.timeIntervalSince(p.startedAt))
        }
        if target <= acc + dur {
            return p.startedAt.addingTimeInterval(max(0, target - acc))
        }
        acc += dur
    }
    if let last = session.parts.last {
        let baseStart = last.endedAt ?? last.startedAt
        return baseStart.addingTimeInterval(max(0, target - acc))
    }
    return session.startedAt.addingTimeInterval(target)
}

/// 导出文件名构造（与电脑声记 workbench.py:5239-5247 对齐，精确到秒，本地时区）。
public enum ExportNamer {
    public static func audioFileName(partStartedAt: Date, partIndex: Int, calendar: Calendar = .current) -> String {
        "课堂录音_\(stamp(partStartedAt, calendar: calendar))_第\(partIndex + 1)段.m4a"
    }

    public static func marksFileName(sessionStartedAt: Date, calendar: Calendar = .current) -> String {
        "课堂标记_\(stamp(sessionStartedAt, calendar: calendar)).json"
    }

    private static func stamp(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04d%02d%02d_%02d%02d%02d",
            c.year ?? 1970, c.month ?? 1, c.day ?? 1,
            c.hour ?? 0, c.minute ?? 0, c.second ?? 0
        )
    }
}

/// 导出与网页 / 电脑声记 1.17–1.18 逐字兼容的课堂标记 JSON。
public enum MarksExporter {
    private struct ExportPart: Encodable {
        let idx: Int
        let startedAt: String
        let file: String
    }

    private struct ExportPause: Encodable {
        let at: String
    }

    private struct ExportOutline: Encodable {
        let text: String
        let at: String
    }

    private struct ExportMark: Encodable {
        let at: String
        let part: Int
        let t: Int
        let mode: String
        let kind: String
        let more: Int
        let question: String
        let keywords: [String]
        let answer: String
        let basis: String
        let error: String
        let pre: Bool
        let img: Bool
        let name: String?
        let line: String?
        let imageFile: String?
        let offsetSec: Int?
        let context: [String]?
    }

    private struct ExportDoc: Encodable {
        let app: String
        let version: String
        let sid: String
        let title: String
        let startedAt: String
        let parts: [ExportPart]
        let marks: [ExportMark]
        let pauses: [ExportPause]
        let outline: ExportOutline?
    }

    public static func isoString(_ date: Date) -> String {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        return fmt.string(from: date)
    }

    public static func encodeJSON(session: ClassSession, appVersion: String) throws -> Data {
        let nonEmptyParts = session.parts.filter { $0.bytes > 0 }.map { p in
            ExportPart(idx: p.idx, startedAt: isoString(p.startedAt), file: p.file)
        }
        let exportedMarks = session.marks.map { m in
            ExportMark(
                at: isoString(m.at),
                part: m.part,
                t: m.t,
                mode: m.mode,
                kind: m.kind,
                more: m.more,
                question: m.question,
                keywords: m.keywords,
                answer: m.answer,
                basis: m.basis,
                error: m.error,
                pre: m.pre,
                img: m.img,
                name: m.name,
                line: m.line,
                imageFile: m.imageFile,
                offsetSec: m.offsetSec,
                context: m.context
            )
        }
        let exportedPauses = session.pauses.map { ExportPause(at: isoString($0.at)) }
        let exportedOutline: ExportOutline? = {
            guard let o = session.outline, !o.text.isEmpty else { return nil }
            return ExportOutline(text: o.text, at: isoString(o.at))
        }()

        let doc = ExportDoc(
            app: "声记·课堂",
            version: appVersion,
            sid: session.id,
            title: session.title,
            startedAt: isoString(session.startedAt),
            parts: nonEmptyParts,
            marks: exportedMarks,
            pauses: exportedPauses,
            outline: exportedOutline
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(doc)
    }
}
