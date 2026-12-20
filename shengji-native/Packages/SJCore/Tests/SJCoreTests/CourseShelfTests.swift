import XCTest
@testable import SJCore

final class CourseShelfTests: XCTestCase {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return c
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 9, _ min: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    private func isTempSample(_ title: String) -> Bool {
        title.hasPrefix("临时 · ") && title.contains("月") && title.contains("日")
    }

    func testSemesterBoundariesAndTitles() {
        let s1 = Semester(containing: date(2026, 8, 1), calendar: cal)
        XCTAssertEqual(s1, Semester(year: 2026, term: .autumn))
        let s2 = Semester(containing: date(2027, 1, 31), calendar: cal)
        XCTAssertEqual(s2, Semester(year: 2026, term: .autumn))
        let s3 = Semester(containing: date(2027, 2, 1), calendar: cal)
        XCTAssertEqual(s3, Semester(year: 2027, term: .spring))
        let s4 = Semester(containing: date(2027, 7, 31), calendar: cal)
        XCTAssertEqual(s4, Semester(year: 2027, term: .spring))

        XCTAssertTrue(Semester(year: 2026, term: .spring) < Semester(year: 2026, term: .autumn))
        XCTAssertTrue(Semester(year: 2026, term: .autumn) < Semester(year: 2027, term: .spring))

        XCTAssertEqual(semesterTitle(Semester(year: 2026, term: .autumn), enrollYear: 2024), "大三上")
        XCTAssertEqual(semesterTitle(Semester(year: 2026, term: .spring), enrollYear: 2024), "大二下")
        XCTAssertEqual(semesterTitle(Semester(year: 2025, term: .autumn), enrollYear: 2024), "大二上")
        XCTAssertEqual(semesterTitle(Semester(year: 2024, term: .autumn), enrollYear: 2024), "大一上")
        XCTAssertEqual(semesterTitle(Semester(year: 2024, term: .spring), enrollYear: 2024), "2024 春")
        XCTAssertEqual(semesterTitle(Semester(year: 2030, term: .autumn), enrollYear: 2024), "2030 秋")
        XCTAssertEqual(semesterTitle(Semester(year: 2026, term: .autumn), enrollYear: nil), "2026 秋")
    }

    func testBuildShelfSingleAutumnWithCrossYearDatesAndS2Bracket() {
        let now = date(2026, 12, 18, 10, 0)
        let slots = [
            ScheduleSlot(weekday: 1, start: "08:00", end: "09:35", title: "高等数学（24级1班）", dates: ["2026-09-08", "2027-01-05"]),
            ScheduleSlot(weekday: 0, start: "10:00", end: "11:35", title: "大学英语", dates: ["2026-09-07", "2027-01-04"]),
        ]
        let sessions = [
            ClassSession(id: "m1", title: "高等数学", startedAt: date(2026, 12, 15, 8, 5), ended: true),
            ClassSession(id: "t1", title: "临时 · 12 月 18 日 18:20", startedAt: date(2026, 12, 18, 18, 20), ended: true),
            ClassSession(id: "live", title: "高等数学", startedAt: date(2026, 12, 19, 8, 0), ended: false),
        ]

        let shelf = buildShelf(slots: slots, effectiveFrom: nil, sessions: sessions, now: now, isTemp: isTempSample, calendar: cal)
        XCTAssertEqual(shelf.terms.count, 1)
        XCTAssertEqual(shelf.current, Semester(year: 2026, term: .autumn))
        let term = shelf.terms[0]
        XCTAssertEqual(term.courses.map(\.title), ["大学英语", "高等数学（24级1班）"])
        XCTAssertEqual(term.courses[1].lessons.map(\.id), ["m1"])
        XCTAssertEqual(term.temp.map(\.id), ["t1"])
        XCTAssertEqual(frontCourseKey(term.courses), courseKey("高等数学（24级1班）"))

        // 总录音数等于已结束录音数
        let total = shelf.terms.flatMap { $0.courses.flatMap(\.lessons) + $0.temp }.count
        XCTAssertEqual(total, 2)
    }

