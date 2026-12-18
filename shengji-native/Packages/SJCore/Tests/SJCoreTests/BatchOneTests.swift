import Foundation
import XCTest
@testable import SJCore

/// 第一批：备用开头、按句分行、连堂合并。
final class BatchOneTests: XCTestCase {
    func testAltLineIsSeparateFromAnswer() {
        let a = parseAnswer("问题：两段材料有什么关系\n关键词：等待\n回答：两段都在讲等待。一个等人，一个等声音。\n备用：都是关于等。\n依据：字幕原句｜两段都在讲等待。\n")
        XCTAssertEqual(a.answer, "两段都在讲等待。一个等人，一个等声音。")
        XCTAssertEqual(a.alt, "都是关于等。")
        XCTAssertEqual(a.basis, "字幕原句｜两段都在讲等待。")
        // 旧中转只有四行
        XCTAssertEqual(parseAnswer("回答：好。\n依据：⚠ 待核对").alt, "")
        // 流式时末尾半截的「备」不能闪进回答
        XCTAssertEqual(parseAnswer("回答：两段都在讲等待。\n备").answer, "两段都在讲等待。")
        XCTAssertEqual(parseAnswer("回答：两段都在讲等待。\n备用").answer, "两段都在讲等待。")
    }

    func testAnswerBodyAsksForAlt() throws {
        let encode = JSONEncoder()
        let body = AskBody.answer(subject: "demo", front: "", tail: "Q")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: encode.encode(body)) as? [String: Any])
        XCTAssertEqual(json["alt"] as? Bool, true)
        let follow = AskBody.followup(subject: "demo", tail: "Q", prev: [QAItem(q: "q", a: "a")])
        let fjson = try XCTUnwrap(JSONSerialization.jsonObject(with: encode.encode(follow)) as? [String: Any])
        XCTAssertNil(fjson["alt"])
    }

    func testAnswerSentences() {
        XCTAssertEqual(answerSentences("两段都在讲等待。一个等人，一个等声音！对吗？"),
                       ["两段都在讲等待。", "一个等人，一个等声音！", "对吗？"])
        XCTAssertEqual(answerSentences("他说“好。”然后走了\n还没说完"),
                       ["他说“好。”", "然后走了", "还没说完"])
        XCTAssertEqual(answerSentences("  \n"), [])
    }

    private func at(_ h: Int, _ m: Int, day: Int = 1) -> Date {
        var c = DateComponents()
        c.year = 2026; c.month = 9; c.day = day; c.hour = h; c.minute = m
        return Calendar.current.date(from: c)!
    }

    func testMergeBackToBack() {
        let film1 = CourseOccurrence(summary: "世界通史（23级1班）", start: at(8, 0), end: at(9, 40))
        let film2 = CourseOccurrence(summary: "世界通史", start: at(10, 0), end: at(11, 40))
        let other = CourseOccurrence(summary: "普通物理学", start: at(14, 0), end: at(15, 40))
        let merged = mergeBackToBack([film2, other, film1])
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[0].start, at(8, 0))
        XCTAssertEqual(merged[0].end, at(11, 40))
        XCTAssertEqual(merged[1], other)

        // 间隔超过 30 分钟不合并
        let late = CourseOccurrence(summary: "世界通史", start: at(10, 11), end: at(11, 40))
        XCTAssertEqual(mergeBackToBack([film1, late]).count, 2)
        // 中间夹着别的课不合并
        let mid = CourseOccurrence(summary: "普通物理学", start: at(9, 45), end: at(9, 55))
        XCTAssertEqual(mergeBackToBack([film1, mid, film2]).count, 3)
        // 不同课名不合并
        let diff = CourseOccurrence(summary: "普通物理学", start: at(10, 0), end: at(11, 40))
        XCTAssertEqual(mergeBackToBack([film1, diff]).count, 2)
        // 正好 30 分钟合并
        let edge = CourseOccurrence(summary: "世界通史", start: at(10, 10), end: at(11, 40))
        XCTAssertEqual(mergeBackToBack([film1, edge]).count, 1)
        // 三段连着也合成一段
        let film3 = CourseOccurrence(summary: "世界通史", start: at(11, 50), end: at(12, 30))
        XCTAssertEqual(mergeBackToBack([film1, film2, film3]).map(\.end), [at(12, 30)])
    }
}
