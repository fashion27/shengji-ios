import Foundation

// MARK: - 录音算哪一节

/// 这次录音属于今天课表里的哪一节（连堂已合并）。对不上返回 nil
public func lessonBlock(
    title: String,
    startedAt: Date,
    plannedStart: Date?,
    today: [CourseOccurrence]
) -> CourseOccurrence? {
    let key = courseKey(title)
    guard !key.isEmpty else { return nil }
    let blocks = mergeBackToBack(today).filter {
        let k = courseKey($0.summary)
        return !k.isEmpty && k == key
    }
    if let plannedStart,
       let matched = blocks.first(where: { abs($0.start.timeIntervalSince(plannedStart)) < 1 }) {
        return matched
    }
    let deadline = startedAt.addingTimeInterval(30 * 60)
    return blocks.first(where: { $0.end > startedAt && $0.start <= deadline })
}

/// 到点自动下课用的那一节。merged 表示由几条合成
public func autoEndBlock(
    title: String,
    startedAt: Date,
    plannedStart: Date?,
    today: [CourseOccurrence]
) -> (end: Date, merged: Bool)? {
    guard let occ = lessonBlock(title: title, startedAt: startedAt, plannedStart: plannedStart, today: today) else {
        return nil
    }
    let deadline = startedAt.addingTimeInterval(30 * 60)
    guard occ.end > startedAt && occ.start <= deadline else {
        return nil
    }
    let key = courseKey(title)
    let parts = today.filter {
        courseKey($0.summary) == key && $0.start >= occ.start && $0.end <= occ.end
    }
    return (occ.end, parts.count > 1)
}

/// 有效自动下课时间（甲 1 / N01 / A02）：
/// - plannedStart、plannedEnd 都有：永远用 plannedEnd，不看当前课表；仍需 plannedEnd > startedAt && plannedStart <= startedAt + 30 分；
///   merged 仅在 autoEndBlock 查得到且结束时间与 plannedEnd 相差 < 1 秒时沿用，否则 false。
/// - 开录时没有锁定下课时间（noPlannedEnd 为 true，随记录存盘）：返回 nil，重启后也不因后来导入课表突然开始倒计时。
/// - 没有 noPlannedEnd 字段且无锁定时间的旧录音：照旧查 autoEndBlock。
public func effectiveAutoEndBlock(
    title: String,
    startedAt: Date,
    plannedStart: Date?,
    plannedEnd: Date?,
    noPlannedEnd: Bool,
    today: [CourseOccurrence]
) -> (end: Date, merged: Bool)? {
    if let plannedStart, let plannedEnd {
        let deadline = startedAt.addingTimeInterval(30 * 60)
        guard plannedEnd > startedAt && plannedStart <= deadline else {
            return nil
        }
        let merged: Bool
        if let block = autoEndBlock(title: title, startedAt: startedAt, plannedStart: plannedStart, today: today),
           abs(block.end.timeIntervalSince(plannedEnd)) < 1 {
            merged = block.merged
        } else {
            merged = false
        }
        return (plannedEnd, merged)
    }
    if noPlannedEnd {
        return nil
    }
    return autoEndBlock(title: title, startedAt: startedAt, plannedStart: plannedStart, today: today)
}

// MARK: - 首页的书与三种排法

public enum HomeMode: Equatable {
    case today
    case preview
    case noSchedule
}

public struct HomeBook: Equatable, Identifiable {
    public enum Kind: Equatable { case lesson, temp, recordingOnly, preview, recorded }
    public let id: String          // 课：courseKey + "|" + 开始时间毫秒；临时笔记："temp"；课表外正在录："rec|" + 录音 ID；预览："next|" + courseKey + "|" + 开始时间毫秒；无课表已录："done|" + courseKey
    public let kind: Kind
    public let title: String       // 原课名；临时笔记固定“临时笔记”
    public let block: CourseOccurrence?

    public init(id: String, kind: Kind, title: String, block: CourseOccurrence?) {
        self.id = id
        self.kind = kind
        self.title = title
        self.block = block
    }
}

/// 刚下课：10 分钟内还停在刚录的那本
public struct HomeHold: Equatable {
    public let bookID: String
    public let until: Date

    public init(bookID: String, until: Date) {
        self.bookID = bookID
        self.until = until
    }
}