    func testCrossSemesterSplitAndCurrentFallback() {
        let sessions = [
            ClassSession(id: "sp1", title: "高等数学", startedAt: date(2026, 3, 10, 8, 0), ended: true),
            ClassSession(id: "sp2", title: "高等数学", startedAt: date(2026, 4, 10, 8, 0), ended: true),
            ClassSession(id: "au1", title: "高等数学", startedAt: date(2026, 9, 10, 8, 0), ended: true),
            ClassSession(id: "au2", title: "高等数学", startedAt: date(2026, 10, 10, 8, 0), ended: true),
            ClassSession(id: "au3", title: "高等数学", startedAt: date(2026, 11, 10, 8, 0), ended: true),
        ]
        let shelf = buildShelf(slots: [], effectiveFrom: nil, sessions: sessions, now: date(2026, 12, 18), isTemp: isTempSample, calendar: cal)
        XCTAssertEqual(shelf.terms.map(\.semester), [Semester(year: 2026, term: .autumn), Semester(year: 2026, term: .spring)])
        XCTAssertEqual(shelf.terms[0].courses[0].lessons.count, 3)
        XCTAssertEqual(shelf.terms[1].courses[0].lessons.count, 2)

        // 2027-02-10 没有新课表、没录过：current 退回 2026 秋
        let febShelf = buildShelf(slots: [], effectiveFrom: nil, sessions: sessions, now: date(2027, 2, 10), isTemp: isTempSample, calendar: cal)
        XCTAssertEqual(febShelf.current, Semester(year: 2026, term: .autumn))
    }

    func testNoDatesUsesEffectiveFromAndEmptyShelf() {
        let slots = [
            ScheduleSlot(weekday: 1, start: "08:00", end: "09:35", title: "高等数学", dates: nil),
        ]
        let s2027 = ClassSession(id: "m27", title: "高等数学", startedAt: date(2027, 3, 5, 8, 0), ended: true)
        let shelf = buildShelf(
            slots: slots,
            effectiveFrom: date(2026, 9, 1),
            sessions: [s2027],
            now: date(2027, 3, 5, 10, 0),
            isTemp: isTempSample,
            calendar: cal
        )
        XCTAssertEqual(shelf.terms.map(\.semester), [Semester(year: 2027, term: .spring), Semester(year: 2026, term: .autumn)])
        XCTAssertEqual(shelf.terms[0].courses.map(\.title), ["高等数学"])
        XCTAssertEqual(shelf.terms[0].courses[0].weekdays, [])
        XCTAssertEqual(shelf.terms[0].courses[0].lessons.map(\.id), ["m27"])
        XCTAssertEqual(shelf.terms[1].courses[0].weekdays, [1])
        XCTAssertEqual(shelf.terms[1].courses[0].lessons.count, 0)

        // 全空
        let empty = buildShelf(slots: [], effectiveFrom: nil, sessions: [], now: date(2026, 12, 18), isTemp: isTempSample, calendar: cal)
        XCTAssertTrue(empty.terms.isEmpty)
        XCTAssertEqual(empty.current, Semester(year: 2026, term: .autumn))
    }

    func testLabelsAndSorting() {
        XCTAssertEqual(weekdayLine([2, 4]), "周三 · 周五")
        XCTAssertEqual(weekdayLine([]), "")
        XCTAssertEqual(recordedCountText(0), "未录")
        XCTAssertEqual(recordedCountText(12), "12 节")

        let morning = ClassSession(id: "d1", title: "高等数学", startedAt: date(2026, 12, 18, 8, 0), ended: true)
        let afternoon = ClassSession(id: "d2", title: "高等数学", startedAt: date(2026, 12, 18, 14, 0), ended: true)
        let otherDay = ClassSession(id: "d3", title: "高等数学", startedAt: date(2026, 12, 17, 10, 0), ended: true)
        let list = [morning, afternoon, otherDay]
        XCTAssertEqual(lessonDateText(morning, among: list, calendar: cal), "12 月 18 日 周五 08:00")
        XCTAssertEqual(lessonDateText(afternoon, among: list, calendar: cal), "12 月 18 日 周五 14:00")
        XCTAssertEqual(lessonDateText(otherDay, among: list, calendar: cal), "12 月 17 日 周四")

        XCTAssertEqual(durationLong(92 * 60), "1 小时 32 分")
        XCTAssertEqual(durationLong(25 * 60), "25 分钟")
        XCTAssertEqual(durationLong(45), "不到 1 分钟")
        XCTAssertEqual(durationLong(60 * 60), "1 小时")
        XCTAssertEqual(lessonLine(dateText: "12 月 18 日 周五", seconds: 92 * 60), "12 月 18 日 周五 · 1 小时 32 分")

        let secs: [String: Int] = ["d1": 1800, "d2": 1800, "d3": 600]
        let byDur: (ClassSession) -> Int = { secs[$0.id] ?? 0 }
        XCTAssertEqual(sortLessons(list, by: .newest, seconds: byDur).map(\.id), ["d2", "d1", "d3"])
        XCTAssertEqual(sortLessons(list, by: .oldest, seconds: byDur).map(\.id), ["d3", "d1", "d2"])
        XCTAssertEqual(sortLessons(list, by: .longest, seconds: byDur).map(\.id), ["d2", "d1", "d3"])
    }
}
