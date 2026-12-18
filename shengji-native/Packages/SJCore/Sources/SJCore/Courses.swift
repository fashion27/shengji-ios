import Foundation

public struct ScheduleSlot: Codable, Equatable {
    public let id: String?
    public let weekday: Int
    public let start: String
    public let end: String
    public let title: String
    public let dates: [String]?

    public init(id: String? = nil, weekday: Int, start: String, end: String, title: String, dates: [String]? = nil) {
        self.id = id
        self.weekday = weekday
        self.start = start
        self.end = end
        self.title = title
        self.dates = dates
    }
}

public struct CourseOccurrence: Equatable {
    public let summary: String
    public let start: Date
    public let end: Date

    public init(summary: String, start: Date, end: Date) {
        self.summary = summary
        self.start = start
        self.end = end
    }
}

private enum CourseRegex {
    static let whitespace = try! NSRegularExpression(pattern: #"\s+"#)
    static let bracketPair = try! NSRegularExpression(pattern: #"\s*[（(\[【]([^（）()\[\]【】]*)[）)\]】]"#)
    static let segSep = try! NSRegularExpression(pattern: #"[\s,，、/／;；]+"#)
    static let trailingPunct = try! NSRegularExpression(pattern: #"[-_·—–:：,，、/／ ]+$"#)
    static let hm = try! NSRegularExpression(pattern: #"^(\d{1,2}):(\d{2})$"#)

    static let junk: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"^(?:20)?(?:1[89]|2\d)级(?:[\u4E00-\u9FA5A-Za-z]{0,10})?(?:\d{1,2}(?:[-~～至]\d{1,2})?班)?$"#),
        try! NSRegularExpression(pattern: #"^(?:20)?(?:1[89]|2\d)[\u4E00-\u9FA5A-Za-z]{1,10}?\d{1,2}(?:[-~～至]\d{1,2})?班$"#),
        try! NSRegularExpression(pattern: #"^(?:1[89]|2\d)(?![\u4E00-\u9FA5]*(?:世纪|年代|年))[\u4E00-\u9FA5]{2,10}$"#),
        try! NSRegularExpression(pattern: #"^\d{1,2}(?:[-~～至]\d{1,2})?班$"#),
        try! NSRegularExpression(pattern: #"^(?:第?\d{1,2}(?:[-~～至]\d{1,2})?周|[单双]周)$"#),
        try! NSRegularExpression(pattern: #"^第?\d{1,2}(?:[-~～至]\d{1,2})?节$"#),
        try! NSRegularExpression(pattern: #"^(?:\d{4,}|[A-Za-z]{1,4}[-_]?\d{3,})$"#),
    ]
}

/// 与网页 cleanIcsTitle / 电脑 clean_ics_title 逐字一致。
public func cleanIcsTitle(_ raw: String) -> String {
    let normalized = replaceRegex(raw, CourseRegex.whitespace, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    let ns = normalized as NSString
    let matches = CourseRegex.bracketPair.matches(in: normalized, range: NSRange(location: 0, length: ns.length))
    var out = ""
    var last = 0
    for m in matches {
        out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
        let all = ns.substring(with: m.range)
        let inner = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        let segs = splitRegex(inner, CourseRegex.segSep).filter { !$0.isEmpty }
        let allJunk = !segs.isEmpty && segs.allSatisfy { seg in
            let segNS = seg as NSString
            let segRange = NSRange(location: 0, length: segNS.length)
            return CourseRegex.junk.contains { $0.firstMatch(in: seg, range: segRange) != nil }
        }
        if !allJunk {
            out += all
        }
        last = m.range.location + m.range.length
    }
    out += ns.substring(from: last)

    out = replaceRegex(out, CourseRegex.whitespace, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    out = replaceRegex(out, CourseRegex.trailingPunct, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    return out.isEmpty ? normalized : out
}

public func courseKey(_ name: String) -> String {
    replaceRegex(cleanIcsTitle(name), CourseRegex.whitespace, with: "").lowercased()
}

/// 电脑推来的科目名 → 本地课名映射。
public func matchDeskCourses(local: [String], desk: [String]) -> [String: String] {
    var byKey: [String: String] = [:]
    for c in local {
        let k = courseKey(c)
        if !k.isEmpty, byKey[k] == nil {
            byKey[k] = c
        }
    }
    var out: [String: String] = [:]
    for d in desk {
        out[d] = byKey[courseKey(d)] ?? d
    }
    return out
}

/// 与网页 slotsToday 一致：weekday 周一=0，有 dates 时仅在这些日期生效。
public func slotsToday(_ slots: [ScheduleSlot], now: Date, calendar: Calendar = .current) -> [CourseOccurrence] {
    let comps = calendar.dateComponents([.year, .month, .day, .weekday], from: now)
    guard let y = comps.year, let m = comps.month, let d = comps.day, let calWd = comps.weekday,
          let day0 = calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 0, minute: 0, second: 0))
    else { return [] }

    // Calendar.weekday: 周日=1, 周一=2 ... 周六=7 → 转为 周一=0 ... 周日=6
    let wd = (calWd + 5) % 7
    let ds = String(format: "%04d-%02d-%02d", y, m, d)

    var out: [CourseOccurrence] = []
    for slot in slots {
        guard slot.weekday == wd, !slot.title.isEmpty else { continue }
        if let dates = slot.dates, !dates.isEmpty, !dates.contains(ds) {
            continue
        }
        guard let startMin = parseHM(slot.start), let endMin = parseHM(slot.end), endMin > startMin else {
            continue
        }
        let startDate = day0.addingTimeInterval(TimeInterval(startMin * 60))
        let endDate = day0.addingTimeInterval(TimeInterval(endMin * 60))
        out.append(CourseOccurrence(summary: slot.title, start: startDate, end: endDate))
    }
    return out.sorted { $0.start < $1.start }
}

/// 连堂：同一天里相邻的两条（中间没有别的课）、清洗后同课名、间隔不超过 maxGap，合成一条。
/// 课表常把四节课写成两条（中间大课间 20 分钟），下课倒计时只该在最后一条结束时出现。
/// 有重叠的同名条目也合并，取较晚的结束时间。
public func mergeBackToBack(_ occ: [CourseOccurrence], maxGap: TimeInterval = 30 * 60) -> [CourseOccurrence] {
    var out: [CourseOccurrence] = []
    for o in occ.sorted(by: { $0.start < $1.start }) {
        if let last = out.last,
           courseKey(last.summary) == courseKey(o.summary), !courseKey(o.summary).isEmpty,
           o.start.timeIntervalSince(last.end) <= maxGap,
           Calendar.current.isDate(last.start, inSameDayAs: o.start) {
            out[out.count - 1] = CourseOccurrence(summary: last.summary, start: last.start, end: max(last.end, o.end))
        } else {
            out.append(o)
        }
    }
    return out
}

/// 正在上的课优先；否则 aheadMinutes 分钟内即将开始的最近一节。
public func currentOccurrence(_ occ: [CourseOccurrence], now: Date, aheadMinutes: Int = 15) -> CourseOccurrence? {
    let ongoing = occ
        .filter { $0.start <= now && now < $0.end }
        .sorted { $0.start > $1.start }
        .first
    if let ongoing { return ongoing }

    let aheadSec = TimeInterval(aheadMinutes * 60)
    return occ
        .filter { $0.start > now && $0.start.timeIntervalSince(now) <= aheadSec }
        .sorted { $0.start < $1.start }
        .first
}

/// 课表去重课名列表（按首次出现顺序）。
public func slotCourses(_ slots: [ScheduleSlot]) -> [String] {
    var seen = Set<String>()
    var out: [String] = []
    for s in slots where !s.title.isEmpty {
        if seen.insert(s.title).inserted {
            out.append(s.title)
        }
    }
    return out
}

/// 与网页 noteJoin 逐字一致：手写在前、电脑整理在后，超长只截电脑那份。
public func noteJoin(hand: String, desk: String, maxChars: Int) -> String {
    let h = normalizeNewlines(hand).trimmingCharacters(in: .whitespacesAndNewlines)
    let d = normalizeNewlines(desk).trimmingCharacters(in: .whitespacesAndNewlines)
    if d.isEmpty { return String(h.prefix(maxChars)) }
    if h.isEmpty { return String(d.prefix(maxChars)) }
    let room = maxChars - h.count - 2
    if room > 0 {
        return h + "\n\n" + String(d.prefix(room))
    }
    return String(h.prefix(maxChars))
}

private func normalizeNewlines(_ s: String) -> String {
    s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
}

private func parseHM(_ raw: String) -> Int? {
    let ns = raw as NSString
    guard let m = CourseRegex.hm.firstMatch(in: raw, range: NSRange(location: 0, length: ns.length)),
          let h = Int(ns.substring(with: m.range(at: 1))),
          let min = Int(ns.substring(with: m.range(at: 2))),
          (0...23).contains(h), (0...59).contains(min)
    else { return nil }
    return h * 60 + min
}

private func replaceRegex(_ text: String, _ rx: NSRegularExpression, with template: String) -> String {
    let ns = text as NSString
    return rx.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: template)
}

private func splitRegex(_ text: String, _ rx: NSRegularExpression) -> [String] {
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
