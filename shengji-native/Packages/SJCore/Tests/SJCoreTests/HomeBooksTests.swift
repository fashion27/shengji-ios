import XCTest
@testable import SJCore

final class HomeBooksTests: XCTestCase {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return c
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int, _ sec: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min, second: sec))!
    }

    /// 课表：周一 大学英语 08:00–09:35；周二、周四 线性代数 10:00–11:35；
    /// 周三、周五 高等数学 14:00–15:35；周五 普通物理学 08:00–09:35、世界通史 16:00–17:35
    private func sampleSlots() -> [ScheduleSlot] {
        [
            ScheduleSlot(weekday: 0, start: "08:00", end: "09:35", title: "大学英语"),
            ScheduleSlot(weekday: 1, start: "10:00", end: "11:35", title: "线性代数"),
            ScheduleSlot(weekday: 2, start: "14:00", end: "15:35", title: "高等数学"),
            ScheduleSlot(weekday: 3, start: "10:00", end: "11:35", title: "线性代数"),
            ScheduleSlot(weekday: 4, start: "08:00", end: "09:35", title: "普通物理学"),
            ScheduleSlot(weekday: 4, start: "14:00", end: "15:35", title: "高等数学"),
            ScheduleSlot(weekday: 4, start: "16:00", end: "17:35", title: "世界通史"),
        ]
    }

    func testFridayTodayStatesAndTexts() {
        let slots = sampleSlots()
        let t1405 = date(2026, 12, 18, 14, 5)
        let today = slotsToday(slots, now: t1405, calendar: cal)
        let ring = homeRing(slots: slots, sessions: [], recording: nil, hold: nil, now: t1405, calendar: cal)
        XCTAssertEqual(ring.mode, .today)
        XCTAssertEqual(ring.books.map(\.title), ["普通物理学", "高等数学", "世界通史", "临时笔记"])
        XCTAssertEqual(landingBookID(ring, now: t1405), ring.books[1].id)

        let mathState = homeBookState(ring.books[1], ring: ring, sessions: [], today: today, recordingID: nil, now: t1405)
        XCTAssertEqual(mathState, .ongoing(minutes: 5, recorded: false))
        let mathText = homeBookText(ring.books[1], state: mathState, now: t1405, calendar: cal)
        XCTAssertEqual(mathText, HomeBookText(time: "14:00 – 15:35", title: "高等数学", note: "已开课 5 分钟", noteIsWarning: true, button: .record))

        // 0 分钟 note 为空；已录过 note “已录一段”
        let zeroText = homeBookText(ring.books[1], state: .ongoing(minutes: 0, recorded: false), now: t1405, calendar: cal)
        XCTAssertEqual(zeroText.note, "")
        XCTAssertFalse(zeroText.noteIsWarning)
        let recText = homeBookText(ring.books[1], state: .ongoing(minutes: 10, recorded: true), now: t1405, calendar: cal)
        XCTAssertEqual(recText.note, "已录一段")
        XCTAssertFalse(recText.noteIsWarning)

        // 10:20：落在高等数学，note 空，record；物理已结束，已录 / 未录，button none
        let t1020 = date(2026, 12, 18, 10, 20)
        XCTAssertEqual(landingBookID(ring, now: t1020), ring.books[1].id)
        let upState = homeBookState(ring.books[1], ring: ring, sessions: [], today: today, recordingID: nil, now: t1020)
        XCTAssertEqual(upState, .upcoming)
        XCTAssertEqual(homeBookText(ring.books[1], state: upState, now: t1020, calendar: cal),
                       HomeBookText(time: "14:00 – 15:35", title: "高等数学", note: "", noteIsWarning: false, button: .record))

        let physUnrec = homeBookState(ring.books[0], ring: ring, sessions: [], today: today, recordingID: nil, now: t1020)
        XCTAssertEqual(physUnrec, .ended(recorded: false))
        XCTAssertEqual(homeBookText(ring.books[0], state: physUnrec, now: t1020, calendar: cal),
                       HomeBookText(time: "08:00 – 09:35", title: "普通物理学", note: "未录", noteIsWarning: false, button: .none))

        let physDone = [ClassSession(id: "p1", title: "普通物理学", startedAt: date(2026, 12, 18, 8, 2), ended: true)]
        let physRec = homeBookState(ring.books[0], ring: ring, sessions: physDone, today: today, recordingID: nil, now: t1020)
        XCTAssertEqual(physRec, .ended(recorded: true))
        XCTAssertEqual(homeBookText(ring.books[0], state: physRec, now: t1020, calendar: cal),
                       HomeBookText(time: "08:00 – 09:35", title: "普通物理学", note: "已录", noteIsWarning: false, button: .none))

        XCTAssertEqual(homeDateLine(slots: slots, now: t1405, calendar: cal), "12 月 18 日 周五 · 今天 3 节")
    }

    func testPreviewModeAndDateLines() {
        let slots = sampleSlots()

        // 2026-12-18（周五）18:20 → preview
        let t1820 = date(2026, 12, 18, 18, 20)
        let ring = homeRing(slots: slots, sessions: [], recording: nil, hold: nil, now: t1820, calendar: cal)
        XCTAssertEqual(ring.mode, .preview)
        XCTAssertEqual(ring.books.map(\.title), ["大学英语", "临时笔记", "线性代数", "高等数学", "普通物理学"])
        XCTAssertEqual(ring.books.map(\.kind), [.preview, .temp, .preview, .preview, .preview])
        XCTAssertEqual(landingBookID(ring, now: t1820), ring.books[0].id)

        let monText = homeBookText(ring.books[0], state: .preview, now: t1820, calendar: cal)
        XCTAssertEqual(monText, HomeBookText(time: "下节 · 周一 08:00 – 09:35", title: "大学英语", note: "", noteIsWarning: false, button: .none))
        XCTAssertEqual(homeDateLine(slots: slots, now: t1820, calendar: cal), "12 月 18 日 周五 · 今天上完了")

        // 超过 7 天：显示“下节 · M 月 D 日 HH:mm – HH:mm”
        let farSlot = [ScheduleSlot(weekday: 4, start: "08:00", end: "09:35", title: "高等数学", dates: ["2027-01-08"])]
        let farRing = homeRing(slots: farSlot, sessions: [], recording: nil, hold: nil, now: t1820, calendar: cal)
        let farText = homeBookText(farRing.books[0], state: .preview, now: t1820, calendar: cal)
        XCTAssertEqual(farText.time, "下节 · 1 月 8 日 08:00 – 09:35")

        // 2026-12-17（周四）18:20 → 明天 08:00 – 09:35
        let thu1820 = date(2026, 12, 17, 18, 20)
        let thuRing = homeRing(slots: slots, sessions: [], recording: nil, hold: nil, now: thu1820, calendar: cal)
        XCTAssertEqual(thuRing.mode, .preview)
        XCTAssertEqual(thuRing.books[0].title, "普通物理学")
        XCTAssertEqual(homeBookText(thuRing.books[0], state: .preview, now: thu1820, calendar: cal).time, "明天 08:00 – 09:35")

        // 2026-12-19（周六）：今天没课
        let sat1000 = date(2026, 12, 19, 10, 0)
        XCTAssertEqual(homeDateLine(slots: slots, now: sat1000, calendar: cal), "12 月 19 日 周六 · 今天没课")
    }

    func testHoldAfterEndingLesson() {
        let slots = sampleSlots()
        let today = slotsToday(slots, now: date(2026, 12, 18, 17, 45), calendar: cal)
        let worldBookID = "\(courseKey("世界通史"))|\(Int64((date(2026, 12, 18, 16, 0).timeIntervalSince1970 * 1000).rounded()))"
        let worldDone = ClassSession(id: "w1", title: "世界通史", startedAt: date(2026, 12, 18, 16, 5), ended: true)
        let hold = HomeHold(bookID: worldBookID, until: date(2026, 12, 18, 17, 50))

        // 17:45 还是 today，落在世界通史，note “已录”，button none
        let t1745 = date(2026, 12, 18, 17, 45)
        let ring1745 = homeRing(slots: slots, sessions: [worldDone], recording: nil, hold: hold, now: t1745, calendar: cal)
        XCTAssertEqual(ring1745.mode, .today)
        let resolved = resolveHomeBook(ring1745, recordingID: nil, hold: hold, pick: nil, now: t1745)
        XCTAssertEqual(resolved, worldBookID)
        let book = ring1745.books.first(where: { $0.id == worldBookID })!
        let st = homeBookState(book, ring: ring1745, sessions: [worldDone], today: today, recordingID: nil, now: t1745)
        XCTAssertEqual(st, .ended(recorded: true))
        XCTAssertEqual(homeBookText(book, state: st, now: t1745, calendar: cal),
                       HomeBookText(time: "16:00 – 17:35", title: "世界通史", note: "已录", noteIsWarning: false, button: .none))

        // 17:51 变 preview
        let t1751 = date(2026, 12, 18, 17, 51)
        let ring1751 = homeRing(slots: slots, sessions: [worldDone], recording: nil, hold: hold, now: t1751, calendar: cal)
        XCTAssertEqual(ring1751.mode, .preview)
    }

    func testNoScheduleAndPastDatesOnly() {
        let now = date(2026, 12, 18, 10, 0)
        // 无课表、一节没录过
        let emptyRing = homeRing(slots: [], sessions: [], recording: nil, hold: nil, now: now, calendar: cal)
        XCTAssertEqual(emptyRing.mode, .noSchedule)
        XCTAssertEqual(emptyRing.books.count, 1)
        XCTAssertEqual(emptyRing.books[0].id, "temp")
        let emptyState = homeBookState(emptyRing.books[0], ring: emptyRing, sessions: [], today: [], recordingID: nil, now: now)
        XCTAssertEqual(emptyState, .noSchedule)
        XCTAssertEqual(homeBookText(emptyRing.books[0], state: emptyState, now: now, calendar: cal),
                       HomeBookText(time: "", title: "还没有课表", note: "", noteIsWarning: false, button: .importSchedule))
        XCTAssertEqual(homeDateLine(slots: [], now: now, calendar: cal), "12 月 18 日 周五")

        // 无课表、录过 5 门课 → temp + 4 本（按最近一次从新到旧）
        let sessions = [
            ClassSession(id: "s1", title: "高等数学", startedAt: date(2026, 12, 18, 9, 0), ended: true),
            ClassSession(id: "s2", title: "线性代数", startedAt: date(2026, 12, 17, 9, 0), ended: true),
            ClassSession(id: "s3", title: "大学英语", startedAt: date(2026, 12, 16, 9, 0), ended: true),
            ClassSession(id: "s4", title: "普通物理学", startedAt: date(2026, 12, 15, 9, 0), ended: true),
            ClassSession(id: "s5", title: "世界通史", startedAt: date(2026, 12, 14, 9, 0), ended: true),
            ClassSession(id: "t1", title: "临时 · 12 月 18 日 08:00", startedAt: date(2026, 12, 18, 8, 0), ended: true),
        ]
        let fiveRing = homeRing(slots: [], sessions: sessions, recording: nil, hold: nil, now: now, calendar: cal)
        XCTAssertEqual(fiveRing.mode, .noSchedule)
        XCTAssertEqual(fiveRing.books.count, 5)
        XCTAssertEqual(fiveRing.books.map(\.title), ["临时笔记", "高等数学", "线性代数", "大学英语", "普通物理学"])
        XCTAssertEqual(fiveRing.books[1].id, "done|\(courseKey("高等数学"))")
        XCTAssertEqual(homeBookText(fiveRing.books[1], state: .recorded, now: now, calendar: cal).button, .record)
        let tempWithHistory = homeBookState(fiveRing.books[0], ring: fiveRing, sessions: sessions, today: [], recordingID: nil, now: now)
        XCTAssertEqual(tempWithHistory, .noSchedule)
        XCTAssertEqual(homeBookText(fiveRing.books[0], state: tempWithHistory, now: now, calendar: cal).button, .importSchedule)
        XCTAssertEqual(homeBookText(fiveRing.books[0], state: tempWithHistory, now: now, calendar: cal).title, "还没有课表")

        // 30 天内没课（dates 全是过去）→ preview，只有 temp，按钮 record
        let oldSlots = [ScheduleSlot(weekday: 4, start: "08:00", end: "09:35", title: "高等数学", dates: ["2025-01-03"])]
        let oldRing = homeRing(slots: oldSlots, sessions: [], recording: nil, hold: nil, now: now, calendar: cal)
        XCTAssertEqual(oldRing.mode, .preview)
        XCTAssertEqual(oldRing.books.count, 1)
        XCTAssertEqual(oldRing.books[0].id, "temp")
        let oldState = homeBookState(oldRing.books[0], ring: oldRing, sessions: [], today: [], recordingID: nil, now: now)
        XCTAssertEqual(oldState, .temp)
        XCTAssertEqual(homeBookText(oldRing.books[0], state: oldState, now: now, calendar: cal).button, .record)
    }

    /// S5：正在录的四种情况
    func testRecordingBookIDFourCases() {
        let slots = sampleSlots()
        let now = date(2026, 12, 18, 14, 5)
        let today = slotsToday(slots, now: now, calendar: cal)

        // ① 录的是课表里那节 → recordingBookID 是那本，本数不变
        let recMath = ClassSession(id: "r1", title: "高等数学", startedAt: now, ended: false)
        let ring1 = homeRing(slots: slots, sessions: [], recording: recMath, hold: nil, now: now, calendar: cal)
        XCTAssertEqual(ring1.mode, .today)
        XCTAssertEqual(ring1.books.count, 4)
        XCTAssertEqual(recordingBookID(ring1.books, recording: recMath, today: today), ring1.books[1].id)

        // ② 课名是临时课名 → "temp"，本数不变
        let recTemp = ClassSession(id: "r2", title: tempLessonTitle(at: now, calendar: cal), startedAt: now, ended: false)
        let ring2 = homeRing(slots: slots, sessions: [], recording: recTemp, hold: nil, now: now, calendar: cal)
        XCTAssertEqual(ring2.mode, .today)
        XCTAssertEqual(ring2.books.count, 4)
        XCTAssertEqual(recordingBookID(ring2.books, recording: recTemp, today: today), "temp")

        // ③ 课表外的“线性代数” → 最前面多一本 rec|录音ID，最后一本仍是临时笔记
        let recOutside = ClassSession(id: "r3", title: "线性代数", startedAt: now, ended: false)
        let ring3 = homeRing(slots: slots, sessions: [], recording: recOutside, hold: nil, now: now, calendar: cal)
        XCTAssertEqual(ring3.mode, .today)
        XCTAssertEqual(ring3.books.count, 5)
        XCTAssertEqual(ring3.books[0].id, "rec|r3")
        XCTAssertEqual(ring3.books[0].kind, .recordingOnly)
        XCTAssertEqual(ring3.books.last?.id, "temp")
        XCTAssertEqual(recordingBookID(ring3.books, recording: recOutside, today: today), "rec|r3")

        // ④ ended == true → nil
        let ended = ClassSession(id: "r4", title: "高等数学", startedAt: now, ended: true)
        XCTAssertNil(recordingBookID(ring1.books, recording: ended, today: today))
    }

    func testResolveHomeBookPriorityWithoutThreeHourExpiry() {
        let slots = sampleSlots()
        let t1000 = date(2026, 12, 18, 10, 0)
        let ring = homeRing(slots: slots, sessions: [], recording: nil, hold: nil, now: t1000, calendar: cal)
        let pick = HomePick(id: ring.books[2].id, at: t1000)

        // 即使过了 4 小时，pick 不在纯函数里自己过期
        XCTAssertEqual(resolveHomeBook(ring, recordingID: nil, hold: nil, pick: pick, now: date(2026, 12, 18, 14, 0)), ring.books[2].id)
        // W2：pick 压过 hold（下课 10 分钟内仍可换书）
        let hold = HomeHold(bookID: ring.books[0].id, until: date(2026, 12, 18, 14, 10))
        XCTAssertEqual(resolveHomeBook(ring, recordingID: nil, hold: hold, pick: pick, now: date(2026, 12, 18, 14, 0)), ring.books[2].id)
        // 没选时 hold 生效（前提是今天没有另一本正在上）
        XCTAssertEqual(resolveHomeBook(ring, recordingID: nil, hold: hold, pick: nil, now: date(2026, 12, 18, 13, 55)), ring.books[0].id)
        // 正在录压过 hold 和 pick
        XCTAssertEqual(resolveHomeBook(ring, recordingID: ring.books[1].id, hold: hold, pick: pick, now: date(2026, 12, 18, 14, 0)), ring.books[1].id)
        // 选的书不在列表里回到默认
        let missing = HomePick(id: "missing|0", at: t1000)
        XCTAssertEqual(resolveHomeBook(ring, recordingID: nil, hold: nil, pick: missing, now: t1000), ring.books[1].id)
    }

    func testW2HoldVsPickAndNextLessonStarted() {
        let slots = sampleSlots()
        // 17:40 下课世界通史，hold 到 17:50
        let t1745 = date(2026, 12, 18, 17, 45)
        let worldID = "\(courseKey("世界通史"))|\(Int64((date(2026, 12, 18, 16, 0).timeIntervalSince1970 * 1000).rounded()))"
        let worldHold = HomeHold(bookID: worldID, until: date(2026, 12, 18, 17, 50))
        let eveningRing = homeRing(slots: slots, sessions: [], recording: nil, hold: worldHold, now: t1745, calendar: cal)
        // 没选 → 停在刚录的那本
        XCTAssertEqual(resolveHomeBook(eveningRing, recordingID: nil, hold: worldHold, pick: nil, now: t1745), worldID)
        // 选了另一本 → 选的那本
        let mathPick = HomePick(id: eveningRing.books[1].id, at: t1745)
        XCTAssertEqual(resolveHomeBook(eveningRing, recordingID: nil, hold: worldHold, pick: mathPick, now: t1745), eveningRing.books[1].id)

        // 09:35 下课、10:00 有下一节，录到 10:02 才停 → 落在下一节，按钮 record
        let morningSlots = [
            ScheduleSlot(weekday: 4, start: "08:00", end: "09:35", title: "普通物理学"),
            ScheduleSlot(weekday: 4, start: "10:00", end: "11:35", title: "高等数学"),
        ]
        let t1002 = date(2026, 12, 18, 10, 2)
        let physID = "\(courseKey("普通物理学"))|\(Int64((date(2026, 12, 18, 8, 0).timeIntervalSince1970 * 1000).rounded()))"
        let physHold = HomeHold(bookID: physID, until: date(2026, 12, 18, 10, 12))
        let mRing = homeRing(slots: morningSlots, sessions: [], recording: nil, hold: physHold, now: t1002, calendar: cal)
        let resolvedID = resolveHomeBook(mRing, recordingID: nil, hold: physHold, pick: nil, now: t1002)
        XCTAssertEqual(resolvedID, mRing.books[1].id)
        let mToday = slotsToday(morningSlots, now: t1002, calendar: cal)
        let mState = homeBookState(mRing.books[1], ring: mRing, sessions: [], today: mToday, recordingID: nil, now: t1002)
        XCTAssertEqual(homeBookText(mRing.books[1], state: mState, now: t1002, calendar: cal).button, .record)
    }

    func testRecordTargetPreviewNeverUsesCourseTitle() {
        let slots = sampleSlots()
        let t1820 = date(2026, 12, 18, 18, 20)
        let previewRing = homeRing(slots: slots, sessions: [], recording: nil, hold: nil, now: t1820, calendar: cal)
        let previewTarget = recordTarget(for: previewRing.books[0], now: t1820)
        XCTAssertTrue(isTempLessonTitle(previewTarget.title))
        XCTAssertNotEqual(previewTarget.title, "大学英语")
        XCTAssertNil(previewTarget.plannedStart)
        XCTAssertNil(previewTarget.plannedEnd)

        let t1405 = date(2026, 12, 18, 14, 5)
        let todayRing = homeRing(slots: slots, sessions: [], recording: nil, hold: nil, now: t1405, calendar: cal)
        let lessonTarget = recordTarget(for: todayRing.books[1], now: t1405)
        XCTAssertEqual(lessonTarget, RecordTarget(
            title: "高等数学",
            plannedStart: date(2026, 12, 18, 14, 0),
            plannedEnd: date(2026, 12, 18, 15, 35)
        ))

        let recordedBook = HomeBook(id: "done|\(courseKey("线性代数"))", kind: .recorded, title: "线性代数", block: nil)
        XCTAssertEqual(recordTarget(for: recordedBook, now: t1405), RecordTarget(title: "线性代数", plannedStart: nil, plannedEnd: nil))
    }

    func testBackfillEarlyLegacyAndBackToBack() {
        let today = [
            CourseOccurrence(summary: "普通物理学", start: date(2026, 12, 18, 8, 0), end: date(2026, 12, 18, 9, 35)),
            CourseOccurrence(summary: "高等数学", start: date(2026, 12, 18, 14, 0), end: date(2026, 12, 18, 15, 35)),
            CourseOccurrence(summary: "世界通史", start: date(2026, 12, 18, 16, 0), end: date(2026, 12, 18, 17, 35)),
        ]
        let books = homeBooks(today: today, recording: nil)

        let backfillStart = date(2026, 12, 18, 18, 20)
        let planned1400 = date(2026, 12, 18, 14, 0)
        XCTAssertEqual(lessonBlock(title: "高等数学", startedAt: backfillStart, plannedStart: planned1400, today: today)?.start, planned1400)
        XCTAssertNil(autoEndBlock(title: "高等数学", startedAt: backfillStart, plannedStart: planned1400, today: today))
        let bfSession = ClassSession(id: "bf", title: "高等数学", startedAt: backfillStart, ended: true, plannedStart: planned1400)
        XCTAssertTrue(isRecorded(books[1], sessions: [bfSession], today: today))

        let legacyStart = date(2026, 12, 18, 14, 5)
        let legacyAuto = autoEndBlock(title: "高等数学", startedAt: legacyStart, plannedStart: nil, today: today)
        XCTAssertEqual(legacyAuto?.end, date(2026, 12, 18, 15, 35))
        XCTAssertEqual(legacyAuto?.merged, false)

        let b2b = [
            CourseOccurrence(summary: "高等数学", start: date(2026, 12, 18, 8, 0), end: date(2026, 12, 18, 9, 35)),
            CourseOccurrence(summary: "高等数学", start: date(2026, 12, 18, 9, 55), end: date(2026, 12, 18, 11, 30)),
            CourseOccurrence(summary: "高等数学", start: date(2026, 12, 18, 16, 0), end: date(2026, 12, 18, 17, 35)),
        ]
        let b2bBooks = homeBooks(today: b2b, recording: nil)
        XCTAssertEqual(b2bBooks.count, 3)
        XCTAssertEqual(b2bBooks[0].block?.end, date(2026, 12, 18, 11, 30))
        let m1 = ClassSession(id: "m1", title: "高等数学", startedAt: date(2026, 12, 18, 8, 5), ended: true)
        XCTAssertTrue(isRecorded(b2bBooks[0], sessions: [m1], today: b2b))
        XCTAssertFalse(isRecorded(b2bBooks[1], sessions: [m1], today: b2b))
    }

    func testTempLessonTitleHelper() {
        let t = date(2026, 12, 18, 18, 20)
        let title = tempLessonTitle(at: t, calendar: cal)
        XCTAssertEqual(title, "临时 · 12 月 18 日 18:20")
        XCTAssertTrue(isTempLessonTitle(title))
        XCTAssertFalse(isTempLessonTitle("临时补课"))
        XCTAssertFalse(isTempLessonTitle("临时 · 讲座"))
    }

    func testEffectiveAutoEndBlockLockedSurvivesScheduleChanges() {
        let started = date(2026, 12, 18, 14, 5)
        let pStart = date(2026, 12, 18, 14, 0)
        let pEnd = date(2026, 12, 18, 15, 35)

        // 1. 新课表把这门课改早（13:00–14:30）：仍按锁定的 15:35 下课
        let movedEarlier = [
            CourseOccurrence(summary: "高等数学", start: date(2026, 12, 18, 13, 0), end: date(2026, 12, 18, 14, 30))
        ]
        let r1 = effectiveAutoEndBlock(
            title: "高等数学",
            startedAt: started,
            plannedStart: pStart,
            plannedEnd: pEnd,
            noPlannedEnd: false,
            today: movedEarlier
        )
        XCTAssertEqual(r1?.end, pEnd)
        XCTAssertEqual(r1?.merged, false)

        // 2. 新课表删掉这门课：仍按锁定的 15:35 下课
        let r2 = effectiveAutoEndBlock(
            title: "高等数学",
            startedAt: started,
            plannedStart: pStart,
            plannedEnd: pEnd,
            noPlannedEnd: false,
            today: []
        )
        XCTAssertEqual(r2?.end, pEnd)
        XCTAssertEqual(r2?.merged, false)

        // 3. 新课表连堂结束时间与 plannedEnd 一致时保留 merged = true
        let mergedToday = [
            CourseOccurrence(summary: "高等数学", start: date(2026, 12, 18, 14, 0), end: date(2026, 12, 18, 14, 45)),
            CourseOccurrence(summary: "高等数学", start: date(2026, 12, 18, 14, 50), end: date(2026, 12, 18, 15, 35)),
        ]
        let r3 = effectiveAutoEndBlock(
            title: "高等数学",
            startedAt: started,
            plannedStart: pStart,
            plannedEnd: pEnd,
            noPlannedEnd: false,
            today: mergedToday
        )
        XCTAssertEqual(r3?.end, pEnd)
        XCTAssertEqual(r3?.merged, true)

        // 4. plannedStart 晚于 startedAt + 30 分或 plannedEnd <= startedAt 返回 nil
        XCTAssertNil(effectiveAutoEndBlock(
            title: "高等数学",
            startedAt: date(2026, 12, 18, 13, 0),
            plannedStart: pStart,
            plannedEnd: pEnd,
            noPlannedEnd: false,
            today: mergedToday
        ))
        XCTAssertNil(effectiveAutoEndBlock(
            title: "高等数学",
            startedAt: date(2026, 12, 18, 15, 35),
            plannedStart: pStart,
            plannedEnd: pEnd,
            noPlannedEnd: false,
            today: mergedToday
        ))
    }

    func testEffectiveAutoEndBlockUnscheduledSessionIgnoresImportedSchedule() throws {
        let started = date(2026, 12, 18, 14, 5)
        let imported = [
            CourseOccurrence(summary: "高等数学", start: date(2026, 12, 18, 14, 0), end: date(2026, 12, 18, 14, 30))
        ]
        // A02：noPlannedEnd 存盘再读回仍在，即使今天课表里有同名课也返回 nil
        let original = ClassSession(
            id: "unsched-1",
            title: "高等数学",
            startedAt: started,
            noPlannedEnd: true
        )
        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(ClassSession.self, from: encoded)
        XCTAssertEqual(decoded.noPlannedEnd, true)
        XCTAssertNil(effectiveAutoEndBlock(
            title: decoded.title,
            startedAt: decoded.startedAt,
            plannedStart: decoded.plannedStart,
            plannedEnd: decoded.plannedEnd,
            noPlannedEnd: decoded.noPlannedEnd == true,
            today: imported
        ))
        // A02：没有 noPlannedEnd 字段的旧 JSON 能正常解码，行为不变
        let legacyJSON = #"{"id":"legacy-1","title":"高等数学","startedAt":\#(started.timeIntervalSinceReferenceDate),"parts":[],"marks":[],"pauses":[],"ended":false}"#
        let legacy = try JSONDecoder().decode(ClassSession.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(legacy.noPlannedEnd)
        let restored = effectiveAutoEndBlock(
            title: legacy.title,
            startedAt: legacy.startedAt,
            plannedStart: legacy.plannedStart,
            plannedEnd: legacy.plannedEnd,
            noPlannedEnd: legacy.noPlannedEnd == true,
            today: imported
        )
        XCTAssertEqual(restored?.end, date(2026, 12, 18, 14, 30))
        XCTAssertEqual(restored?.merged, false)
    }

    func testShouldClearHomePick() {
        let left = date(2026, 12, 18, 14, 0)
        let before = HomePick(id: "a", at: left.addingTimeInterval(-10))
        let exact = HomePick(id: "b", at: left)
        let after = HomePick(id: "c", at: left.addingTimeInterval(5))

        // 离开 121 秒：离开前选的（含恰在离开时选的）清掉，离开后选的留下
        let t121 = left.addingTimeInterval(121)
        XCTAssertTrue(shouldClearHomePick(before, leftHomeAt: left, now: t121))
        XCTAssertTrue(shouldClearHomePick(exact, leftHomeAt: left, now: t121))
        XCTAssertFalse(shouldClearHomePick(after, leftHomeAt: left, now: t121))

        // 离开 119 秒：都留下
        let t119 = left.addingTimeInterval(119)
        XCTAssertFalse(shouldClearHomePick(before, leftHomeAt: left, now: t119))
        XCTAssertFalse(shouldClearHomePick(exact, leftHomeAt: left, now: t119))
        XCTAssertFalse(shouldClearHomePick(after, leftHomeAt: left, now: t119))

        // 没有 pick 或没有 leftHomeAt：不清
        XCTAssertFalse(shouldClearHomePick(nil, leftHomeAt: left, now: t121))
        XCTAssertFalse(shouldClearHomePick(before, leftHomeAt: nil, now: t121))
    }

    func testC01MidnightCapRecordTargetDoesNotAutoEnd() {
        let start = date(2026, 12, 18, 23, 30)
        let cappedEnd = date(2026, 12, 18, 23, 59)
        let occ = CourseOccurrence(summary: "夜课讨论", start: start, end: cappedEnd)
        let book = HomeBook(id: "night|1", kind: .lesson, title: "夜课讨论", block: occ)

        let target = recordTarget(for: book, now: start, calendar: cal)
        XCTAssertEqual(target.title, "夜课讨论")
        XCTAssertEqual(target.plannedStart, start)
        XCTAssertNil(target.plannedEnd)

        // 配合 A02（noPlannedEnd = true），即使课表里有 23:30–23:59 也不自动下课
        XCTAssertNil(effectiveAutoEndBlock(
            title: target.title,
            startedAt: start,
            plannedStart: target.plannedStart,
            plannedEnd: target.plannedEnd,
            noPlannedEnd: target.plannedEnd == nil,
            today: [occ]
        ))

        // 课表显示仍保持 23:30 – 23:59
        let ring = HomeRing(mode: .today, books: [book])
        let state = homeBookState(book, ring: ring, sessions: [], today: [occ], recordingID: nil, now: start)
        XCTAssertEqual(homeBookText(book, state: state, now: start, calendar: cal).time, "23:30 – 23:59")
    }
}
