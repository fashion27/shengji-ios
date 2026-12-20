import XCTest
@testable import SJCore

final class LessonNameTests: XCTestCase {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return c
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    func testCleanDisplayName() {
        XCTAssertNil(cleanDisplayName("   \n\t  "))
        XCTAssertEqual(cleanDisplayName("  第一行\n第二行  "), "第一行 第二行")
        XCTAssertEqual(cleanDisplayName("一二三四五六七八九十一二三四五六七八九十一"), "一二三四五六七八九十一二三四五六七八九十")
    }

    func testLessonNamePriorityAndOutlineDuration() {
        let start = date(2026, 12, 18, 14, 0)
        let outlineThree = """
        0-18｜导论｜介绍课程安排
        18-52｜极限与连续｜夹逼准则
        52-70｜课堂小结｜复习重点
        """
        let s1 = ClassSession(
            id: "l1",
            title: "高等数学",
            startedAt: start,
            outline: SessionOutline(text: outlineThree, at: start, upto: 3),
            ended: true
        )
        XCTAssertEqual(lessonName(s1, calendar: cal), "极限与连续")

        // 并列取前一个
        let outlineTie = """
        0-20｜导数定义｜几何意义
        20-40｜微分中值｜拉格朗日
        """
        let sTie = ClassSession(
            id: "l2",
            title: "高等数学",
            startedAt: start,
            outline: SessionOutline(text: outlineTie, at: start, upto: 2),
            ended: true
        )
        XCTAssertEqual(lessonName(sTie, calendar: cal), "导数定义")

        // 没有提纲 → 默认时间
        let sNoOutline = ClassSession(id: "l3", title: "高等数学", startedAt: start, ended: true)
        XCTAssertEqual(lessonName(sNoOutline, calendar: cal), "12 月 18 日 14:00")

        // displayName 只有空白 → 回落默认名
        let sBlank = ClassSession(
            id: "l4",
            title: "高等数学",
            startedAt: start,
            outline: SessionOutline(text: outlineThree, at: start, upto: 3),
            ended: true,
            displayName: "  "
        )
        XCTAssertEqual(lessonName(sBlank, calendar: cal), "极限与连续")

        // displayName 优先且截到 20 字
        let sCustom = ClassSession(
            id: "l5",
            title: "高等数学",
            startedAt: start,
            outline: SessionOutline(text: outlineThree, at: start, upto: 3),
            ended: true,
            displayName: "一二三四五六七八九十一二三四五六七八九十一"
        )
        XCTAssertEqual(lessonName(sCustom, calendar: cal), "一二三四五六七八九十一二三四五六七八九十")
    }

    func testLessonNameSkipsMovieUnlessAllMovie() {
        let start = date(2026, 12, 18, 14, 0)
        let mixed = """
        【片段】0-40｜播放纪录片｜片段
        40-50｜概念讲解｜核心公式
        """
        let sMixed = ClassSession(
            id: "m1",
            title: "世界通史",
            startedAt: start,
            outline: SessionOutline(text: mixed, at: start, upto: 2),
            ended: true
        )
        XCTAssertEqual(lessonName(sMixed, calendar: cal), "概念讲解")

        let allMovie = """
        【片段】0-10｜第一段｜开场
        【片段】10-35｜第二段｜正文
        """
        let sAll = ClassSession(
            id: "m2",
            title: "世界通史",
            startedAt: start,
            outline: SessionOutline(text: allMovie, at: start, upto: 2),
            ended: true
        )
        XCTAssertEqual(lessonName(sAll, calendar: cal), "第二段")
    }

    func testNewClassSessionFieldsCodableAndLegacyCompatible() throws {
        let start = date(2026, 12, 18, 14, 0)
        let end = date(2026, 12, 18, 15, 35)
        let original = ClassSession(
            id: "s1",
            title: "高等数学",
            startedAt: start,
            ended: true,
            plannedStart: start,
            plannedEnd: end,
            displayName: "期中复习",
            keepUnfiled: true
        )
        let enc = JSONEncoder()
        let dec = JSONDecoder()
        let data = try enc.encode(original)
        let decoded = try dec.decode(ClassSession.self, from: data)
        XCTAssertEqual(decoded.plannedEnd, end)
        XCTAssertEqual(decoded.displayName, "期中复习")
        XCTAssertEqual(decoded.keepUnfiled, true)

        // 旧 session.json 没有三个新字段也能读
        let legacyJSON = """
        {
          "id": "legacy1",
          "title": "线性代数",
          "startedAt": 0,
          "parts": [],
          "marks": [],
          "pauses": [],
          "ended": true
        }
        """
        let legacy = try dec.decode(ClassSession.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(legacy.id, "legacy1")
        XCTAssertNil(legacy.plannedEnd)
        XCTAssertNil(legacy.displayName)
        XCTAssertNil(legacy.keepUnfiled)
    }
}