public struct HomeRing: Equatable {
    public let mode: HomeMode
    public let books: [HomeBook]

    public init(mode: HomeMode, books: [HomeBook]) {
        self.mode = mode
        self.books = books
    }
}

private func homeMillis(_ date: Date) -> Int64 {
    Int64((date.timeIntervalSince1970 * 1000).rounded())
}

private func homeLessonBookID(courseKey key: String, start: Date) -> String {
    "\(key)|\(homeMillis(start))"
}

/// 按上课时间排，最后一本永远是临时笔记
public func homeBooks(today: [CourseOccurrence], recording: ClassSession?) -> [HomeBook] {
    var books: [HomeBook] = []
    for occ in mergeBackToBack(today) {
        let key = courseKey(occ.summary)
        guard !key.isEmpty else { continue }
        books.append(HomeBook(
            id: homeLessonBookID(courseKey: key, start: occ.start),
            kind: .lesson,
            title: occ.summary,
            block: occ
        ))
    }
    if let rec = recording, !rec.ended {
        let matched = lessonBlock(title: rec.title, startedAt: rec.startedAt, plannedStart: rec.plannedStart, today: today)
        if matched == nil && !isTempLessonTitle(rec.title) {
            books.insert(HomeBook(
                id: "rec|\(rec.id)",
                kind: .recordingOnly,
                title: rec.title,
                block: nil
            ), at: 0)
        }
    }
    books.append(HomeBook(id: "temp", kind: .temp, title: "临时笔记", block: nil))
    return books
}

/// 首页书环：按 noSchedule → today → preview 顺序决定
public func homeRing(
    slots: [ScheduleSlot],
    sessions: [ClassSession],
    recording: ClassSession?,
    hold: HomeHold?,
    now: Date,
    calendar: Calendar = .current
) -> HomeRing {
    let today = slotsToday(slots, now: now, calendar: calendar)
    let hasSchedule = slots.contains { !courseKey($0.title).isEmpty }
    let tempBook = HomeBook(id: "temp", kind: .temp, title: "临时笔记", block: nil)

    if !hasSchedule {
        var books: [HomeBook] = [tempBook]
        var seenKeys = Set<String>()
        let sortedEnded = sessions
            .filter(\.ended)
            .sorted { a, b in
                if a.startedAt != b.startedAt { return a.startedAt > b.startedAt }
                return a.id < b.id
            }
        for s in sortedEnded {
            let key = courseKey(s.title)
            guard !key.isEmpty, !isTempLessonTitle(s.title), !seenKeys.contains(key) else { continue }
            seenKeys.insert(key)
            books.append(HomeBook(id: "done|\(key)", kind: .recorded, title: s.title, block: nil))
            if seenKeys.count >= 4 { break }
        }
        if let rec = recording, !rec.ended {
            let recKey = courseKey(rec.title)
            if !recKey.isEmpty && !isTempLessonTitle(rec.title) && !books.contains(where: { $0.id == "done|\(recKey)" }) {
                books.insert(HomeBook(id: "rec|\(rec.id)", kind: .recordingOnly, title: rec.title, block: nil), at: 0)
            }
        }
        return HomeRing(mode: .noSchedule, books: books)
    }

    let todayBooks = homeBooks(today: today, recording: recording)
    let isRecording = (recording != nil && !(recording!.ended))
    let holdActive: Bool = {
        guard let hold, now < hold.until else { return false }
        return todayBooks.contains(where: { $0.id == hold.bookID })
    }()
    let hasUnendedToday = mergeBackToBack(today).contains {
        !courseKey($0.summary).isEmpty && $0.end > now
    }
    if isRecording || holdActive || hasUnendedToday {
        return HomeRing(mode: .today, books: todayBooks)
    }

    var previewBooks: [HomeBook] = []
    var seenKeys = Set<String>()
    for offset in 1...30 {
        guard let day = calendar.date(byAdding: .day, value: offset, to: now) else { continue }
        let blocks = mergeBackToBack(slotsToday(slots, now: day, calendar: calendar))
        for occ in blocks {
            let key = courseKey(occ.summary)
            guard !key.isEmpty, !seenKeys.contains(key) else { continue }
            seenKeys.insert(key)
            previewBooks.append(HomeBook(
                id: "next|\(key)|\(homeMillis(occ.start))",
                kind: .preview,
                title: occ.summary,
                block: occ
            ))
            if previewBooks.count >= 4 { break }
        }
        if previewBooks.count >= 4 { break }
    }
    if previewBooks.isEmpty {
        return HomeRing(mode: .preview, books: [tempBook])
    }
    previewBooks.insert(tempBook, at: 1)
    return HomeRing(mode: .preview, books: previewBooks)
}

