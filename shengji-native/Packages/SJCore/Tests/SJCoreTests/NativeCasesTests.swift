import CryptoKit
import Foundation
import XCTest
@testable import SJCore

final class NativeCasesTests: XCTestCase {
    private static let expectedSHA256 = "7e4edc08f6c551694d26b85d2e2bc72d0dc7b88934cc140b980267a40dbecf9c"

    private func fixtureURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // SJCoreTests
            .deletingLastPathComponent() // Tests
            .appendingPathComponent("Fixtures")
            .appendingPathComponent("native_cases.json")
    }

    private func loadCasesData() throws -> Data {
        try Data(contentsOf: fixtureURL())
    }

    func testFixtureSHA256MatchesWebSide() throws {
        let data = try loadCasesData()
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(digest, Self.expectedSHA256, "native_cases.json 哈希不一致，请与网页仓同步并更新两侧常量")
    }

    func testAllSharedCases() throws {
        let data = try loadCasesData()
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])

        // 1. cleanIcsTitle
        for item in try XCTUnwrap(root["cleanIcsTitle"] as? [[String: Any]]) {
            let input = try XCTUnwrap(item["in"] as? String)
            let expected = try XCTUnwrap(item["out"] as? String)
            XCTAssertEqual(cleanIcsTitle(input), expected, "cleanIcsTitle(\(input))")
        }

        // 2. courseKey
        for item in try XCTUnwrap(root["courseKey"] as? [[String: Any]]) {
            let input = try XCTUnwrap(item["in"] as? String)
            let expected = try XCTUnwrap(item["out"] as? String)
            XCTAssertEqual(courseKey(input), expected, "courseKey(\(input))")
        }

        // 3. matchDeskCourses
        for item in try XCTUnwrap(root["matchDeskCourses"] as? [[String: Any]]) {
            let local = try XCTUnwrap(item["local"] as? [String])
            let desk = try XCTUnwrap(item["desk"] as? [String])
            let expected = try XCTUnwrap(item["out"] as? [String: String])
            XCTAssertEqual(matchDeskCourses(local: local, desk: desk), expected)
        }

        // 4. slotsToday
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        for item in try XCTUnwrap(root["slotsToday"] as? [[String: Any]]) {
            let nowDict = try XCTUnwrap(item["now"] as? [String: Int])
            let y = try XCTUnwrap(nowDict["y"])
            let m = try XCTUnwrap(nowDict["m"])
            let d = try XCTUnwrap(nowDict["d"])
            let h = try XCTUnwrap(nowDict["h"])
            let min = try XCTUnwrap(nowDict["min"])
            let now = try XCTUnwrap(cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min)))
            let day0 = try XCTUnwrap(cal.date(from: DateComponents(year: y, month: m, day: d, hour: 0, minute: 0)))

            let rawSlots = try XCTUnwrap(item["slots"] as? [[String: Any]])
            let slotData = try JSONSerialization.data(withJSONObject: rawSlots)
            let slots = try JSONDecoder().decode([ScheduleSlot].self, from: slotData)

            let occ = slotsToday(slots, now: now, calendar: cal)
            let expected = try XCTUnwrap(item["out"] as? [[String: Any]])
            XCTAssertEqual(occ.count, expected.count)
            for (got, want) in zip(occ, expected) {
                XCTAssertEqual(got.summary, want["summary"] as? String)
                XCTAssertEqual(Int((got.start.timeIntervalSince(day0) / 60).rounded()), want["startMin"] as? Int)
                XCTAssertEqual(Int((got.end.timeIntervalSince(day0) / 60).rounded()), want["endMin"] as? Int)
            }
        }

        // 5. noteJoin
        for item in try XCTUnwrap(root["noteJoin"] as? [[String: Any]]) {
            let hand = try XCTUnwrap(item["hand"] as? String)
            let desk = try XCTUnwrap(item["desk"] as? String)
            let maxChars = try XCTUnwrap(item["max"] as? Int)
            let expected = try XCTUnwrap(item["out"] as? String)
            XCTAssertEqual(noteJoin(hand: hand, desk: desk, maxChars: maxChars), expected)
        }

        // 6. parseAnswer
        for item in try XCTUnwrap(root["parseAnswer"] as? [[String: Any]]) {
            let input = try XCTUnwrap(item["in"] as? String)
            let out = try XCTUnwrap(item["out"] as? [String: Any])
            let got = parseAnswer(input)
            XCTAssertEqual(got.question, out["question"] as? String)
            XCTAssertEqual(got.keywords, out["keywords"] as? [String])
            XCTAssertEqual(got.answer, out["answer"] as? String)
            XCTAssertEqual(got.basis, out["basis"] as? String)
        }

        // 7. parseRecap
        for item in try XCTUnwrap(root["parseRecap"] as? [[String: Any]]) {
            let input = try XCTUnwrap(item["in"] as? String)
            let out = try XCTUnwrap(item["out"] as? [String: Any])
            let got = parseRecap(input)
            XCTAssertEqual(got.now, out["now"] as? String)
            XCTAssertEqual(got.points, out["points"] as? [String])
        }

        // 8. parseGate
        for item in try XCTUnwrap(root["parseGate"] as? [[String: Any]]) {
            let input = try XCTUnwrap(item["in"] as? String)
            let expected = try XCTUnwrap(item["out"] as? String)
            XCTAssertEqual(parseGate(input).rawValue, expected, "parseGate(\(input))")
        }

        // 9. splitLead
        for item in try XCTUnwrap(root["splitLead"] as? [[String: Any]]) {
            let input = try XCTUnwrap(item["in"] as? String)
            let got = splitLead(input)
            XCTAssertEqual(got.lead, item["lead"] as? String)
            XCTAssertEqual(got.rest, item["rest"] as? String)
        }

        // 10. parseOutline
        for item in try XCTUnwrap(root["parseOutline"] as? [[String: Any]]) {
            let input = try XCTUnwrap(item["in"] as? String)
            let got = parseOutline(input)
            if item["out"] is NSNull {
                XCTAssertNil(got)
            } else {
                let out = try XCTUnwrap(item["out"] as? [String: Any])
                let parsed = try XCTUnwrap(got)
                XCTAssertEqual(parsed.text, out["text"] as? String)
                let wantItems = try XCTUnwrap(out["items"] as? [[String: Any]])
                XCTAssertEqual(parsed.items.count, wantItems.count)
                for (g, w) in zip(parsed.items, wantItems) {
                    XCTAssertEqual(g.a, w["a"] as? Int)
                    XCTAssertEqual(g.b, w["b"] as? Int)
                    XCTAssertEqual(g.topic, w["topic"] as? String)
                    XCTAssertEqual(g.points, w["points"] as? [String])
                    XCTAssertEqual(g.movie, w["movie"] as? Bool)
                }
            }
        }

        // 11. outlineFeed
        for item in try XCTUnwrap(root["outlineFeed"] as? [[String: Any]]) {
            let t0 = (item["t0"] as? NSNumber)?.int64Value ?? 0
            let upto = try XCTUnwrap(item["upto"] as? Int)
            let maxChars = try XCTUnwrap(item["maxChars"] as? Int)
            let rawSents = try XCTUnwrap(item["sentences"] as? [[String: Any]])
            let sents = rawSents.map { s in
                TranscriptSentence(
                    seq: s["seq"] as? Int ?? 0,
                    text: s["text"] as? String ?? "",
                    atMs: (s["at"] as? NSNumber)?.int64Value ?? 0,
                    fin: s["fin"] as? Bool ?? false,
                    movie: s["movie"] as? Bool ?? false
                )
            }
            let got = outlineFeed(sentences: sents, upto: upto, t0Ms: t0, maxChars: maxChars)
            let out = try XCTUnwrap(item["out"] as? [String: Any])
            XCTAssertEqual(got.text, out["text"] as? String)
            XCTAssertEqual(got.upto, out["upto"] as? Int)
            XCTAssertEqual(got.n, out["n"] as? Int)
            XCTAssertEqual(got.movie, out["movie"] as? Bool)
        }

        // 12. nameCue
        for item in try XCTUnwrap(root["nameCue"] as? [[String: Any]]) {
            let input = try XCTUnwrap(item["in"] as? String)
            let expected = try XCTUnwrap(item["out"] as? Bool)
            XCTAssertEqual(nameCue(input), expected)
        }

        // 13. realMarks
        for item in try XCTUnwrap(root["realMarks"] as? [[String: Any]]) {
            let rawMarks = try XCTUnwrap(item["marks"] as? [[String: Any]])
            let marks = rawMarks.map { m in
                Mark(
                    at: Date(timeIntervalSince1970: 0),
                    part: 0,
                    t: 0,
                    kind: m["kind"] as? String ?? "answer",
                    question: m["question"] as? String ?? ""
                )
            }
            XCTAssertEqual(realMarks(marks).count, item["outCount"] as? Int)
        }

        // 14. chainFrom
        for item in try XCTUnwrap(root["chainFrom"] as? [[String: Any]]) {
            let rawMarks = try XCTUnwrap(item["marks"] as? [[String: Any]])
            let marks = rawMarks.map { m in
                Mark(
                    at: Date(timeIntervalSince1970: 0),
                    part: 0,
                    t: 0,
                    kind: m["kind"] as? String ?? "answer",
                    question: m["question"] as? String ?? "",
                    answer: m["answer"] as? String ?? "",
                    error: m["error"] as? String ?? ""
                )
            }
            let idx = try XCTUnwrap(item["idx"] as? Int)
            let maxF = try XCTUnwrap(item["max"] as? Int)
            let got = chainFrom(marks, idx: idx, maxFollowups: maxF)
            let want = try XCTUnwrap(item["out"] as? [[String: String]])
            XCTAssertEqual(got, want.map { QAItem(q: $0["q"] ?? "", a: $0["a"] ?? "") })
        }

        // 15. exportNames
        for item in try XCTUnwrap(root["exportNames"] as? [[String: Any]]) {
            let w = try XCTUnwrap(item["wall"] as? [String: Int])
            let date = try XCTUnwrap(cal.date(from: DateComponents(
                year: w["y"], month: w["m"], day: w["d"],
                hour: w["h"], minute: w["min"], second: w["s"]
            )))
            let part = try XCTUnwrap(item["part"] as? Int)
            XCTAssertEqual(ExportNamer.audioFileName(partStartedAt: date, partIndex: part, calendar: cal), item["audio"] as? String)
            XCTAssertEqual(ExportNamer.marksFileName(sessionStartedAt: date, calendar: cal), item["marks"] as? String)
        }
    }
}
