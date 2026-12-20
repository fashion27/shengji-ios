import XCTest
@testable import SJCore

final class DayCardsTests: XCTestCase {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return c
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    private func isTempSample(_ title: String) -> Bool {
        title.hasPrefix("临时 · ") && title.contains("月") && title.contains("日")
    }

    private func sampleSlots() -> [ScheduleSlot] {
        [
            ScheduleSlot(weekday: 4, start: "08:00", end: "09:35", title: "普通物理学"),
            ScheduleSlot(weekday: 4, start: "14:00", end: "15:35", title: "高等数学"),
            ScheduleSlot(weekday: 4, start: "16:00", end: "17:35", title: "世界通史"),
        ]
    }

    private func makeSession(
        id: String,
        title: String,
        start: Date,
        end: Date,
        ended: Bool = true,
        plannedStart: Date? = nil
    ) -> ClassSession {
        ClassSession(
            id: id,
            title: title,
            startedAt: start,
            parts: [SessionPart(idx: 0, startedAt: start, endedAt: ended ? end : nil, file: "p.m4a", bytes: 1024)],
            ended: ended,
            plannedStart: plannedStart
        )
    }

    func testFridayTodayAndPastDayWithEffectiveFrom() {
        let slots = sampleSlots()
        let t1020 = date(2026, 12, 18, 10, 20)
        let phys = makeSession(
            id: "p1",
            title: "普通物理学",
            start: date(2026, 12, 18, 8, 1),
            end: date(2026, 12, 18, 9, 33),
            plannedStart: date(2026, 12, 18, 8, 0)
        )
        let todayCards = dayCards(
            day: date(2026, 12, 18, 0, 0),
            slots: slots,
            effectiveFrom: date(2026, 12, 1, 0, 0),
            sessions: [phys],
            recording: nil,
            now: t1020,
            isTemp: isTempSample,
            calendar: cal
        )
        XCTAssertEqual(todayCards.map(\.kind), [.recorded, .upcoming, .upcoming])
        XCTAssertEqual(todayCards[0].start, date(2026, 12, 18, 8, 1))
        XCTAssertEqual(todayCards[0].end, date(2026, 12, 18, 9, 33))
        XCTAssertEqual(dayDots(todayCards, day: date(2026, 12, 18, 0, 0), now: t1020, calendar: cal), ["普通物理学", "高等数学", "世界通史"])

        // 2026-12-11 全天
        let fri11 = date(2026, 12, 11, 0, 0)
        let m1 = makeSession(id: "m1", title: "高等数学", start: date(2026, 12, 11, 14, 2), end: date(2026, 12, 11, 14, 40), plannedStart: date(2026, 12, 11, 14, 0))
        let m2 = makeSession(id: "m2", title: "高等数学", start: date(2026, 12, 11, 14, 50), end: date(2026, 12, 11, 15, 33), plannedStart: date(2026, 12, 11, 14, 0))
        let tmp = makeSession(id: "t1", title: "临时 · 12 月 11 日 18:20", start: date(2026, 12, 11, 18, 20), end: date(2026, 12, 11, 19, 50))

        let withMissed = dayCards(
            day: fri11,
            slots: slots,
            effectiveFrom: date(2026, 12, 1, 0, 0),
            sessions: [m1, m2, tmp],
            recording: nil,
            now: t1020,
            isTemp: isTempSample,
            calendar: cal
        )
        XCTAssertEqual(withMissed.map(\.kind), [.missed, .recorded, .missed, .recorded])
        XCTAssertEqual(withMissed[1].sessionIDs, ["m1", "m2"])
        XCTAssertEqual(withMissed[1].start, date(2026, 12, 11, 14, 2))
        XCTAssertEqual(withMissed[1].end, date(2026, 12, 11, 15, 33))
        XCTAssertEqual(dayDots(withMissed, day: fri11, now: t1020, calendar: cal), ["高等数学", "临时 · 12 月 11 日 18:20"])

        let withoutMissed = dayCards(
            day: fri11,
            slots: slots,
            effectiveFrom: date(2026, 12, 15, 0, 0),
            sessions: [m1, m2, tmp],
            recording: nil,
            now: t1020,
            isTemp: isTempSample,
            calendar: cal
        )
        XCTAssertEqual(withoutMissed.map(\.kind), [.recorded, .recorded])
    }