/// 正在录的是哪本；没在录返回 nil
public func recordingBookID(_ books: [HomeBook], recording: ClassSession?, today: [CourseOccurrence]) -> String? {
    guard let rec = recording, !rec.ended else { return nil }
    if let occ = lessonBlock(title: rec.title, startedAt: rec.startedAt, plannedStart: rec.plannedStart, today: today) {
        let key = courseKey(occ.summary)
        let id = homeLessonBookID(courseKey: key, start: occ.start)
        return books.contains(where: { $0.id == id }) ? id : nil
    }
    if isTempLessonTitle(rec.title) {
        return books.contains(where: { $0.id == "temp" }) ? "temp" : nil
    }
    let recKey = courseKey(rec.title)
    if !recKey.isEmpty {
        let doneID = "done|\(recKey)"
        if books.contains(where: { $0.id == doneID }) {
            return doneID
        }
    }
    let recID = "rec|\(rec.id)"
    return books.contains(where: { $0.id == recID }) ? recID : nil
}

// MARK: - 默认落在哪本

public func landingBookID(_ books: [HomeBook], now: Date) -> String {
    let lessons = books.filter { $0.kind == .lesson && $0.block != nil }
    if let ongoing = lessons
        .filter({
            guard let b = $0.block else { return false }
            return b.start <= now && now < b.end
        })
        .sorted(by: { $0.block!.start > $1.block!.start })
        .first {
        return ongoing.id
    }
    if let upcoming = lessons
        .filter({
            guard let b = $0.block else { return false }
            return b.start > now
        })
        .sorted(by: { $0.block!.start < $1.block!.start })
        .first {
        return upcoming.id
    }
    return books.first(where: { $0.id == "temp" })?.id ?? books.last?.id ?? "temp"
}

public func landingBookID(_ ring: HomeRing, now: Date) -> String {
    switch ring.mode {
    case .today:
        return landingBookID(ring.books, now: now)
    case .preview, .noSchedule:
        return ring.books.first?.id ?? "temp"
    }
}

public struct HomePick: Equatable {
    public let id: String
    public let at: Date

    public init(id: String, at: Date) {
        self.id = id
        self.at = at
    }
}

/// 离开首页满 2 分钟后，是否应清掉 homePick（只清离开前选的；离开期间从课表带回来的保留）
public func shouldClearHomePick(_ pick: HomePick?, leftHomeAt: Date?, now: Date) -> Bool {
    guard let pick, let left = leftHomeAt, now.timeIntervalSince(left) >= 120 else {
        return false
    }
    return pick.at <= left
}

/// 正在录 > 用户选的（还在列表里）> 没过期的 hold（今天另一本已开始未结束时不生效）> 默认
public func resolveHomeBook(
    _ ring: HomeRing,
    recordingID: String?,
    hold: HomeHold?,
    pick: HomePick?,
    now: Date
) -> String {
    if let recordingID, ring.books.contains(where: { $0.id == recordingID }) {
        return recordingID
    }
    if let pick, ring.books.contains(where: { $0.id == pick.id }) {
        return pick.id
    }
    if let hold, now < hold.until, ring.books.contains(where: { $0.id == hold.bookID }) {
        let otherOngoing = ring.books.contains { book in
            guard book.kind == .lesson, book.id != hold.bookID, let b = book.block else { return false }
            return b.start <= now && now < b.end
        }
        if !otherOngoing {
            return hold.bookID
        }
    }
    return landingBookID(ring, now: now)
}

// MARK: - 已录和状态

public func isRecorded(_ book: HomeBook, sessions: [ClassSession], today: [CourseOccurrence]) -> Bool {
    guard book.kind == .lesson, let block = book.block else { return false }
    let bookKey = courseKey(block.summary)
    guard !bookKey.isEmpty else { return false }
    return sessions.contains { session in
        guard session.ended,
              let occ = lessonBlock(
                title: session.title,
                startedAt: session.startedAt,
                plannedStart: session.plannedStart,
                today: today
              ) else {
            return false
        }
        return courseKey(occ.summary) == bookKey && abs(occ.start.timeIntervalSince(block.start)) < 1
    }
}

