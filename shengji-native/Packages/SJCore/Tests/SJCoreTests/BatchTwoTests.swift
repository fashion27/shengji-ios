import Foundation
import XCTest
@testable import SJCore

/// 第二批：深想请求与解析、跨节取材。
final class BatchTwoTests: XCTestCase {
    func testParseDeep() {
        let d = parseDeep("接着说：车来了人没来，更显出落空。\n角度：视听｜一个靠人没出现，一个靠铃声没响。\n角度：情绪｜都从期待走到失望。\n角度：没有竖线的一句\n角度：叙事｜多出来的第四个\n")
        XCTAssertEqual(d.more, "车来了人没来，更显出落空。")
        XCTAssertEqual(d.angles.count, 3)
        XCTAssertEqual(d.angles[0], DeepAngle(label: "视听", text: "一个靠人没出现，一个靠铃声没响。"))
        XCTAssertEqual(d.angles[2], DeepAngle(label: "", text: "没有竖线的一句"))
        XCTAssertEqual(d.angles[0].avoidKey, "视听｜一个靠人没出现，一个靠铃声没响。")
        XCTAssertTrue(d.fix.isEmpty)
        XCTAssertFalse(d.isEmpty)
        XCTAssertTrue(parseDeep("").isEmpty)

        let f = parseDeep("修正：是 1995 年上映的。\n原话：这部是九五年上的\n圆场：更正一下，是 1995 年。")
        XCTAssertEqual(f.fix, "是 1995 年上映的。")
        XCTAssertEqual(f.quote, "这部是九五年上的")
        XCTAssertEqual(f.save, "更正一下，是 1995 年。")
        // 缺原话的修正不显示
        XCTAssertTrue(parseDeep("修正：是 1995 年。\n圆场：更正一下。").fix.isEmpty)
    }

    func testDeepBody() throws {
        let body = AskBody.deep(subject: "世界通史", front: "f", tail: "t", draft: QAItem(q: "问", a: "答"),
                                prevOutline: "上一节", avoid: ["视听｜x"])
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(body)) as? [String: Any])
        XCTAssertEqual(json["kind"] as? String, "deep")
        XCTAssertEqual((json["draft"] as? [String: String])?["a"], "答")
        XCTAssertEqual(json["prevOutline"] as? String, "上一节")
        XCTAssertEqual(json["avoid"] as? [String], ["视听｜x"])
        XCTAssertNil(json["alt"])
        let plain = AskBody.deep(subject: "s", front: "", tail: "t", draft: QAItem(q: "", a: "a"))
        let pj = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(plain)) as? [String: Any])
        XCTAssertNil(pj["avoid"])
        XCTAssertNil(pj["prevOutline"])
        let answer = AskBody.answer(subject: "s", front: "", tail: "t", prevOutline: "线索")
        let aj = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(answer)) as? [String: Any])
        XCTAssertEqual(aj["prevOutline"] as? String, "线索")
    }

    private func lesson(_ id: String, _ title: String, daysAgo: Double, minutes: Double, outline: String?,
                        ended: Bool = true, now: Date) -> ClassSession {
        let start = now.addingTimeInterval(-daysAgo * 86400)
        return ClassSession(
            id: id, title: title, startedAt: start,
            parts: [SessionPart(idx: 0, startedAt: start, endedAt: start.addingTimeInterval(minutes * 60), file: "a.m4a")],
            outline: outline.map { SessionOutline(text: $0, at: start, upto: 1) },
            ended: ended
        )
    }

    func testPreviousLesson() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let current = lesson("now", "世界通史", daysAgo: 0, minutes: 0, outline: nil, ended: false, now: now)
        let good = lesson("a", "世界通史（23级1班）", daysAgo: 7, minutes: 90, outline: "0-5｜引入｜x", now: now)
        let newer = lesson("b", "世界通史", daysAgo: 2, minutes: 90, outline: "【片段】40-45｜站台｜等人", now: now)
        let short = lesson("c", "世界通史", daysAgo: 1, minutes: 10, outline: "0-5｜x｜y", now: now)
        let old = lesson("d", "世界通史", daysAgo: 20, minutes: 90, outline: "0-5｜x｜y", now: now)
        let other = lesson("e", "普通物理学", daysAgo: 1, minutes: 90, outline: "0-5｜x｜y", now: now)
        let empty = lesson("f", "世界通史", daysAgo: 1.5, minutes: 90, outline: " ", now: now)
        let open = lesson("g", "世界通史", daysAgo: 0.5, minutes: 90, outline: "0-5｜x｜y", ended: false, now: now)
        XCTAssertEqual(previousLesson([good, newer, short, old, other, empty, open, current], before: current)?.id, "b")
        XCTAssertEqual(previousLesson([good, short, old], before: current)?.id, "a")
        XCTAssertNil(previousLesson([short, old, other], before: current))
    }

    func testPreviousClue() {
        XCTAssertTrue(wantsPreviousClue(question: "这两段放在一起表达了什么？", previousOutline: ""))
        XCTAssertTrue(wantsPreviousClue(question: "上节课讲的还记得吗", previousOutline: ""))
        XCTAssertTrue(wantsPreviousClue(question: "这是什么镜头", previousOutline: "【片段】40-45｜站台｜等人"))
        XCTAssertFalse(wantsPreviousClue(question: "这是什么镜头", previousOutline: "0-5｜引入｜x"))
        let outline = "0-5｜引入｜x\n【片段】40-45｜站台｜车来了人没来\n45-50｜讨论｜等待"
        XCTAssertEqual(previousClue(outline), "【片段】40-45｜站台｜车来了人没来")
        XCTAssertEqual(previousClue("0-5｜引入｜x\n5-10｜a｜b\n10-15｜c｜d"), "5-10｜a｜b\n10-15｜c｜d")
        XCTAssertEqual(previousClue(String(repeating: "长", count: 300)).count, 150)
    }
}
