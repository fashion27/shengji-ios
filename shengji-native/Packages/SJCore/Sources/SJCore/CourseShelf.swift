import Foundation

// MARK: - 学期

public struct Semester: Hashable, Comparable {
    public enum Term: Int, Hashable, Comparable {
        case spring = 0
        case autumn = 1

        public static func < (lhs: Term, rhs: Term) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    public let year: Int
    public let term: Term

    public init(year: Int, term: Term) {
        self.year = year
        self.term = term
    }

    /// 8–12 月 → 当年 autumn；1 月 → 上一年 autumn；2–7 月 → 当年 spring
    public init(containing date: Date, calendar: Calendar = .current) {
        let c = calendar.dateComponents([.year, .month], from: date)
        let y = c.year ?? 2026
        let m = c.month ?? 1
        if m >= 8 {
            self.year = y
            self.term = .autumn
        } else if m == 1 {
            self.year = y - 1
            self.term = .autumn
        } else {
            self.year = y
            self.term = .spring
        }
    }

    public static func < (lhs: Semester, rhs: Semester) -> Bool {
        if lhs.year != rhs.year {
            return lhs.year < rhs.year
        }
        return lhs.term < rhs.term
    }
}

/// 年级 1–5 写“大一上 … 大五下”；没填、小于 1 或大于 5 写“2026 秋 / 2026 春”
public func semesterTitle(_ s: Semester, enrollYear: Int?) -> String {
    let fallback = "\(s.year) \(s.term == .autumn ? "秋" : "春")"
    guard let enrollYear else { return fallback }
    let grade = s.term == .autumn ? (s.year - enrollYear + 1) : (s.year - enrollYear)
    guard (1...5).contains(grade) else { return fallback }
    let names = ["", "一", "二", "三", "四", "五"]
    let half = s.term == .autumn ? "上" : "下"
    return "大\(names[grade])\(half)"
}

// MARK: - 书架数据结构

public struct ShelfCourse: Equatable, Identifiable {
    public let key: String            // courseKey，就是 id
    public let title: String          // 有排课用课表原名；否则用最近一条录音的原名
    public let weekdays: [Int]        // 周一 = 0，去重升序；无排课为空
    public let lessons: [ClassSession]   // 本学期已结束的，新的在前
    public var id: String { key }

    public init(key: String, title: String, weekdays: [Int], lessons: [ClassSession]) {
        self.key = key
        self.title = title
        self.weekdays = weekdays
        self.lessons = lessons
    }
}

public struct ShelfTerm: Equatable, Identifiable {
    public let semester: Semester
    public let courses: [ShelfCourse]
    public let temp: [ClassSession]      // 临时笔记，新的在前
    public var id: Semester { semester }

    public init(semester: Semester, courses: [ShelfCourse], temp: [ClassSession]) {
        self.semester = semester
        self.courses = courses
        self.temp = temp
    }
}

public struct Shelf: Equatable {
    public let terms: [ShelfTerm]        // 新的在前；空的学期不出现
    public let current: Semester         // “本学期”

