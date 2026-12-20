import XCTest
@testable import SJCore

final class IcsImportTests: XCTestCase {
    private var cst: TimeZone { TimeZone(secondsFromGMT: 8 * 3600)! }
    private var utc: TimeZone { TimeZone(secondsFromGMT: 0)! }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12, _ min: Int = 0, tz: TimeZone? = nil) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = tz ?? cst
        return c.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    private func makeIcs(_ events: [[String]], crlf: Bool = true, finalNewline: Bool = true) -> String {
        var lines = [
            "BEGIN:VCALENDAR",
            "VERSION:2.0",
            "BEGIN:VTIMEZONE",
            "TZID:Etc/GMT-8",
            "BEGIN:STANDARD",
            "DTSTART:19700101T000000",
            "TZOFFSETFROM:+0800",
            "TZOFFSETTO:+0800",
            "END:STANDARD",
            "END:VTIMEZONE",
        ]
        for ev in events {
            lines.append("BEGIN:VEVENT")
            lines.append(contentsOf: ev)
            lines.append("END:VEVENT")
        }
        lines.append("END:VCALENDAR")
        let sep = crlf ? "\r\n" : "\n"
        return lines.joined(separator: sep) + (finalNewline ? sep : "")
    }

    func testVTimezoneAndAllDayIgnored() throws {
        let text = makeIcs([
            ["UID:1", "DTSTART;TZID=Etc/GMT-8:20260907T080000", "DTEND;TZID=Etc/GMT-8:20260907T094000", "SUMMARY:高等数学"],
            ["UID:2", "DTSTART;VALUE=DATE:20261001", "DTEND;VALUE=DATE:20261008", "SUMMARY:节假日休假"],
            ["UID:3", "DTSTART:20261002", "SUMMARY:没写 VALUE 的全天"],
        ])
        let courses = try importIcs(text, now: date(2026, 9, 1), timeZone: cst).get()
        XCTAssertEqual(courses.map(\.title), ["高等数学"])
        XCTAssertEqual(courses[0].slots.count, 1)
        XCTAssertEqual(courses[0].slots[0].weekday, 0)
        XCTAssertEqual(courses[0].slots[0].start, "08:00")
        XCTAssertEqual(courses[0].slots[0].end, "09:40")
        XCTAssertEqual(courses[0].slots[0].dates, ["2026-09-07"])
    }

    func testLineEndingsFoldingEscapes() throws {
        let ev = [
            "UID:1",
            "DTSTART;TZID=Etc/GMT-8:20260907T080000",
            "DURATION:PT1H35M",
            "SUMMARY:高等数学\\, 极限\\; 导数\\\\基础\\n",
            " （双周）",
            "X-APPLE-TRAVEL-ADVISORY-BEHAVIOR:AUTOMATIC",
            "X-APPLE-STRUCTURED-LOCATION;VALUE=URI;X-TITLE=\"教室 A:301\":geo:0,0",
        ]
        for crlf in [true, false] {
            for fin in [true, false] {
                let text = makeIcs([ev], crlf: crlf, finalNewline: fin).replacingOccurrences(of: "BEGIN:VEVENT", with: "\nBEGIN:VEVENT")
                let courses = try importIcs(text, now: date(2026, 9, 1), timeZone: cst).get()
                XCTAssertEqual(courses.map(\.title), ["高等数学, 极限; 导数\\基础 （双周）"])
                XCTAssertEqual(courses[0].slots[0].end, "09:35")
            }
        }
    }

    func testWeeklyInterval1WithUntilUTCAndTzid() throws {
        let text = makeIcs([
            ["UID:1", "DTSTART;TZID=Etc/GMT-8:20260907T080000", "DTEND;TZID=Etc/GMT-8:20260907T094000",
             "RRULE:FREQ=WEEKLY;UNTIL=20261221T155959Z", "SUMMARY:高等数学"],
        ])
        let courses = try importIcs(text, now: date(2026, 12, 18), timeZone: cst).get()
        let dates = courses[0].slots[0].dates ?? []
        XCTAssertEqual(dates.count, 16)
        XCTAssertEqual(dates.first, "2026-09-07")
        XCTAssertEqual(dates.last, "2026-12-21")

        // UNTIL 带 Z 与不带 Z 的差异
        let text2 = makeIcs([
            ["UID:1", "DTSTART;TZID=Etc/GMT-8:20260907T080000", "RRULE:FREQ=WEEKLY;UNTIL=20260914T000000Z", "SUMMARY:线性代数"],
            ["UID:2", "DTSTART;TZID=Etc/GMT-8:20260907T080000", "RRULE:FREQ=WEEKLY;UNTIL=20260914T000000", "SUMMARY:大学英语"],
        ])
        let c2 = try importIcs(text2, now: date(2026, 9, 1), timeZone: cst).get()
        let lin = c2.first(where: { $0.title == "线性代数" })!
        let eng = c2.first(where: { $0.title == "大学英语" })!
        XCTAssertEqual(lin.slots[0].dates, ["2026-09-07", "2026-09-14"])
        XCTAssertEqual(eng.slots[0].dates, ["2026-09-07"])
    }

    func testWeeklyInterval2BydayCountExdate() throws {
        let text = makeIcs([
            ["UID:1", "DTSTART:20260908T020000Z", "DURATION:PT95M", "RRULE:FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,TH;COUNT=6",
             "EXDATE:20260924T020000Z", "SUMMARY:线性代数"],
        ])
        let courses = try importIcs(text, now: date(2026, 9, 1), timeZone: cst).get()
        let allDates = courses[0].slots.flatMap { $0.dates ?? [] }.sorted()
        XCTAssertEqual(allDates, ["2026-09-08", "2026-09-10", "2026-09-22", "2026-10-06", "2026-10-08"])

        // slotsToday 在没有课的单周返回空
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = cst
        XCTAssertTrue(slotsToday(courses[0].slots, now: date(2026, 9, 15, 9, 0), calendar: cal).isEmpty)
        XCTAssertEqual(slotsToday(courses[0].slots, now: date(2026, 9, 22, 9, 0), calendar: cal).count, 1)
    }

    func testBydayAbsentDefaultDurationAndOrdinal() throws {
        let t1 = makeIcs([
            ["UID:1", "DTSTART;TZID=Etc/GMT-8:20260909T140000", "RRULE:FREQ=WEEKLY;COUNT=3", "SUMMARY:普通物理学"],
        ])
        let c1 = try importIcs(t1, now: date(2026, 9, 1), timeZone: cst).get()
        XCTAssertEqual(c1[0].slots[0].dates, ["2026-09-09", "2026-09-16", "2026-09-23"])
        XCTAssertEqual(c1[0].slots[0].end, "14:45") // 默认 45 分钟

        let t2 = makeIcs([
            ["UID:1", "DTSTART;TZID=Etc/GMT-8:20260907T100000", "RRULE:FREQ=WEEKLY;BYDAY=WE,1FR;COUNT=3", "SUMMARY:世界通史"],
        ])
        let c2 = try importIcs(t2, now: date(2026, 9, 1), timeZone: cst).get()
        let dates = c2[0].slots.flatMap { $0.dates ?? [] }.sorted()
        XCTAssertEqual(dates, ["2026-09-09", "2026-09-11", "2026-09-16"])
    }

    func testExdateCancelledAndRecurrenceId() throws {
        let text = makeIcs([
            ["UID:u1", "DTSTART;TZID=Etc/GMT-8:20260907T080000", "RRULE:FREQ=WEEKLY;COUNT=5",
             "EXDATE;TZID=Etc/GMT-8:20260914T080000,20260921T080000", "SUMMARY:高等数学"],
            // 9-28 调到 10-03 周六 10:00
            ["UID:u1", "RECURRENCE-ID;TZID=Etc/GMT-8:20260928T080000", "DTSTART;TZID=Etc/GMT-8:20261003T100000", "SUMMARY:高等数学"],
            // 10-05 停课（STATUS:CANCELLED）
            ["UID:u1", "RECURRENCE-ID;TZID=Etc/GMT-8:20261005T080000", "DTSTART;TZID=Etc/GMT-8:20261005T080000", "STATUS:CANCELLED", "SUMMARY:高等数学"],
        ])
        let courses = try importIcs(text, now: date(2026, 9, 1), timeZone: cst).get()
        XCTAssertEqual(courses.count, 1)
        XCTAssertEqual(courses[0].slots.count, 2)
        XCTAssertEqual(courses[0].slots[0].dates, ["2026-09-07"])
        XCTAssertEqual(courses[0].slots[1].weekday, 5) // 周六
        XCTAssertEqual(courses[0].slots[1].start, "10:00")
        XCTAssertEqual(courses[0].slots[1].dates, ["2026-10-03"])
        XCTAssertTrue(courses[0].times.contains("10 月 3 日 10:00–10:45"))

        // W3：STATUS:CANCELLED + RECURRENCE-ID 不写 SUMMARY，仍要去掉那一次
        let textNoSummary = makeIcs([
            ["UID:u2", "DTSTART;TZID=Etc/GMT-8:20260907T080000", "RRULE:FREQ=WEEKLY;COUNT=3", "SUMMARY:线性代数"],
            ["UID:u2", "RECURRENCE-ID;TZID=Etc/GMT-8:20260914T080000", "DTSTART;TZID=Etc/GMT-8:20260914T080000", "STATUS:CANCELLED"],
        ])
        let cNoSum = try importIcs(textNoSummary, now: date(2026, 9, 1), timeZone: cst).get()
        XCTAssertEqual(cNoSum.count, 1)
        XCTAssertEqual(cNoSum[0].slots[0].dates, ["2026-09-07", "2026-09-21"])
    }

    func testTimezonesRdateMidnightAndDedupe() throws {
        // UTC 20261207T160000Z 在东八区是 12 月 8 日周二 00:00
        let tUTC = makeIcs([
            ["UID:1", "DTSTART:20261207T160000Z", "DURATION:PT60M", "SUMMARY:大学英语"],
        ])
        let cUTC = try importIcs(tUTC, now: date(2026, 12, 1), timeZone: cst).get()
        XCTAssertEqual(cUTC[0].slots[0].weekday, 1) // 周二
        XCTAssertEqual(cUTC[0].slots[0].start, "00:00")
        XCTAssertEqual(cUTC[0].slots[0].dates, ["2026-12-08"])

        // China Standard Time 14:00
        let tCST = makeIcs([
            ["UID:1", "DTSTART;TZID=China Standard Time:20261208T140000", "DURATION:PT90M", "SUMMARY:高等数学"],
        ])
        let cInCST = try importIcs(tCST, now: date(2026, 12, 1), timeZone: cst).get()
        XCTAssertEqual(cInCST[0].slots[0].start, "14:00")
        let cInUTC = try importIcs(tCST, now: date(2026, 12, 1, tz: utc), timeZone: utc).get()
        XCTAssertEqual(cInUTC[0].slots[0].start, "06:00")

        // 浮动与未知 TZID 用手机本地时间
        let tFloat = makeIcs([
            ["UID:1", "DTSTART:20261207T080000", "SUMMARY:高等数学"],
            ["UID:2", "DTSTART;TZID=Unknown Custom Zone:20261207T080000", "SUMMARY:高等数学 "],
        ])
        let cFloat = try importIcs(tFloat, now: date(2026, 12, 1), timeZone: cst).get()
        XCTAssertEqual(cFloat.count, 1)
        XCTAssertEqual(cFloat[0].slots[0].start, "08:00")

        // RDATE 加一次，重复的不加
        let tRdate = makeIcs([
            ["UID:1", "DTSTART;TZID=Etc/GMT-8:20261207T080000", "DURATION:PT60M",
             "RDATE;TZID=Etc/GMT-8:20261207T080000,20261214T080000", "SUMMARY:线性代数"],
        ])
        let cRdate = try importIcs(tRdate, now: date(2026, 12, 1), timeZone: cst).get()
        XCTAssertEqual(cRdate[0].slots[0].dates, ["2026-12-07", "2026-12-14"])

        // 23:00–00:30 截到 23:59
        let tMid = makeIcs([
            ["UID:1", "DTSTART;TZID=Etc/GMT-8:20261207T230000", "DURATION:PT90M", "SUMMARY:世界通史"],
        ])
        let cMid = try importIcs(tMid, now: date(2026, 12, 1), timeZone: cst).get()
        XCTAssertEqual(cMid[0].slots[0].start, "23:00")
        XCTAssertEqual(cMid[0].slots[0].end, "23:59")
    }

    func testErrorsAndIntegrationWithHomeRingAndBuildShelf() throws {
        XCTAssertEqual(importIcs("hello world", now: date(2026, 12, 18), timeZone: cst), .failure(.notCalendar))
        let allDayOnly = makeIcs([["UID:1", "DTSTART;VALUE=DATE:20261220", "SUMMARY:放假"]])
        XCTAssertEqual(importIcs(allDayOnly, now: date(2026, 12, 18), timeZone: cst), .failure(.noClasses))
        let lastYear = makeIcs([["UID:1", "DTSTART;TZID=Etc/GMT-8:20250907T080000", "SUMMARY:高等数学"]])
        XCTAssertEqual(importIcs(lastYear, now: date(2026, 12, 18), timeZone: cst), .failure(.allPast))

        let valid = makeIcs([
            ["UID:1", "DTSTART;TZID=Etc/GMT-8:20261218T080000", "DURATION:PT95M", "RRULE:FREQ=WEEKLY;COUNT=2", "SUMMARY:高等数学"],
            ["UID:2", "DTSTART;TZID=Etc/GMT-8:20261218T140000", "DURATION:PT95M", "SUMMARY:线性代数"],
        ])
        let courses = try importIcs(valid, now: date(2026, 12, 18, 9, 0), timeZone: cst).get()
        let slots = courses.flatMap(\.slots)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = cst
        let now = date(2026, 12, 18, 9, 0)
        XCTAssertEqual(slotsToday(slots, now: now, calendar: cal).count, 2)
        XCTAssertEqual(homeRing(slots: slots, sessions: [], recording: nil, hold: nil, now: now, calendar: cal).mode, .today)
        XCTAssertEqual(buildShelf(slots: slots, effectiveFrom: now, sessions: [], now: now, isTemp: isTempLessonTitle, calendar: cal).terms.count, 1)
    }

    func testA01MalformedIntervalAndCountDoNotCrash() throws {
        let now = date(2026, 9, 1)

        // INTERVAL=9223372036854775807：夹到 5200，不溢出，只出首次那一节
        let hugeInterval = makeIcs([
            ["UID:1", "DTSTART;TZID=Etc/GMT-8:20260907T080000", "DURATION:PT60M",
             "RRULE:FREQ=WEEKLY;INTERVAL=9223372036854775807;COUNT=5", "SUMMARY:高等数学"],
        ])
        let cHugeInt = try importIcs(hugeInterval, now: now, timeZone: cst).get()
        XCTAssertEqual(cHugeInt.count, 1)
        XCTAssertEqual(cHugeInt[0].slots[0].dates, ["2026-09-07"])

        // INTERVAL=0：夹到 1
        let zeroInterval = makeIcs([
            ["UID:1", "DTSTART;TZID=Etc/GMT-8:20260907T080000", "DURATION:PT60M",
             "RRULE:FREQ=WEEKLY;INTERVAL=0;COUNT=2", "SUMMARY:线性代数"],
        ])
        let cZeroInt = try importIcs(zeroInterval, now: now, timeZone: cst).get()
        XCTAssertEqual(cZeroInt[0].slots[0].dates, ["2026-09-07", "2026-09-14"])

        // COUNT=-1：当作没写
        let negCount = makeIcs([
            ["UID:1", "DTSTART;TZID=Etc/GMT-8:20260907T080000", "DURATION:PT60M",
             "RRULE:FREQ=WEEKLY;COUNT=-1;UNTIL=20260921T155959Z", "SUMMARY:大学英语"],
        ])
        let cNegCount = try importIcs(negCount, now: now, timeZone: cst).get()
        XCTAssertEqual(cNegCount[0].slots[0].dates, ["2026-09-07", "2026-09-14", "2026-09-21"])

        // COUNT=9223372036854775807：不崩，按窗口截断
        let hugeCount = makeIcs([
            ["UID:1", "DTSTART;TZID=Etc/GMT-8:20260907T080000", "DURATION:PT60M",
             "RRULE:FREQ=WEEKLY;COUNT=9223372036854775807", "SUMMARY:普通物理学"],
        ])
        let cHugeCount = try importIcs(hugeCount, now: now, timeZone: cst).get()
        XCTAssertFalse((cHugeCount[0].slots[0].dates ?? []).isEmpty)
    }

    func testB01CancelledWithoutDtstartRdateSingleAndRoomOnlyMove() throws {
        let now = date(2026, 9, 1)

        // 1. 取消事件有 UID 和 RECURRENCE-ID、没有 DTSTART，也要去掉那一次
        let cancelNoDtstart = makeIcs([
            ["UID:b1", "DTSTART;TZID=Etc/GMT-8:20260907T080000", "DURATION:PT60M",
             "RRULE:FREQ=WEEKLY;COUNT=3", "SUMMARY:高等数学"],
            ["UID:b1", "RECURRENCE-ID;TZID=Etc/GMT-8:20260914T080000", "STATUS:CANCELLED"],
        ])
        let c1 = try importIcs(cancelNoDtstart, now: now, timeZone: cst).get()
        XCTAssertEqual(c1[0].slots[0].dates, ["2026-09-07", "2026-09-21"])

        // 2. RDATE 加的日期、不重复的普通事件，也要查 EXDATE 和取消表
        let rdateAndSingleExcluded = makeIcs([
            ["UID:b2", "DTSTART;TZID=Etc/GMT-8:20260907T080000", "DURATION:PT60M",
             "RDATE;TZID=Etc/GMT-8:20260914T080000,20260921T080000",
             "EXDATE;TZID=Etc/GMT-8:20260914T080000", "SUMMARY:线性代数"],
            ["UID:b2", "RECURRENCE-ID;TZID=Etc/GMT-8:20260921T080000", "STATUS:CANCELLED"],
            ["UID:b3", "DTSTART;TZID=Etc/GMT-8:20260908T100000", "DURATION:PT60M",
             "EXDATE;TZID=Etc/GMT-8:20260908T100000", "SUMMARY:大学英语"],
            ["UID:b4", "DTSTART;TZID=Etc/GMT-8:20260909T140000", "DURATION:PT60M",
             "SUMMARY:普通物理学"],
            ["UID:b4", "RECURRENCE-ID;TZID=Etc/GMT-8:20260909T140000", "STATUS:CANCELLED"],
        ])
        let c2 = try importIcs(rdateAndSingleExcluded, now: now, timeZone: cst).get()
        XCTAssertEqual(c2.map(\.title), ["线性代数"])
        XCTAssertEqual(c2[0].slots[0].dates, ["2026-09-07"])

        // 3. 只换教室、时间没变的调课事件（recurId != nil）不能被取消表误删
        let roomMove = makeIcs([
            ["UID:b5", "DTSTART;TZID=Etc/GMT-8:20260907T080000", "DURATION:PT60M",
             "RRULE:FREQ=WEEKLY;COUNT=3", "LOCATION:教1-101", "SUMMARY:世界通史"],
            ["UID:b5", "RECURRENCE-ID;TZID=Etc/GMT-8:20260914T080000",
             "DTSTART;TZID=Etc/GMT-8:20260914T080000", "DURATION:PT60M",
             "LOCATION:教2-302", "SUMMARY:世界通史"],
        ])
        let c3 = try importIcs(roomMove, now: now, timeZone: cst).get()
        XCTAssertEqual(c3.count, 1)
        XCTAssertEqual(c3[0].slots[0].dates, ["2026-09-07", "2026-09-14", "2026-09-21"])
    }

    func testR01OverridePrecedenceAndOverflowInterval() throws {
        let now = date(2026, 9, 1)

        // 1. 先调后停（SEQUENCE 大的胜）：两节都不出
        let moveThenCancel: [[String]] = [
            ["UID:r1", "DTSTART;TZID=Etc/GMT-8:20260907T080000", "DURATION:PT60M",
             "RRULE:FREQ=WEEKLY;COUNT=3", "SUMMARY:高等数学"],
            ["UID:r1", "RECURRENCE-ID;TZID=Etc/GMT-8:20260914T080000",
             "DTSTART;TZID=Etc/GMT-8:20260915T100000", "DURATION:PT60M",
             "SEQUENCE:1", "DTSTAMP:20260901T010000Z", "SUMMARY:高等数学"],
            ["UID:r1", "RECURRENCE-ID;TZID=Etc/GMT-8:20260914T080000",
             "STATUS:CANCELLED",
             "SEQUENCE:2", "DTSTAMP:20260901T020000Z"],
        ]
        for evs in [moveThenCancel, [moveThenCancel[0], moveThenCancel[2], moveThenCancel[1]]] {
            let c = try importIcs(makeIcs(evs), now: now, timeZone: cst).get()
            XCTAssertEqual(c.count, 1)
            XCTAssertEqual(c[0].slots.count, 1)
            XCTAssertEqual(c[0].slots[0].dates, ["2026-09-07", "2026-09-21"])
        }

        // 2. 先停后恢复（DTSTAMP 晚的胜，SEQUENCE 相同）：恢复的那节在；倒序写结果一样
        let cancelThenRestore: [[String]] = [
            ["UID:r2", "DTSTART;TZID=Etc/GMT-8:20260907T080000", "DURATION:PT60M",
             "RRULE:FREQ=WEEKLY;COUNT=3", "SUMMARY:线性代数"],
            ["UID:r2", "RECURRENCE-ID;TZID=Etc/GMT-8:20260914T080000",
             "STATUS:CANCELLED",
             "SEQUENCE:1", "DTSTAMP:20260901T010000Z"],
            ["UID:r2", "RECURRENCE-ID;TZID=Etc/GMT-8:20260914T080000",
             "DTSTART;TZID=Etc/GMT-8:20260916T140000", "DURATION:PT60M",
             "SEQUENCE:1", "DTSTAMP:20260901T030000Z", "SUMMARY:线性代数"],
        ]
        for evs in [cancelThenRestore, [cancelThenRestore[0], cancelThenRestore[2], cancelThenRestore[1]]] {
            let c = try importIcs(makeIcs(evs), now: now, timeZone: cst).get()
            XCTAssertEqual(c.count, 1)
            XCTAssertEqual(c[0].slots.count, 2)
            let dates = c[0].slots.flatMap { $0.dates ?? [] }.sorted()
            XCTAssertEqual(dates, ["2026-09-07", "2026-09-16", "2026-09-21"])
        }

        // 3. 只换教室（同时间，先后两条覆盖）：课还在
        let roomOnly: [[String]] = [
            ["UID:r3", "DTSTART;TZID=Etc/GMT-8:20260907T080000", "DURATION:PT60M",
             "RRULE:FREQ=WEEKLY;COUNT=3", "LOCATION:教1-101", "SUMMARY:大学英语"],
            ["UID:r3", "RECURRENCE-ID;TZID=Etc/GMT-8:20260914T080000",
             "DTSTART;TZID=Etc/GMT-8:20260914T080000", "DURATION:PT60M",
             "LOCATION:教2-201", "SEQUENCE:1", "SUMMARY:大学英语"],
            ["UID:r3", "RECURRENCE-ID;TZID=Etc/GMT-8:20260914T080000",
             "DTSTART;TZID=Etc/GMT-8:20260914T080000", "DURATION:PT60M",
             "LOCATION:教3-305", "SEQUENCE:2", "SUMMARY:大学英语"],
        ]
        for evs in [roomOnly, [roomOnly[0], roomOnly[2], roomOnly[1]]] {
            let c = try importIcs(makeIcs(evs), now: now, timeZone: cst).get()
            XCTAssertEqual(c.count, 1)
            XCTAssertEqual(c[0].slots[0].dates, ["2026-09-07", "2026-09-14", "2026-09-21"])
        }

        // 4. INTERVAL 全是数字但超出 Int 范围：按 5200 算，不退回每周一次
        let overflowInterval = makeIcs([
            ["UID:r4", "DTSTART;TZID=Etc/GMT-8:20260907T080000", "DURATION:PT60M",
             "RRULE:FREQ=WEEKLY;INTERVAL=999999999999999999999999999999;COUNT=5", "SUMMARY:普通物理学"],
        ])
        let cOverflow = try importIcs(overflowInterval, now: now, timeZone: cst).get()
        XCTAssertEqual(cOverflow.count, 1)
        XCTAssertEqual(cOverflow[0].slots[0].dates, ["2026-09-07"])
    }

    #if canImport(Darwin)
    func testDecodeGB18030() {
        let cfEnc = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        let nsEnc = CFStringConvertEncodingToNSStringEncoding(cfEnc)
        let raw = makeIcs([
            ["UID:1", "DTSTART;TZID=Etc/GMT-8:20261218T080000", "SUMMARY:高等数学"],
        ])
        let data = raw.data(using: String.Encoding(rawValue: nsEnc))!
        let decoded = decodeIcs(data)
        XCTAssertNotNil(decoded)
        XCTAssertTrue(decoded!.contains("高等数学"))
    }
    #endif
}