public enum HomeBookState: Equatable {
    case recording
    case ongoing(minutes: Int, recorded: Bool)
    case upcoming
    case ended(recorded: Bool)
    case temp
    case noSchedule
    case preview
    case recorded
}

public func homeBookState(
    _ book: HomeBook,
    ring: HomeRing,
    sessions: [ClassSession],
    today: [CourseOccurrence],
    recordingID: String?,
    now: Date
) -> HomeBookState {
    if let recordingID, recordingID == book.id {
        return .recording
    }
    switch book.kind {
    case .recordingOnly:
        return .recording
    case .preview:
        return .preview
    case .recorded:
        return .recorded
    case .temp:
        if ring.mode == .noSchedule {
            return .noSchedule
        }
        return .temp
    case .lesson:
        guard let block = book.block else { return .temp }
        let recorded = isRecorded(book, sessions: sessions, today: today)
        if block.start <= now && now < block.end {
            let mins = max(0, Int((now.timeIntervalSince(block.start) / 60.0).rounded(.down)))
            return .ongoing(minutes: mins, recorded: recorded)
        }
        if block.start > now {
            return .upcoming
        }
        return .ended(recorded: recorded)
    }
}

// MARK: - 文字

public enum HomeButton: Equatable {
    case none
    case record
    case importSchedule
}

public struct HomeBookText: Equatable {
    public let time: String
    public let title: String
    public let note: String
    public let noteIsWarning: Bool
    public let button: HomeButton

    public init(time: String, title: String, note: String, noteIsWarning: Bool, button: HomeButton) {
        self.time = time
        self.title = title
        self.note = note
        self.noteIsWarning = noteIsWarning
        self.button = button
    }
}

private func homeFormatHM(_ date: Date, calendar: Calendar) -> String {
    let c = calendar.dateComponents([.hour, .minute], from: date)
    return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
}

private func homeTimeRange(_ block: CourseOccurrence, calendar: Calendar) -> String {
    "\(homeFormatHM(block.start, calendar: calendar)) – \(homeFormatHM(block.end, calendar: calendar))"
}

private func homeWeekdayName(_ date: Date, calendar: Calendar) -> String {
    let wd = calendar.component(.weekday, from: date)
    let names = ["", "周日", "周一", "周二", "周三", "周四", "周五", "周六"]
    return (1...7).contains(wd) ? names[wd] : ""
}

private func homePreviewTime(_ block: CourseOccurrence, now: Date, calendar: Calendar) -> String {
    let range = homeTimeRange(block, calendar: calendar)
    let startNow = calendar.startOfDay(for: now)
    let startNext = calendar.startOfDay(for: block.start)
    let dayDiff = calendar.dateComponents([.day], from: startNow, to: startNext).day ?? 0
    if dayDiff == 1 {
        return "明天 \(range)"
    }
    if (2...7).contains(dayDiff) {
        let wd = homeWeekdayName(block.start, calendar: calendar)
        return "下节 · \(wd) \(range)"
    }
    let c = calendar.dateComponents([.month, .day], from: block.start)
    return "下节 · \(c.month ?? 1) 月 \(c.day ?? 1) 日 \(range)"
}

public func homeBookText(
    _ book: HomeBook,
    state: HomeBookState,
    now: Date,
    calendar: Calendar = .current
) -> HomeBookText {
    let range = book.block.map { homeTimeRange($0, calendar: calendar) }
    switch state {
    case .recording:
        return HomeBookText(time: range ?? "", title: book.title, note: "", noteIsWarning: false, button: .none)
    case let .ongoing(minutes, recorded):
        if recorded {
            return HomeBookText(time: range ?? "", title: book.title, note: "已录一段", noteIsWarning: false, button: .record)
        }
        if minutes == 0 {
            return HomeBookText(time: range ?? "", title: book.title, note: "", noteIsWarning: false, button: .record)
        }
        return HomeBookText(time: range ?? "", title: book.title, note: "已开课 \(minutes) 分钟", noteIsWarning: true, button: .record)
    case .upcoming:
        return HomeBookText(time: range ?? "", title: book.title, note: "", noteIsWarning: false, button: .record)
    case let .ended(recorded):
        return HomeBookText(time: range ?? "", title: book.title, note: recorded ? "已录" : "未录", noteIsWarning: false, button: .none)
    case .temp:
        return HomeBookText(time: "", title: "临时笔记", note: "", noteIsWarning: false, button: .record)
    case .noSchedule:
        return HomeBookText(time: "", title: "还没有课表", note: "", noteIsWarning: false, button: .importSchedule)
    case .preview:
        let time = book.block.map { homePreviewTime($0, now: now, calendar: calendar) } ?? ""
        return HomeBookText(time: time, title: book.title, note: "", noteIsWarning: false, button: .none)
    case .recorded:
        return HomeBookText(time: "", title: book.title, note: "", noteIsWarning: false, button: .record)
    }
}