    func testLegacyMatchingMismatchTwoSlotsMidnightAndDedupRecording() {
        let slots = sampleSlots()
        let fri = date(2026, 12, 18, 0, 0)
        let now = date(2026, 12, 19, 10, 0)

        // 旧录音 13:40 → 配 14:00；12:50 → 不配
        let matchLegacy = makeSession(id: "l1", title: "高等数学", start: date(2026, 12, 18, 13, 40), end: date(2026, 12, 18, 15, 0))
        let missLegacy = makeSession(id: "l2", title: "高等数学", start: date(2026, 12, 18, 12, 50), end: date(2026, 12, 18, 13, 10))
        let cLegacy = dayCards(day: fri, slots: slots, effectiveFrom: date(2026, 12, 1, 0, 0), sessions: [matchLegacy], recording: nil, now: now, isTemp: isTempSample, calendar: cal)
        XCTAssertEqual(cLegacy.first(where: { $0.title == "高等数学" })?.kind, .recorded)

        let cUnmatch = dayCards(day: fri, slots: slots, effectiveFrom: date(2026, 12, 1, 0, 0), sessions: [missLegacy], recording: nil, now: now, isTemp: isTempSample, calendar: cal)
        XCTAssertEqual(cUnmatch.filter { $0.title == "高等数学" }.map(\.kind), [.recorded, .missed])

        // plannedStart 对应课表已换掉：自己一张
        let changed = makeSession(id: "c1", title: "高等数学", start: date(2026, 12, 18, 14, 0), end: date(2026, 12, 18, 15, 0), plannedStart: date(2026, 12, 18, 10, 0))
        let cChanged = dayCards(day: fri, slots: slots, effectiveFrom: date(2026, 12, 1, 0, 0), sessions: [changed], recording: nil, now: now, isTemp: isTempSample, calendar: cal)
        XCTAssertTrue(cChanged.contains { $0.id == "s|c1" && $0.kind == .recorded })

        // 同一门课 08:00 和 16:00 两节各录一次 → 两张
        let twoSlots = [
            ScheduleSlot(weekday: 4, start: "08:00", end: "09:35", title: "高等数学"),
            ScheduleSlot(weekday: 4, start: "16:00", end: "17:35", title: "高等数学"),
        ]
        let s1 = makeSession(id: "a1", title: "高等数学", start: date(2026, 12, 18, 8, 5), end: date(2026, 12, 18, 9, 30), plannedStart: date(2026, 12, 18, 8, 0))
        let s2 = makeSession(id: "a2", title: "高等数学", start: date(2026, 12, 18, 16, 5), end: date(2026, 12, 18, 17, 30), plannedStart: date(2026, 12, 18, 16, 0))
        let cTwo = dayCards(day: fri, slots: twoSlots, effectiveFrom: nil, sessions: [s1, s2], recording: nil, now: now, isTemp: isTempSample, calendar: cal)
        XCTAssertEqual(cTwo.count, 2)

        // 跨零点：截到 24:00，次日没有
        let overnight = makeSession(id: "o1", title: "世界通史", start: date(2026, 12, 18, 23, 30), end: date(2026, 12, 19, 0, 40))
        let cDay1 = dayCards(day: fri, slots: [], effectiveFrom: nil, sessions: [overnight], recording: nil, now: now, isTemp: isTempSample, calendar: cal)
        XCTAssertEqual(cDay1.count, 1)
        XCTAssertEqual(cDay1[0].end, date(2026, 12, 19, 0, 0))
        let cDay2 = dayCards(day: date(2026, 12, 19, 0, 0), slots: [], effectiveFrom: nil, sessions: [overnight], recording: nil, now: now, isTemp: isTempSample, calendar: cal)
        XCTAssertTrue(cDay2.isEmpty)

        // 正在录的和历史里同 ID：只有一张 recording
        let recEnded = makeSession(id: "dup", title: "线性代数", start: date(2026, 12, 18, 14, 0), end: date(2026, 12, 18, 14, 30), ended: true)
        let recLive = makeSession(id: "dup", title: "线性代数", start: date(2026, 12, 18, 14, 0), end: date(2026, 12, 18, 14, 45), ended: false)
        let cDup = dayCards(day: fri, slots: [], effectiveFrom: nil, sessions: [recEnded], recording: recLive, now: date(2026, 12, 18, 14, 45), isTemp: isTempSample, calendar: cal)
        XCTAssertEqual(cDup.count, 1)
        XCTAssertEqual(cDup[0].kind, .recording)
    }

