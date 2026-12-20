import Foundation

// MARK: - 一天的课卡与配对

public struct DayCard: Equatable, Identifiable {
    public enum Kind: Equatable { case recorded, recording, upcoming, missed }
    public let id: String             // 有录音："s|" + 第一段录音 ID；没有："b|" + courseKey + "|" + 开始毫秒
    public let kind: Kind
    public let title: String          // 原课名
    public let start: Date
    public let end: Date
    public let sessionIDs: [String]   // 从早到晚；没有就空

    public init(id: String, kind: Kind, title: String, start: Date, end: Date, sessionIDs: [String]) {
        self.id = id
        self.kind = kind
        self.title = title
        self.start = start
        self.end = end
        self.sessionIDs = sessionIDs
    }
}

private func dayMillis(_ date: Date) -> Int64 {
    Int64((date.timeIntervalSince1970 * 1000).rounded())
}

private func effectiveSessionEnd(_ session: ClassSession, isRecording: Bool, now: Date) -> Date {
    if isRecording {
        return max(session.startedAt, now)
    }
    let validEnds = session.parts.compactMap { part -> Date? in
        guard part.bytes > 0, part.writeFailed != true, let end = part.endedAt else { return nil }
        return end
    }
    if let lastEnd = validEnds.max() {
        return max(session.startedAt, lastEnd)
    }
    return session.startedAt
}

public func dayCards(
    day: Date,
    slots: [ScheduleSlot],
    effectiveFrom: Date?,
    sessions: [ClassSession],
    recording: ClassSession?,
    now: Date,
    isTemp: (String) -> Bool,
    calendar: Calendar = .current
) -> [DayCard] {
    let dayStart = calendar.startOfDay(for: day)
    let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(24 * 3600)

    // 1. 当天课表合并连堂，丢掉空课名
    let blocks = mergeBackToBack(slotsToday(slots, now: day, calendar: calendar)).filter {
        !courseKey($0.summary).isEmpty
    }

    // 2. 当天录音：已结束 + 正在录（同 ID 只留正在录的），从早到晚
    var daySessions: [(session: ClassSession, isRecording: Bool)] = sessions
        .filter { $0.ended && calendar.isDate($0.startedAt, inSameDayAs: day) }
        .map { ($0, false) }

    if let rec = recording, !rec.ended, calendar.isDate(rec.startedAt, inSameDayAs: day) {
        daySessions.removeAll { $0.session.id == rec.id }
        daySessions.append((rec, true))
    }

    daySessions.sort { a, b in
        if a.session.startedAt != b.session.startedAt {
            return a.session.startedAt < b.session.startedAt
        }
        return a.session.id < b.session.id
    }

    // 3. 配对
    var matchedByBlock: [Int: [(session: ClassSession, isRecording: Bool)]] = [:]
    var unmatchedGroups: [[(session: ClassSession, isRecording: Bool)]] = []

    for item in daySessions {
        let s = item.session
        let key = courseKey(s.title)
        if key.isEmpty || isTemp(s.title) {
            unmatchedGroups.append([item])
            continue
        }

        let matchedIndex: Int?
        if let planned = s.plannedStart {
            matchedIndex = blocks.firstIndex {
                courseKey($0.summary) == key && abs($0.start.timeIntervalSince(planned)) < 1
            }
        } else {
            let candidates = blocks.enumerated().filter { _, b in
                guard courseKey(b.summary) == key else { return false }
                let lo = b.start.addingTimeInterval(-30 * 60)
                let hi = b.end.addingTimeInterval(30 * 60)
                return s.startedAt >= lo && s.startedAt <= hi
            }
            matchedIndex = candidates.min(by: {
                abs(s.startedAt.timeIntervalSince($0.element.start)) < abs(s.startedAt.timeIntervalSince($1.element.start))
            })?.offset
        }

        if let idx = matchedIndex {
            matchedByBlock[idx, default: []].append(item)
        } else {
            // 4. 没配上的：同一门课、和上一张没配上的卡间隔 ≤ 30 分钟就并进去
            if let lastGroup = unmatchedGroups.last,
               let lastFirst = lastGroup.first,
               !courseKey(lastFirst.session.title).isEmpty,
               !isTemp(lastFirst.session.title),
               courseKey(lastFirst.session.title) == key {
                let lastEnd = lastGroup
                    .map { effectiveSessionEnd($0.session, isRecording: $0.isRecording, now: now) }
                    .max() ?? lastFirst.session.startedAt
                if s.startedAt.timeIntervalSince(lastEnd) <= 30 * 60 {
                    unmatchedGroups[unmatchedGroups.count - 1].append(item)
                    continue
                }
            }
            unmatchedGroups.append([item])
        }
    }

    // 5. 生成卡
    var cards: [DayCard] = []

    func makeRecordedCard(title: String, items: [(session: ClassSession, isRecording: Bool)]) -> DayCard {
        let first = items[0].session
        let start = first.startedAt
        let rawEnd = items
            .map { effectiveSessionEnd($0.session, isRecording: $0.isRecording, now: now) }
            .max() ?? start
        let end = max(start, min(dayEnd, rawEnd))
        let hasRecording = items.contains { $0.isRecording }
        return DayCard(
            id: "s|\(first.id)",
            kind: hasRecording ? .recording : .recorded,
            title: title,
            start: start,
            end: end,
            sessionIDs: items.map { $0.session.id }
        )
    }

    for (idx, block) in blocks.enumerated() {
        if let items = matchedByBlock[idx], !items.isEmpty {
            cards.append(makeRecordedCard(title: block.summary, items: items))
        } else {
            // 6. 没录音的 block
            let id = "b|\(courseKey(block.summary))|\(dayMillis(block.start))"
            if block.end > now {
                cards.append(DayCard(
                    id: id,
                    kind: .upcoming,
                    title: block.summary,
                    start: block.start,
                    end: block.end,
                    sessionIDs: []
                ))
            } else if let eff = effectiveFrom, dayStart >= calendar.startOfDay(for: eff) {
                cards.append(DayCard(
                    id: id,
                    kind: .missed,
                    title: block.summary,
                    start: block.start,
                    end: block.end,
                    sessionIDs: []
                ))
            }
        }
    }

    for group in unmatchedGroups where !group.isEmpty {
        cards.append(makeRecordedCard(title: group[0].session.title, items: group))
    }

    // 7. 按 start 排，一样早按 id
    return cards.sorted { a, b in
        if a.start != b.start { return a.start < b.start }
        return a.id < b.id
    }
}

