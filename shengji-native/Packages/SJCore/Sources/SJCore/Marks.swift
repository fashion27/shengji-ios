import Foundation

public struct SessionPart: Codable, Equatable {
    public let idx: Int
    public let startedAt: Date
    public var endedAt: Date?
    public var file: String
    public var bytes: Int
    /// 本段录音写入失败（可选：旧记录没有该字段时视为 false）
    public var writeFailed: Bool?

    public init(
        idx: Int,
        startedAt: Date,
        endedAt: Date? = nil,
        file: String,
        bytes: Int = 0,
        writeFailed: Bool? = nil
    ) {
        self.idx = idx
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.file = file
        self.bytes = bytes
        self.writeFailed = writeFailed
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
    /// 还没确认并进提纲的定稿（按字幕身份记账，带正文）：上课中优先合并最新、跳过的，下课时按时间补
    public var pending: [OutlineLine]?
    /// 下课补记三次仍没补完、请求失败等：提纲标“部分未整理”
    public var partial: Bool?
    /// 这份快照已包含到第几条待整理流水（崩溃恢复从它之后重放）
    public var journalSeq: Int?
    /// 已并进提纲的最新字幕时间（下课补前面漏掉的内容时要标【补】）
    public var latestMergedAtMs: Int64?
    /// 已并进提纲后老师又改口或撤回、还没改进提纲的句子：下次提纲请求顺带更正；下课还剩着就在提纲页总体提示
    public var fixes: [OutlineFix]?

    public init(text: String, at: Date, upto: Int, pending: [OutlineLine]? = nil, partial: Bool? = nil,
                journalSeq: Int? = nil, latestMergedAtMs: Int64? = nil, fixes: [OutlineFix]? = nil) {
        self.text = text
        self.at = at
        self.upto = upto
        self.pending = pending
        self.partial = partial
        self.journalSeq = journalSeq
        self.latestMergedAtMs = latestMergedAtMs
        self.fixes = fixes
    }
}

/// 已整理进提纲的一句后来被改写或撤回（new 为空是撤回）
public struct OutlineFix: Codable, Equatable {
    public var key: String
    public var atMs: Int64
    public var old: String
    public var new: String
    /// 已经顺带发给模型、提纲也更新了，但新提纲里还能原样找到旧说法：没法确认改对了（取舍 T01）
    public var sent: Bool?