/// “12 月 18 日 周五 · 今天 3 节”
public func homeDateLine(slots: [ScheduleSlot], now: Date, calendar: Calendar = .current) -> String {
    let c = calendar.dateComponents([.month, .day], from: now)
    let wd = homeWeekdayName(now, calendar: calendar)
    let base = "\(c.month ?? 1) 月 \(c.day ?? 1) 日 \(wd)"
    let hasSchedule = slots.contains { !courseKey($0.title).isEmpty }
    guard hasSchedule else { return base }

    let blocks = mergeBackToBack(slotsToday(slots, now: now, calendar: calendar)).filter {
        !courseKey($0.summary).isEmpty
    }
    if blocks.isEmpty {
        return "\(base) · 今天没课"
    }
    if blocks.allSatisfy({ $0.end <= now }) {
        return "\(base) · 今天上完了"
    }
    return "\(base) · 今天 \(blocks.count) 节"
}

// MARK: - 临时课名、开录目标

public func tempLessonTitle(at: Date, calendar: Calendar = .current) -> String {
    let c = calendar.dateComponents([.month, .day, .hour, .minute], from: at)
    return String(format: "临时 · %d 月 %d 日 %02d:%02d", c.month ?? 1, c.day ?? 1, c.hour ?? 0, c.minute ?? 0)
}

private let tempLessonRegex = try! NSRegularExpression(
    pattern: #"^临时 · (1[0-2]|[1-9]) 月 (3[01]|[12]\d|[1-9]) 日 ([01]\d|2[0-3]):([0-5]\d)$"#
)

/// 只认“临时 · M 月 D 日 HH:mm”完整格式
public func isTempLessonTitle(_ title: String) -> Bool {
    let ns = title as NSString
    let range = NSRange(location: 0, length: ns.length)
    guard let match = tempLessonRegex.firstMatch(in: title, range: range),
          match.range.location == 0,
          match.range.length == ns.length,
          let month = Int(ns.substring(with: match.range(at: 1))),
          let day = Int(ns.substring(with: match.range(at: 2))) else {
        return false
    }
    let maxDay: Int
    switch month {
    case 2: maxDay = 29
    case 4, 6, 9, 11: maxDay = 30
    default: maxDay = 31
    }
    return day >= 1 && day <= maxDay
}

public struct RecordTarget: Equatable {
    public let title: String
    public let plannedStart: Date?
    public let plannedEnd: Date?

    public init(title: String, plannedStart: Date?, plannedEnd: Date? = nil) {
        self.title = title
        self.plannedStart = plannedStart
        self.plannedEnd = plannedEnd
    }
}

public func recordTarget(for book: HomeBook, now: Date, calendar: Calendar = .current) -> RecordTarget {
    switch book.kind {
    case .lesson:
        if let block = book.block {
            let ec = calendar.dateComponents([.hour, .minute], from: block.end)
            let endsAtMidnightCap = (ec.hour == 23 && ec.minute == 59)
            return RecordTarget(
                title: book.title,
                plannedStart: block.start,
                plannedEnd: endsAtMidnightCap ? nil : block.end
            )
        }
        return RecordTarget(title: tempLessonTitle(at: now, calendar: calendar), plannedStart: nil, plannedEnd: nil)
    case .recorded:
        return RecordTarget(title: book.title, plannedStart: nil, plannedEnd: nil)
    case .temp, .preview, .recordingOnly:
        return RecordTarget(title: tempLessonTitle(at: now, calendar: calendar), plannedStart: nil, plannedEnd: nil)
    }
}