/// 日期下面的小点，最多 3 个课名：过去的日子取有录音的卡，今天和将来取全部卡
public func dayDots(_ cards: [DayCard], day: Date, now: Date, calendar: Calendar = .current) -> [String] {
    let isPast = calendar.startOfDay(for: day) < calendar.startOfDay(for: now)
    let picked = isPast ? cards.filter { !$0.sessionIDs.isEmpty } : cards
    return Array(picked.prefix(3).map(\.title))
}

/// 这门课录了几节：配对后有录音的卡数（分几次录的算一节）。正在录的不算
public func lessonCount(
    courseKey targetKey: String,
    sessions: [ClassSession],
    slots: [ScheduleSlot],
    calendar: Calendar = .current
) -> Int {
    guard !targetKey.isEmpty else { return 0 }
    let ended = sessions.filter { $0.ended && courseKey($0.title) == targetKey }
    var byDay: [Date: [ClassSession]] = [:]
    for s in ended {
        let day = calendar.startOfDay(for: s.startedAt)
        byDay[day, default: []].append(s)
    }
    var count = 0
    for (day, daySessions) in byDay {
        let cards = dayCards(
            day: day,
            slots: slots,
            effectiveFrom: nil,
            sessions: daySessions,
            recording: nil,
            now: .distantFuture,
            isTemp: { _ in false },
            calendar: calendar
        )
        count += cards.filter { !$0.sessionIDs.isEmpty }.count
    }
    return count
}

// MARK: - 摆在时间轴上

public struct PlacedCard: Equatable {
    public let card: DayCard
    public let top: Double
    public let height: Double
    public let column: Int
    public let columns: Int      // 1 或 2
    public let more: [DayCard]   // 不为空：这一格写“还有 N 节”

    public init(card: DayCard, top: Double, height: Double, column: Int, columns: Int, more: [DayCard]) {
        self.card = card
        self.top = top
        self.height = height
        self.column = column
        self.columns = columns
        self.more = more
    }
}