    func testLayoutDayAndLessonCount() {
        let day = date(2026, 12, 18, 0, 0)
        // 08:00–09:35 → top 0，高 79.17
        let c1 = DayCard(id: "1", kind: .recorded, title: "高等数学", start: date(2026, 12, 18, 8, 0), end: date(2026, 12, 18, 9, 35), sessionIDs: ["1"])
        let l1 = layoutDay([c1], day: day, calendar: cal)
        XCTAssertEqual(l1.firstHour, 8)
        XCTAssertEqual(l1.lastHour, 20)
        XCTAssertEqual(l1.cards[0].top, 0, accuracy: 0.01)
        XCTAssertEqual(l1.cards[0].height, 79.17, accuracy: 0.01)
        XCTAssertEqual(l1.cards[0].columns, 1)

        // 20 分钟短录音高 56
        let shortCard = DayCard(id: "s", kind: .recorded, title: "线性代数", start: date(2026, 12, 18, 10, 0), end: date(2026, 12, 18, 10, 20), sessionIDs: ["s"])
        XCTAssertEqual(layoutDay([shortCard], day: day, calendar: cal).cards[0].height, 56, accuracy: 0.01)

        // 两门同时 → 两列
        let a = DayCard(id: "a", kind: .recorded, title: "高等数学", start: date(2026, 12, 18, 14, 0), end: date(2026, 12, 18, 15, 35), sessionIDs: ["a"])
        let b = DayCard(id: "b", kind: .recorded, title: "大学英语", start: date(2026, 12, 18, 14, 0), end: date(2026, 12, 18, 15, 35), sessionIDs: ["b"])
        let l2 = layoutDay([a, b], day: day, calendar: cal)
        XCTAssertEqual(l2.cards.map(\.columns), [2, 2])
        XCTAssertEqual(l2.cards.map(\.column), [0, 1])

        // 三门同时 → 第一列 1 张，第二列一格 more 2 张
        let c = DayCard(id: "c", kind: .recorded, title: "世界通史", start: date(2026, 12, 18, 14, 0), end: date(2026, 12, 18, 15, 35), sessionIDs: ["c"])
        let l3 = layoutDay([a, b, c], day: day, calendar: cal)
        XCTAssertEqual(l3.cards.count, 2)
        XCTAssertEqual(l3.cards[0].column, 0)
        XCTAssertEqual(l3.cards[1].column, 1)
        XCTAssertEqual(l3.cards[1].more.count, 2)

        // 物理录到 09:42、下一节 09:40 开始 → 不并排，物理截到下一节的 top
        let p = DayCard(id: "p", kind: .recorded, title: "普通物理学", start: date(2026, 12, 18, 8, 0), end: date(2026, 12, 18, 9, 42), sessionIDs: ["p"])
        let n = DayCard(id: "n", kind: .upcoming, title: "高等数学", start: date(2026, 12, 18, 9, 40), end: date(2026, 12, 18, 11, 15), sessionIDs: [])
        let lTrim = layoutDay([p, n], day: day, calendar: cal)
        XCTAssertEqual(lTrim.cards.map(\.columns), [1, 1])
        XCTAssertEqual(lTrim.cards[0].top + lTrim.cards[0].height, lTrim.cards[1].top, accuracy: 0.01)

        // 06:30 有课 → firstHour 6
        let early = DayCard(id: "e", kind: .upcoming, title: "大学英语", start: date(2026, 12, 18, 6, 30), end: date(2026, 12, 18, 8, 0), sessionIDs: [])
        XCTAssertEqual(layoutDay([early], day: day, calendar: cal).firstHour, 6)

        // lessonCount：数学分两次录 + 另一天一次 = 2
        let mathSlots = [ScheduleSlot(weekday: 4, start: "14:00", end: "15:35", title: "高等数学")]
        let mA = makeSession(id: "m1", title: "高等数学", start: date(2026, 12, 11, 14, 2), end: date(2026, 12, 11, 14, 40), plannedStart: date(2026, 12, 11, 14, 0))
        let mB = makeSession(id: "m2", title: "高等数学", start: date(2026, 12, 11, 14, 50), end: date(2026, 12, 11, 15, 33), plannedStart: date(2026, 12, 11, 14, 0))
        let mC = makeSession(id: "m3", title: "高等数学", start: date(2026, 12, 18, 14, 2), end: date(2026, 12, 18, 15, 30), plannedStart: date(2026, 12, 18, 14, 0))
        XCTAssertEqual(lessonCount(courseKey: courseKey("高等数学"), sessions: [mA, mB, mC], slots: mathSlots, calendar: cal), 2)
    }
}