    public init(key: String, atMs: Int64, old: String, new: String, sent: Bool? = nil) {
        self.key = key
        self.atMs = atMs
        self.old = old
        self.new = new
        self.sent = sent
    }
}

/// 提纲回来后旧说法还能原样找到（去掉空白标点后，至少 4 个字）：这条更正不算改好（取舍 T01）
public func outlineStillHasOld(_ outline: String, fix: OutlineFix) -> Bool {
    // 八审 02：old 自身在两个数字之间的分隔符也要做分隔记号，匹配时两边跳过记号
    // 第 2 轮 R2-02：句号、问号、叹号、空白也算分隔（“600。2分钟”不能压成“6002”）；数字之间的小数点不算
    let mark: Character = "\u{1}"
    let oldMarked = fix.old.replacingOccurrences(
        of: #"(?<=\p{N})(?:\s*[，,、；;｜|。！!？?]\s*|\s+|\.\s+)(?=\p{N})"#, with: "\u{1}", options: .regularExpression)
    let oldChars = Array(PreValidity.compact(oldMarked))
    let oldPos = oldChars.indices.filter { oldChars[$0] != mark }
    let old = oldPos.map { oldChars[$0] }
    guard old.count >= 4 else { return false }
    let oldHasSep = (0..<old.count - 1).map { oldPos[$0 + 1] != oldPos[$0] + 1 }
    // 数字要整段对上：“0.2”不算在“0.25”里找到，“100”不算在“1000”里
    func digitish(_ c: Character) -> Bool { c.isNumber || c == "." }
    // 六审 02：逐行找，主题、要点之间留一个分隔记号。整份去掉空白后，
    // 行尾的“0.2”会和下一行的“15-20”连成“0.215”，被误当成旧说法已经没了
    // 七审 01：分隔记号只用来判断数字边界，匹配时跳过它。老师原话“宽度600像素，高度400像素”
    // 在提纲里可能写成“宽度600像素；高度400像素”，整句旧说法跨两个要点也要算找到
    for row in outline.split(whereSeparator: \.isNewline) {
        let marked = row.replacingOccurrences(of: #"[｜|；;。！!？?]|(?<=\p{N})(?:\s+|\.\s+)(?=\p{N})"#, with: "\u{1}",
                                              options: .regularExpression)
        let chars = Array(PreValidity.compact(marked))
        let pos = chars.indices.filter { chars[$0] != mark }
        let text = pos.map { chars[$0] }
        guard text.count >= old.count else { continue }
        for start in 0...(text.count - old.count) where Array(text[start..<start + old.count]) == old {
            // 提纲在两个数字之间有记号、而 old 同一位置没有记号：“0.2；5个”不能拼成“0.25”
            // 反过来也一样：old 在两个数字之间有分隔、提纲同一位置连着写，“600。2”不能当成“6002”
            let joins = (0..<old.count - 1).contains { i in
                (pos[start + i + 1] != pos[start + i] + 1) != oldHasSep[i] && digitish(old[i]) && digitish(old[i + 1])
            }
            if joins { continue }
            let after = pos[start + old.count - 1] + 1, before = pos[start] - 1
            if let last = old.last, last.isNumber, after < chars.count, digitish(chars[after]) { continue }
            if let first = old.first, first.isNumber, before >= 0, digitish(chars[before]) { continue }
            return true
        }
    }
    return false
}

/// 待并进提纲的一句定稿。key 是字幕身份（同一句修订时不变），seq 只用来推进 upto
public struct OutlineLine: Codable, Equatable {
    public var key: String
    public var seq: Int
    public var atMs: Int64
    public var text: String
    public var movie: Bool

    public init(key: String, seq: Int, atMs: Int64, text: String, movie: Bool) {
        self.key = key
        self.seq = seq
        self.atMs = atMs
        self.text = text
        self.movie = movie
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
    /// 开录时选的是课表里哪一节（合并连堂后的开始时间）；临时课、旧记录为 nil
    public var plannedStart: Date?
    /// 开录时课表里那一节的结束时间，和 plannedStart 成对
    public var plannedEnd: Date?
    /// 用户起的录音名；nil = 用默认名。不改 title，不进上传内容
    public var displayName: String?
    /// 临时笔记选过“不归课”
    public var keepUnfiled: Bool?
    /// 开录时没有锁定下课时间（重启后也不按后来导入的课表自动下课）；旧记录为 nil
    public var noPlannedEnd: Bool?

    public init(
        id: String,
        title: String,
        startedAt: Date,
        parts: [SessionPart] = [],
        marks: [Mark] = [],
        pauses: [SessionPause] = [],
        outline: SessionOutline? = nil,
        ended: Bool = false,
        plannedStart: Date? = nil,
        plannedEnd: Date? = nil,
        displayName: String? = nil,
        keepUnfiled: Bool? = nil,
        noPlannedEnd: Bool? = nil
    ) {
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.parts = parts
        self.marks = marks
        self.pauses = pauses
        self.outline = outline
        self.ended = ended
        self.plannedStart = plannedStart
        self.plannedEnd = plannedEnd
        self.displayName = displayName
        self.keepUnfiled = keepUnfiled
        self.noPlannedEnd = noPlannedEnd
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


// MARK: - 提纲待整理的流水（崩溃恢复用）

/// 待整理变化的一条流水，边上课边追加写盘。按字幕身份重放新增、修订、撤回和已整理，
/// 不依赖只记首次定稿的字幕文件，也不按正文去重。seq 连续递增，和提纲快照里的 journalSeq 对得上
public struct OutlineJournalEntry: Codable, Equatable {
    public static let version = 1
    public var v: Int
    public var seq: Int?
    /// put：新增或修订；del：撤回、退回未定稿；merged：已并进提纲
    public var op: String
    public var line: OutlineLine?
    public var key: String?
    public var keys: [String]?
    public var latest: Int64?

    public static func put(_ line: OutlineLine) -> OutlineJournalEntry {
        OutlineJournalEntry(v: version, op: "put", line: line)
    }
    public static func del(_ key: String) -> OutlineJournalEntry {
        OutlineJournalEntry(v: version, op: "del", key: key)
    }
    public static func merged(_ keys: [String], latest: Int64?) -> OutlineJournalEntry {
        OutlineJournalEntry(v: version, op: "merged", keys: keys, latest: latest)
    }
}

/// 待整理的账：还没并进提纲的句子、已并进的身份、已并进的最新时间
public struct OutlineLedger: Equatable {
    public var pending: [String: OutlineLine] = [:]
    public var merged: Set<String> = []
    public var latestMergedAtMs: Int64?
    /// 出现过的最大字幕序号：恢复后新字幕从它之后编号，不和积压撞号
    public var maxSeq: Int = 0
    /// 从快照起连续用上的最后一条流水序号：快照只声明到这里
    public var journalSeq: Int = 0
    /// 读到过的最大流水序号（用没用上都算）：新流水从它之后编号，不和旧号重复
    public var maxJournalSeq: Int = 0
    /// 流水完整可信。中间缺号、坏记录、不认识的版本都记为不可信：缺的那部分已无法重建，
    /// 后面完整的记录照样按身份用上，调用方按字幕文件补缺口之后的内容，并一直标“部分未整理”
    public var trusted = true
    /// 连续用上的部分里最新的字幕时间（不可信时从这之后按字幕文件补）
    public var lastAtMs: Int64?
    /// 读到了上一版（没有序号）的流水并已按原顺序重放：调用方要存一份带序号的快照，完成迁移
    public var migratedLegacy = false
    /// 快照和流水里出现过的每一版句子（含后来撤回、并进提纲的）。缺号后按字幕文件补缺时，
    /// 和这些句子同一时刻或同样正文的不再补，免得把重放时撤回、改写过的句子复活（五审 M11）
    public var seen: [OutlineLine] = []

    public init() {}

    /// 用上一条记录。坏记录（缺正文的 put、缺身份的 del、未知操作、不认识的版本）不用，返回 false
    @discardableResult
    public mutating func apply(_ e: OutlineJournalEntry) -> Bool {
        guard e.v == OutlineJournalEntry.version else { return false }
        switch e.op {
        case "put":
            guard let line = e.line else { return false }
            maxSeq = max(maxSeq, line.seq)
            seen.append(line)
            if !merged.contains(line.key) { pending[line.key] = line }
        case "del":
            guard let key = e.key else { return false }
            pending[key] = nil
        case "merged":
            guard let keys = e.keys else { return false }
            for key in keys {
                pending[key] = nil
                merged.insert(key)
            }
            if let t = e.latest { latestMergedAtMs = max(latestMergedAtMs ?? t, t) }
        default:
            return false
        }
        return true
    }

    /// 从提纲快照出发，重放它之后的流水。写到一半的坏行跳过；序号不大于快照的（哪个版本都一样）跳过。
    /// 缺号、坏记录、不认识的版本：标不可信，journalSeq 停在最后连续用上的那条，后面完整的记录照样按身份用上。
    /// 上一版没有序号的流水：没有新版快照时按原顺序重放（迁移）；有新版快照说明已经迁移过，跳过。
    /// 没有快照也没有一条能读的流水返回 nil（更早版本上的课）
    public static func replay(_ lines: [String], base: SessionOutline? = nil) -> OutlineLedger? {
        var ledger = OutlineLedger()
        let snap = base?.journalSeq
        for line in base?.pending ?? [] {
            ledger.pending[line.key] = line
            ledger.maxSeq = max(ledger.maxSeq, line.seq)
            ledger.seen.append(line)
        }
        ledger.latestMergedAtMs = base?.latestMergedAtMs
        ledger.journalSeq = snap ?? 0
        ledger.maxJournalSeq = ledger.journalSeq
        var any = snap != nil
        let decoder = JSONDecoder()
        // 五审 M10：读不出序号的坏行（写到一半）等下一条能读的流水来定位：下一条紧接着连续号，坏行就在已用上的范围里；
        // 否则（或它就是最后一行）说不清丢了什么，记为不可信
        var unplaced = false
        for raw in lines {
            guard let data = raw.data(using: .utf8),
                  let e = try? decoder.decode(OutlineJournalEntry.self, from: data) else {
                if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                // 正文解不出来时先尽量读外层序号：快照已覆盖的坏行可以不管，覆盖范围外的坏行要降低可信度
                if let seq = outerSeq(raw) {
                    any = true
                    ledger.maxJournalSeq = max(ledger.maxJournalSeq, seq)
                    if seq > ledger.journalSeq { ledger.trusted = false }
                } else {
                    unplaced = true
                }
                continue
            }
            if unplaced, let seq = e.seq {
                if seq > ledger.journalSeq + 1 { ledger.trusted = false }
                unplaced = false
            }
            guard let seq = e.seq else {
                if snap == nil {
                    any = true
                    ledger.migratedLegacy = true
                    if ledger.apply(e) {
                        if let t = e.line?.atMs { ledger.lastAtMs = max(ledger.lastAtMs ?? t, t) }
                    } else {
                        ledger.trusted = false
                    }
                }
                continue
            }
            any = true
            ledger.maxJournalSeq = max(ledger.maxJournalSeq, seq)
            if seq <= ledger.journalSeq {
                // 六审 03：快照已覆盖的记录不再改状态，但出现过的句子仍记进 seen（流水只追加、不裁剪）：
                // 快照前就撤回的句子，之后缺号按字幕文件补缺时也不能复活
                if e.op == "put", let line = e.line { ledger.seen.append(line) }
                continue
            }
            let contiguous = ledger.trusted && seq == ledger.journalSeq + 1
            guard ledger.apply(e) else {
                ledger.trusted = false
                continue
            }
            if contiguous {
                ledger.journalSeq = seq
                if let t = e.line?.atMs { ledger.lastAtMs = max(ledger.lastAtMs ?? t, t) }
            } else {
                ledger.trusted = false
            }
        }
        // 只有一行读不出的坏行、又没有快照：仍按“更早版本上的课”处理（nil）
        if unplaced { ledger.trusted = false }
        return any ? ledger : nil
    }

    /// 坏行的外层序号：整行是合法对象时直接读，写到一半的按字面找 "seq":数字
    static func outerSeq(_ raw: String) -> Int? {
        if let data = raw.data(using: .utf8),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            guard let n = obj["seq"].flatMap(AskStreamEvent.jsonNumber) else { return nil }
            return Int(exactly: n.doubleValue)
        }
        guard let r = raw.range(of: #""seq"\s*:\s*([0-9]{1,15})(?=[\s,}]|$)"#, options: .regularExpression) else { return nil }
        return Int(raw[r].drop(while: { !$0.isNumber }))
    }
}


/// 追加写的流水文件（一行一条）。上次写到一半崩溃、末尾没有换行时先补换行，新记录独立起行，
/// 不和坏尾拼成一行被一起丢掉；末尾那条若完整（只缺换行）照样能读
public enum JournalFile {
    public static func append(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path), !fm.createFile(atPath: url.path, contents: nil) {
            throw CocoaError(.fileWriteUnknown)
        }
        let fh = try FileHandle(forUpdating: url)
        defer { try? fh.close() }
        let end = try fh.seekToEnd()
        var out = data
        if end > 0 {
            try fh.seek(toOffset: end - 1)
            if try fh.read(upToCount: 1) != Data([0x0A]) { out.insert(0x0A, at: 0) }
            _ = try fh.seekToEnd()
        }
        try fh.write(contentsOf: out)
    }

    /// 按行读出（坏行留给调用方跳过）
    public static func lines(at url: URL) -> [String] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }
}