public struct DayLayout: Equatable {
    public let firstHour: Int
    public let lastHour: Int
    public let cards: [PlacedCard]

    public init(firstHour: Int, lastHour: Int, cards: [PlacedCard]) {
        self.firstHour = firstHour
        self.lastHour = lastHour
        self.cards = cards
    }
}

public func layoutDay(_ cards: [DayCard], day: Date, calendar: Calendar = .current) -> DayLayout {
    guard !cards.isEmpty else {
        return DayLayout(firstHour: 8, lastHour: 20, cards: [])
    }

    let dayStart = calendar.startOfDay(for: day)
    let hourHeight = 50.0
    let minCardHeight = 56.0

    func hoursSinceStart(_ date: Date) -> Double {
        date.timeIntervalSince(dayStart) / 3600.0
    }

    let earliestHour = cards.map { Int(floor(max(0, hoursSinceStart($0.start)))) }.min() ?? 8
    let latestHour = cards.map { Int(ceil(min(24, max(0, hoursSinceStart($0.end))))) }.max() ?? 20
    let firstHour = min(8, earliestHour)
    let lastHour = min(24, max(20, latestHour))

    let sorted = cards.sorted { a, b in
        if a.start != b.start { return a.start < b.start }
        return a.id < b.id
    }

    struct Draft {
        let card: DayCard
        let top: Double
        var height: Double
    }

    var drafts: [Draft] = sorted.map { c in
        let top = max(0, (hoursSinceStart(c.start) - Double(firstHour)) * hourHeight)
        let durHours = max(0, c.end.timeIntervalSince(c.start)) / 3600.0
        let height = max(minCardHeight, durHours * hourHeight)
        return Draft(card: c, top: top, height: height)
    }

    // 上一张只比下一张晚结束 10 分钟以内（按时间算）：截到下一张的 top，但不低于 56
    for i in 0..<drafts.count {
        for j in (i + 1)..<drafts.count {
            let gap = drafts[i].card.end.timeIntervalSince(drafts[j].card.start)
            if gap > 0 && gap <= 10 * 60 {
                let allowed = drafts[j].top - drafts[i].top
                drafts[i].height = max(minCardHeight, min(drafts[i].height, allowed))
            }
        }
    }

    // 按画出来的范围（碰到超过 1pt）分组
    var groups: [[Draft]] = []
    var currentMaxBottom = -Double.infinity
    for d in drafts {
        let bottom = d.top + d.height
        if let _ = groups.last, d.top < currentMaxBottom - 1.0 {
            groups[groups.count - 1].append(d)
            currentMaxBottom = max(currentMaxBottom, bottom)
        } else {
            groups.append([d])
            currentMaxBottom = bottom
        }
    }

    var placed: [PlacedCard] = []
    for group in groups {
        if group.count == 1 {
            let d = group[0]
            placed.append(PlacedCard(card: d.card, top: d.top, height: d.height, column: 0, columns: 1, more: []))
            continue
        }

        var col0: [Draft] = []
        var col1: [Draft] = []
        var overflow: [Draft] = []
        var end0 = -Double.infinity
        var end1 = -Double.infinity

        for d in group {
            if d.top >= end0 - 1.0 {
                col0.append(d)
                end0 = d.top + d.height
            } else if d.top >= end1 - 1.0 {
                col1.append(d)
                end1 = d.top + d.height
            } else {
                overflow.append(d)
            }
        }

        for d in col0 {
            placed.append(PlacedCard(card: d.card, top: d.top, height: d.height, column: 0, columns: 2, more: []))
        }

        if overflow.isEmpty {
            for d in col1 {
                placed.append(PlacedCard(card: d.card, top: d.top, height: d.height, column: 1, columns: 2, more: []))
            }
        } else {
            let combined = (col1 + overflow).sorted { a, b in
                if a.card.start != b.card.start { return a.card.start < b.card.start }
                return a.card.id < b.card.id
            }
            if let first = combined.first {
                placed.append(PlacedCard(
                    card: first.card,
                    top: first.top,
                    height: minCardHeight,
                    column: 1,
                    columns: 2,
                    more: combined.map(\.card)
                ))
            }
        }
    }

    return DayLayout(firstHour: firstHour, lastHour: lastHour, cards: placed)
}