    public init(terms: [ShelfTerm], current: Semester) {
        self.terms = terms
        self.current = current
    }
}

private func shelfParseHM(_ raw: String) -> Int {
    let parts = raw.split(separator: ":")
    guard parts.count == 2,
          let h = Int(parts[0]), let m = Int(parts[1]),
          (0...23).contains(h), (0...59).contains(m) else {
        return Int.max
    }
    return h * 60 + m
}

private func shelfParseDate(_ raw: String, calendar: Calendar) -> Date? {
    let parts = raw.split(separator: "-")
    guard parts.count == 3,
          let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
          (1...12).contains(m), (1...31).contains(d) else {
        return nil
    }
    return calendar.date(from: DateComponents(year: y, month: m, day: d))
}

private struct ScheduledCourseMeta {
    let key: String
    let title: String
    var weekdays: Set<Int>
    var earliestWeekday: Int
    var earliestStart: Int
    let firstIndex: Int
}

public func buildShelf(
    slots: [ScheduleSlot],
    effectiveFrom: Date?,
    sessions: [ClassSession],
    now: Date,
    isTemp: (String) -> Bool,
    calendar: Calendar = .current
) -> Shelf {
    let fallbackSemester = Semester(containing: effectiveFrom ?? now, calendar: calendar)
    var scheduledByTerm: [Semester: [String: ScheduledCourseMeta]] = [:]

    for (index, slot) in slots.enumerated() {
        let key = courseKey(slot.title)
        guard !key.isEmpty else { continue }
        let startMin = shelfParseHM(slot.start)

        let targetSemesters: Set<Semester>
        if let dates = slot.dates, !dates.isEmpty {
            var found = Set<Semester>()
            for raw in dates {
                if let d = shelfParseDate(raw, calendar: calendar) {
                    found.insert(Semester(containing: d, calendar: calendar))
                }
            }
            targetSemesters = found
        } else {
            targetSemesters = [fallbackSemester]
        }

        for sem in targetSemesters {
            var termMap = scheduledByTerm[sem] ?? [:]
            if var existing = termMap[key] {
                existing.weekdays.insert(slot.weekday)
                if (slot.weekday, startMin) < (existing.earliestWeekday, existing.earliestStart) {
                    existing.earliestWeekday = slot.weekday
                    existing.earliestStart = startMin
                }
                termMap[key] = existing
            } else {
                termMap[key] = ScheduledCourseMeta(
                    key: key,
                    title: slot.title,
                    weekdays: [slot.weekday],
                    earliestWeekday: slot.weekday,
                    earliestStart: startMin,
                    firstIndex: index
                )
            }
            scheduledByTerm[sem] = termMap
        }
    }

    var courseLessonsByTerm: [Semester: [String: [ClassSession]]] = [:]
    var tempByTerm: [Semester: [ClassSession]] = [:]

    for session in sessions where session.ended {
        let sem = Semester(containing: session.startedAt, calendar: calendar)
        let key = courseKey(session.title)
        if key.isEmpty || isTemp(session.title) {
            tempByTerm[sem, default: []].append(session)
        } else {
            courseLessonsByTerm[sem, default: [:]][key, default: []].append(session)
        }
    }

    let sortNewestFirst: (ClassSession, ClassSession) -> Bool = {
        if $0.startedAt != $1.startedAt {
            return $0.startedAt > $1.startedAt
        }
        return $0.id < $1.id
    }

    var allSemesters = Set<Semester>()
    allSemesters.formUnion(scheduledByTerm.keys)
    allSemesters.formUnion(courseLessonsByTerm.keys)
    allSemesters.formUnion(tempByTerm.keys)

    let terms: [ShelfTerm] = allSemesters.sorted(by: >).compactMap { sem in
        let metaMap = scheduledByTerm[sem] ?? [:]
        let lessonsMap = courseLessonsByTerm[sem] ?? [:]
        let tempList = (tempByTerm[sem] ?? []).sorted(by: sortNewestFirst)

        let scheduledCourses: [ShelfCourse] = metaMap.values.sorted { a, b in
            if (a.earliestWeekday, a.earliestStart) != (b.earliestWeekday, b.earliestStart) {
                return (a.earliestWeekday, a.earliestStart) < (b.earliestWeekday, b.earliestStart)
            }
            return a.firstIndex < b.firstIndex
        }.map { meta in
            let lessons = (lessonsMap[meta.key] ?? []).sorted(by: sortNewestFirst)
            return ShelfCourse(
                key: meta.key,
                title: meta.title,
                weekdays: meta.weekdays.sorted(),
                lessons: lessons
            )
        }

        let unscheduledCourses: [ShelfCourse] = lessonsMap.compactMap { (key, rawLessons) -> ShelfCourse? in
            guard metaMap[key] == nil else { return nil }
            let lessons = rawLessons.sorted(by: sortNewestFirst)
            guard let latest = lessons.first else { return nil }
            return ShelfCourse(
                key: key,
                title: latest.title,
                weekdays: [],
                lessons: lessons
            )
        }.sorted { a, b in
            let ta = a.lessons.first?.startedAt ?? .distantPast
            let tb = b.lessons.first?.startedAt ?? .distantPast
            if ta != tb { return ta > tb }
            return a.key < b.key
        }

        let allCourses = scheduledCourses + unscheduledCourses
        guard !allCourses.isEmpty || !tempList.isEmpty else { return nil }
        return ShelfTerm(semester: sem, courses: allCourses, temp: tempList)
    }

    let nowSemester = Semester(containing: now, calendar: calendar)
    let current = terms.first(where: { $0.semester <= nowSemester })?.semester ?? nowSemester
    return Shelf(terms: terms, current: current)
}

/// 书架最前面先放哪本：最近录过的那门；都没录过放第一门；空的返回 nil
public func frontCourseKey(_ courses: [ShelfCourse]) -> String? {
    guard !courses.isEmpty else { return nil }
    var bestKey: String?
    var bestDate: Date?
    for course in courses {
        guard let latest = course.lessons.map(\.startedAt).max() else { continue }
        if bestDate == nil || latest > bestDate! {
            bestDate = latest
            bestKey = course.key
        }
    }
    return bestKey ?? courses.first?.key
}

// MARK: - 小字、日期和排序

public func weekdayLine(_ weekdays: [Int]) -> String {
    let names = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
    let unique = Set(weekdays.filter { (0...6).contains($0) }).sorted()
    return unique.map { names[$0] }.joined(separator: " · ")
}

public func recordedCountText(_ n: Int) -> String {
    n <= 0 ? "未录" : "\(n) 节"
}

/// 同一门课同一天录了两次以上，这几行都补开始时间
public func lessonDateText(_ s: ClassSession, among: [ClassSession], calendar: Calendar = .current) -> String {
    let c = calendar.dateComponents([.month, .day, .weekday, .hour, .minute], from: s.startedAt)
    let wdNames = ["", "周日", "周一", "周二", "周三", "周四", "周五", "周六"]
    let wd = (1...7).contains(c.weekday ?? 0) ? wdNames[c.weekday!] : ""
    let base = "\(c.month ?? 1) 月 \(c.day ?? 1) 日 \(wd)"
    let sameDayCount = among.filter { calendar.isDate($0.startedAt, inSameDayAs: s.startedAt) }.count
    if sameDayCount >= 2 {
        let hm = String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
        return "\(base) \(hm)"
    }
    return base
}

public enum LessonUpload: Equatable { case none, unfinished, uploading }

/// “1 小时 32 分”“25 分钟”“不到 1 分钟”
public func durationLong(_ seconds: Int) -> String {
    let mins = max(0, seconds) / 60
    if mins <= 0 {
        return "不到 1 分钟"
    }
    if mins < 60 {
        return "\(mins) 分钟"
    }
    let h = mins / 60
    let r = mins % 60
    return r == 0 ? "\(h) 小时" : "\(h) 小时 \(r) 分"
}

/// “12 月 18 日 周五 · 1 小时 32 分”
public func lessonLine(dateText: String, seconds: Int) -> String {
    "\(dateText) · \(durationLong(seconds))"
}

public enum LessonOrder: String, CaseIterable {
    case newest
    case oldest
    case longest
}

/// 时长一样长时新的在前
public func sortLessons(
    _ lessons: [ClassSession],
    by: LessonOrder,
    seconds: (ClassSession) -> Int
) -> [ClassSession] {
    switch by {
    case .newest:
        return lessons.sorted { a, b in
            if a.startedAt != b.startedAt { return a.startedAt > b.startedAt }
            return a.id < b.id
        }
    case .oldest:
        return lessons.sorted { a, b in
            if a.startedAt != b.startedAt { return a.startedAt < b.startedAt }
            return a.id < b.id
        }
    case .longest:
        let secMap = Dictionary(uniqueKeysWithValues: lessons.map { ($0.id, seconds($0)) })
        return lessons.sorted { a, b in
            let sa = secMap[a.id] ?? 0
            let sb = secMap[b.id] ?? 0
            if sa != sb { return sa > sb }
            if a.startedAt != b.startedAt { return a.startedAt > b.startedAt }
            return a.id < b.id
        }
    }
}
