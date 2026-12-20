import XCTest
@testable import SJCore

final class StudyStatsTests: XCTestCase {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return c
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    func testBarCellsAndRows() {
        XCTAssertEqual(barCells(0), 0)
        XCTAssertEqual(barCells(29 * 60), 1)
        XCTAssertEqual(barCells(30 * 60), 1)
        XCTAssertEqual(barCells(92 * 60), 4)
        XCTAssertEqual(barRows([0, 92 * 60, 0, 0, 0, 0, 0]), 9)
        XCTAssertEqual(barRows([0, 5 * 3600, 0, 0, 0, 0, 0]), 10)
    }

    func testWeekSecondsIgnoresPausedFailedAndZeroBytesAndHandlesSundayNight() {
        // 2026-12-14 周一 ... 2026-12-20 周日
        let now = date(2026, 12, 20, 22, 0)
        let monday = ClassSession(
            id: "mon",
            title: "高等数学",
            startedAt: date(2026, 12, 14, 8, 0),
            parts: [
                SessionPart(idx: 0, startedAt: date(2026, 12, 14, 8, 0), endedAt: date(2026, 12, 14, 9, 32), file: "a.m4a", bytes: 100),
                // 写失败不算
                SessionPart(idx: 1, startedAt: date(2026, 12, 14, 10, 0), endedAt: date(2026, 12, 14, 10, 30), file: "b.m4a", bytes: 100, writeFailed: true),
                // 0 字节不算
                SessionPart(idx: 2, startedAt: date(2026, 12, 14, 11, 0), endedAt: date(2026, 12, 14, 11, 30), file: "c.m4a", bytes: 0),
            ],
            pauses: [SessionPause(at: date(2026, 12, 14, 9, 32), until: date(2026, 12, 14, 10, 0))],
            ended: true
        )
        let sundayLive = ClassSession(
            id: "sun",
            title: "世界通史",
            startedAt: date(2026, 12, 20, 21, 0),
            parts: [
                SessionPart(idx: 0, startedAt: date(2026, 12, 20, 21, 0), endedAt: nil, file: "s.m4a", bytes: 0),
            ],
            ended: false
        )

        let week = weekSeconds(sessions: [monday], recording: sundayLive, audioRunning: true, now: now, calendar: cal)
        XCTAssertEqual(week.count, 7)
        XCTAssertEqual(week[0], 92 * 60)
        XCTAssertEqual(week[6], 60 * 60)
        XCTAssertEqual(barCells(week[0]), 4)
        XCTAssertEqual(barRows(week), 9)

        // audioRunning = false 时正在录且无 endedAt 的段不计入
        let weekPaused = weekSeconds(sessions: [monday], recording: sundayLive, audioRunning: false, now: now, calendar: cal)
        XCTAssertEqual(weekPaused[6], 0)
    }
}
