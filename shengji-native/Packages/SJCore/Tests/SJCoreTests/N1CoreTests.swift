import Foundation
import XCTest
@testable import SJCore

final class N1CoreTests: XCTestCase {
    // MARK: - NDJSONLineDecoder

    func testNDJSONSplit3ByteUTF8AcrossChunksAndTrailingNoNewline() {
        var decoder = NDJSONLineDecoder()
        let line1 = Data("{\"d\":\"汉字测试\"}\n".utf8)
        let line2 = Data("{\"done\":true}".utf8) // 最后一行无换行符

        // 故意在「汉」(3字节: E6 B1 89) 的第 1 字节和第 2 字节处拆包
        let splitIdx1 = line1.firstIndex(of: 0xE6)! + 1
        let splitIdx2 = splitIdx1 + 1

        let chunk1 = Data(line1[..<splitIdx1])
        let chunk2 = Data(line1[splitIdx1..<splitIdx2])
        let chunk3 = Data(line1[splitIdx2...]) + line2

        XCTAssertEqual(decoder.push(chunk1), [])
        XCTAssertEqual(decoder.push(chunk2), [])
        XCTAssertEqual(decoder.push(chunk3), ["{\"d\":\"汉字测试\"}"])
        XCTAssertEqual(decoder.finish(), ["{\"done\":true}"])
        XCTAssertEqual(decoder.finish(), [])
    }

    func testNDJSONHandlesCRLFAndBlankLines() {
        var decoder = NDJSONLineDecoder()
        let payload = Data("\r\n{\"s\":\"llm\"}\r\n\n{\"d\":\"ok\"}\r\n".utf8)
        XCTAssertEqual(decoder.push(payload), ["{\"s\":\"llm\"}", "{\"d\":\"ok\"}"])
        XCTAssertEqual(decoder.finish(), [])
    }

    // MARK: - PinyinMatcher

    func testPinyinHomophoneMatchAndNoCrossClauseAndPolyphoneFallback() {
        let matcher = PinyinMatcher(names: ["张三", "曾明", "增明"])
        XCTAssertEqual(matcher.match(in: "请章三回答这个问题"), "张三")
        XCTAssertNil(matcher.match(in: "昨天开了张，三天后交作业"))
        XCTAssertNil(matcher.match(in: "昨天开了张。三天后交作业"))
        XCTAssertEqual(matcher.match(in: "请增明来说明一下"), "增明")
    }

    func testPinyinSyllableBoundaryDoesNotFalseMatch() {
        let matcher = PinyinMatcher(names: ["王安"])
        XCTAssertNil(matcher.match(in: "这个网感很强"))
        XCTAssertEqual(matcher.match(in: "请王安同学回答"), "王安")
    }

    func testPinyinSingleCharOnlyExactMatch() {
        let matcher = PinyinMatcher(names: ["林"])
        XCTAssertNil(matcher.match(in: "邻桌同学注意"))
        XCTAssertEqual(matcher.match(in: "林同学请起来"), "林")
    }

    func testPinyinStableInterim06sAndDedupeAndCooldownRollback() {
        var matcher = PinyinMatcher(names: ["张三"], stableFor: 0.6, cooldown: 20)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // 瞬态闪现后改掉，不触发
        XCTAssertNil(matcher.feed(key: "1:1", text: "请章三", fin: false, now: t0))
        XCTAssertNil(matcher.feed(key: "1:1", text: "请站起来", fin: false, now: t0.addingTimeInterval(0.3)))
        XCTAssertNil(matcher.feed(key: "1:1", text: "请站起来回答", fin: true, now: t0.addingTimeInterval(1.0)))

        // 持续命中 0.6s 触发（即使句子末尾在继续变长）
        XCTAssertNil(matcher.feed(key: "1:2", text: "请章三", fin: false, now: t0.addingTimeInterval(2.0)))
        XCTAssertNil(matcher.feed(key: "1:2", text: "请章三同学", fin: false, now: t0.addingTimeInterval(2.4)))
        XCTAssertEqual(matcher.feed(key: "1:2", text: "请章三同学回答一下", fin: false, now: t0.addingTimeInterval(2.65)), "张三")
        // 同 key 定稿不再重复触发
        XCTAssertNil(matcher.feed(key: "1:2", text: "请章三同学回答一下。", fin: true, now: t0.addingTimeInterval(3.2)))

        // 冷却期内下一句不触发
        XCTAssertNil(matcher.feed(key: "1:3", text: "张三你来说说", fin: true, now: t0.addingTimeInterval(10.0)))

        // gate 判否退回冷却后，新句子可立即触发
        matcher.rollbackCooldown(for: "张三")
        XCTAssertEqual(matcher.feed(key: "1:4", text: "张三你来说说", fin: true, now: t0.addingTimeInterval(11.0)), "张三")
    }

    // MARK: - AskProtocol & RelayHTTPURL

    func testRelayHTTPURLNormalization() {
        XCTAssertEqual(RelayHTTPURL.endpoint("https://example.com/relay/live", path: "/ask")?.absoluteString, "https://example.com/relay/ask")
        XCTAssertEqual(RelayHTTPURL.endpoint("wss://example.com/live/", path: "/health")?.absoluteString, "https://example.com/health")
        XCTAssertEqual(RelayHTTPURL.endpoint("http://127.0.0.1:8790", path: "/sync/notes", query: [URLQueryItem(name: "have", value: "abc")])?.absoluteString,
                       "http://127.0.0.1:8790/sync/notes?have=abc")
    }

    func testAskStreamEventParsing() {
        XCTAssertEqual(AskStreamEvent.parse(line: #"{"s":"llm","partial":true}"#), .stage("llm", partial: true))
        XCTAssertEqual(AskStreamEvent.parse(line: #"{"d":"第一句"}"#), .delta("第一句"))
        XCTAssertEqual(AskStreamEvent.parse(line: #"{"e":"欠费","code":"arrears","fatal":true}"#), .error(message: "欠费", code: "arrears", fatal: true))
        XCTAssertEqual(AskStreamEvent.parse(line: #"{"done":true,"ms":1234}"#), .done(ms: 1234))
        // 三审 R02：坏记录当出错；合法对象的未知字段照旧忽略
        XCTAssertEqual(AskStreamEvent.parse(line: "not-json"), AskStreamEvent.corrupt)
        XCTAssertEqual(AskStreamEvent.parse(line: "[1,2]"), AskStreamEvent.corrupt)
        XCTAssertEqual(AskStreamEvent.parse(line: #"{"hb":1}"#), .ignored)
    }

    // MARK: - MarksExporter & Session Elapsed

    func testMarksExporterSkipsEmptyPartsAndFormatsISO() throws {
        let t0 = Date(timeIntervalSince1970: 1_765_440_000)
        let session = ClassSession(
            id: "sm123",
            title: "心理学导论",
            startedAt: t0,
            parts: [
                SessionPart(idx: 0, startedAt: t0, endedAt: t0.addingTimeInterval(600), file: "课堂录音_20251211_160000_第1段.m4a", bytes: 12345),
                SessionPart(idx: 1, startedAt: t0.addingTimeInterval(900), endedAt: t0.addingTimeInterval(900), file: "empty.m4a", bytes: 0),
                SessionPart(idx: 2, startedAt: t0.addingTimeInterval(1200), endedAt: t0.addingTimeInterval(1800), file: "课堂录音_20251211_162000_第3段.m4a", bytes: 23456),
            ],
            marks: [
                Mark(at: t0.addingTimeInterval(120), part: 0, t: 120, kind: "answer", question: "问1", answer: "答1", basis: "课上讲过", keywords: ["词1"]),
            ],
            pauses: [SessionPause(at: t0.addingTimeInterval(600), until: t0.addingTimeInterval(1200))],
            outline: SessionOutline(text: "0-10｜引入｜目标", at: t0.addingTimeInterval(600), upto: 5),
            ended: true
        )

        // 净时长：第 1 段 600s + 第 2 段 0s + 第 3 段 600s = 1200s（不包含课间 600s 休息）
        XCTAssertEqual(sessionElapsedSeconds(session, now: t0.addingTimeInterval(2000)), 1200)

        let data = try MarksExporter.encodeJSON(session: session, appVersion: "1.0.0")
        let obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj["app"] as? String, "声记·课堂")
        XCTAssertEqual(obj["version"] as? String, "1.0.0")
        XCTAssertEqual(obj["sid"] as? String, "sm123")
        XCTAssertTrue((obj["startedAt"] as? String)?.hasSuffix("Z") == true)
        let parts = try XCTUnwrap(obj["parts"] as? [[String: Any]])
        XCTAssertEqual(parts.count, 2)
        XCTAssertEqual(parts[0]["idx"] as? Int, 0)
        XCTAssertEqual(parts[1]["idx"] as? Int, 2)
        let marks = try XCTUnwrap(obj["marks"] as? [[String: Any]])
        XCTAssertEqual(marks.count, 1)
        XCTAssertEqual(marks[0]["t"] as? Int, 120)
        let outline = try XCTUnwrap(obj["outline"] as? [String: Any])
        XCTAssertEqual(outline["text"] as? String, "0-10｜引入｜目标")
    }

    // MARK: - 1.2.0 新增单测（蓝图 §4）

    func testRealMarksExcludesPhotoAndGateNo() {
        let t0 = Date(timeIntervalSince1970: 1_765_440_000)
        let marks: [Mark] = [
            Mark(at: t0, part: 0, t: 10, kind: "answer", question: "q1", answer: "a1"),
            Mark(at: t0.addingTimeInterval(5), part: 0, t: 15, kind: "gate_no", name: "张三"),
            Mark(at: t0.addingTimeInterval(10), part: 0, t: 20, kind: "photo", img: true, imageFile: "photos/phone_20261211_080020.jpg", offsetSec: 20),
            Mark(at: t0.addingTimeInterval(15), part: 0, t: 25, kind: "followup", question: "q2", answer: "a2"),
            Mark(at: t0.addingTimeInterval(20), part: 0, t: 30, kind: "recap", question: "在讲：重点", answer: "要点1"),
        ]
        let filtered = realMarks(marks)
        XCTAssertEqual(filtered.map(\.kind), ["answer", "followup", "recap"])
    }

    func testChainFromIgnoresPhotoMarks() {
        let t0 = Date(timeIntervalSince1970: 1_765_440_000)
        let withPhoto: [Mark] = [
            Mark(at: t0, part: 0, t: 10, kind: "answer", question: "主问", answer: "主答"),
            Mark(at: t0.addingTimeInterval(5), part: 0, t: 15, kind: "photo", img: true, imageFile: "photos/phone_20261211_080015.jpg", offsetSec: 15),
            Mark(at: t0.addingTimeInterval(10), part: 0, t: 20, kind: "followup", question: "追问1", answer: "追答1"),
        ]
        let withoutPhoto = withPhoto.filter { $0.kind != "photo" }
        XCTAssertEqual(chainFrom(withPhoto, idx: 2, maxFollowups: 3), chainFrom(withoutPhoto, idx: 1, maxFollowups: 3))
        XCTAssertEqual(chainFrom(withPhoto, idx: 0, maxFollowups: 3), chainFrom(withoutPhoto, idx: 0, maxFollowups: 3))
        XCTAssertEqual(chainFrom(withPhoto, idx: 1, maxFollowups: 3), [])
    }

    func testMarksExporterByteIdenticalWithoutNewOptionalFields() throws {
        let t0 = Date(timeIntervalSince1970: 1_765_440_000)
        let session = ClassSession(
            id: "s1",
            title: "课",
            startedAt: t0,
            parts: [
                SessionPart(idx: 0, startedAt: t0, endedAt: t0.addingTimeInterval(60), file: "a.m4a", bytes: 100),
            ],
            marks: [
                Mark(at: t0.addingTimeInterval(10), part: 0, t: 10, kind: "answer", question: "Q", answer: "A", basis: "课上讲过", keywords: ["K"]),
            ],
            pauses: [SessionPause(at: t0.addingTimeInterval(30))],
            outline: nil,
            ended: true
        )
        let actual = try MarksExporter.encodeJSON(session: session, appVersion: "1.1.0")
        let expectedString = """
{
  "app" : "声记·课堂",
  "marks" : [
    {
      "answer" : "A",
      "at" : "2025-12-11T08:00:10.000Z",
      "basis" : "课上讲过",
      "error" : "",
      "img" : false,
      "keywords" : [
        "K"
      ],
      "kind" : "answer",
      "mode" : "live",
      "more" : 0,
      "part" : 0,
      "pre" : false,
      "question" : "Q",
      "t" : 10
    }
  ],
  "parts" : [
    {
      "file" : "a.m4a",
      "idx" : 0,
      "startedAt" : "2025-12-11T08:00:00.000Z"
    }
  ],
  "pauses" : [
    {
      "at" : "2025-12-11T08:00:30.000Z"
    }
  ],
  "sid" : "s1",
  "startedAt" : "2025-12-11T08:00:00.000Z",
  "title" : "课",
  "version" : "1.1.0"
}
"""
        XCTAssertEqual(String(data: actual, encoding: .utf8), expectedString)
    }

    func testMarksExporterIncludesPhotoFields() throws {
        let t0 = Date(timeIntervalSince1970: 1_765_440_000)
        let session = ClassSession(
            id: "s2",
            title: "原画",
            startedAt: t0,
            parts: [
                SessionPart(idx: 0, startedAt: t0, endedAt: t0.addingTimeInterval(120), file: "p1.m4a", bytes: 500),
            ],
            marks: [
                Mark(
                    at: t0.addingTimeInterval(42),
                    part: 0,
                    t: 42,
                    kind: "photo",
                    img: true,
                    imageFile: "photos/phone_20251211_160042.jpg",
                    offsetSec: 42,
                    context: ["前一句字幕", "后一句字幕"]
                ),
            ],
            ended: true
        )
        let data = try MarksExporter.encodeJSON(session: session, appVersion: "1.2.0")
        let obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let marks = try XCTUnwrap(obj["marks"] as? [[String: Any]])
        XCTAssertEqual(marks.count, 1)
        let m = marks[0]
        XCTAssertEqual(m["kind"] as? String, "photo")
        XCTAssertEqual(m["img"] as? Bool, true)
        XCTAssertEqual(m["imageFile"] as? String, "photos/phone_20251211_160042.jpg")
        XCTAssertEqual(m["offsetSec"] as? Int, 42)
        XCTAssertEqual(m["context"] as? [String], ["前一句字幕", "后一句字幕"])
    }

    func testDecodeLegacySessionJSONWithoutNewMarkFields() throws {
        let legacyJSON = """
        {
          "ended": true,
          "id": "slegacy",
          "marks": [
            {
              "answer": "答",
              "at": 1765440010000,
              "basis": "课上讲过",
              "error": "",
              "img": false,
              "keywords": ["词"],
              "kind": "answer",
              "mode": "live",
              "more": 0,
              "part": 0,
              "pre": false,
              "question": "问",
              "t": 10
            }
          ],
          "parts": [],
          "pauses": [],
          "startedAt": 1765440000000,
          "title": "旧课"
        }
        """
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .millisecondsSince1970
        let decoded = try dec.decode(ClassSession.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.id, "slegacy")
        XCTAssertEqual(decoded.marks.count, 1)
        XCTAssertNil(decoded.marks[0].imageFile)
        XCTAssertNil(decoded.marks[0].offsetSec)
        XCTAssertNil(decoded.marks[0].context)
    }

    func testFormatNetStamp() {
        XCTAssertEqual(formatNetStamp(0), "00:00")
        XCTAssertEqual(formatNetStamp(59), "00:59")
        XCTAssertEqual(formatNetStamp(60), "01:00")
        XCTAssertEqual(formatNetStamp(3599), "59:59")
        XCTAssertEqual(formatNetStamp(3600), "60:00")
        XCTAssertEqual(formatNetStamp(5712), "95:12")
    }

    func testParseTranscriptLine() {
        let ok1 = parseTranscriptLine("[01:15] 今天讲关键帧节奏")
        XCTAssertEqual(ok1?.sec, 75)
        XCTAssertEqual(ok1?.text, "今天讲关键帧节奏")

        let ok2 = parseTranscriptLine("[95:12] 数组写法是 a[0] + b[1]")
        XCTAssertEqual(ok2?.sec, 5712)
        XCTAssertEqual(ok2?.text, "数组写法是 a[0] + b[1]")

        XCTAssertNil(parseTranscriptLine("没有时间戳"))
        XCTAssertNil(parseTranscriptLine("[01:60] 秒数越界"))
        XCTAssertNil(parseTranscriptLine("[ab:12] 非数字"))
        XCTAssertNil(parseTranscriptLine("[01:15]   "))
    }

    func testWallDateForNetSecondsAndInverse() throws {
        let t0 = Date(timeIntervalSince1970: 1_765_440_000)

        // 单段
        let single = ClassSession(
            id: "s_single",
            title: "单段",
            startedAt: t0,
            parts: [SessionPart(idx: 0, startedAt: t0, endedAt: t0.addingTimeInterval(600), file: "p1.m4a", bytes: 100)]
        )
        let dSingle = try XCTUnwrap(wallDate(forNetSeconds: 125, session: single))
        XCTAssertEqual(dSingle.timeIntervalSince(t0), 125, accuracy: 1.0)

        // 含一次暂停的两段：第 1 段 [0, 600]，暂停 [600, 1200]，第 2 段 [1200, 1800]
        let twoParts = ClassSession(
            id: "s_two",
            title: "两段",
            startedAt: t0,
            parts: [
                SessionPart(idx: 0, startedAt: t0, endedAt: t0.addingTimeInterval(600), file: "p1.m4a", bytes: 100),
                SessionPart(idx: 1, startedAt: t0.addingTimeInterval(1200), endedAt: t0.addingTimeInterval(1800), file: "p2.m4a", bytes: 100),
            ],
            pauses: [SessionPause(at: t0.addingTimeInterval(600), until: t0.addingTimeInterval(1200))]
        )
        let d1 = try XCTUnwrap(wallDate(forNetSeconds: 300, session: twoParts))
        XCTAssertEqual(d1.timeIntervalSince(t0), 300, accuracy: 1.0)

        let d2 = try XCTUnwrap(wallDate(forNetSeconds: 750, session: twoParts))
        XCTAssertEqual(d2.timeIntervalSince(t0), 1350, accuracy: 1.0)

        // 超过最后一段：按最后一段结束往后延伸
        let dAfter = try XCTUnwrap(wallDate(forNetSeconds: 1300, session: twoParts))
        XCTAssertEqual(dAfter.timeIntervalSince(t0), 1900, accuracy: 1.0)

        // 与 sessionElapsedSeconds 互为反函数（±1 秒）
        let openSession = ClassSession(
            id: "s_open",
            title: "进行中",
            startedAt: t0,
            parts: [
                SessionPart(idx: 0, startedAt: t0, endedAt: t0.addingTimeInterval(600), file: "p1.m4a", bytes: 100),
                SessionPart(idx: 1, startedAt: t0.addingTimeInterval(1200), endedAt: nil, file: "p2.m4a", bytes: 100),
            ],
            pauses: [SessionPause(at: t0.addingTimeInterval(600), until: t0.addingTimeInterval(1200))]
        )
        for sampleWall in [t0.addingTimeInterval(1500), t0.addingTimeInterval(2100)] {
            let net = sessionElapsedSeconds(openSession, now: sampleWall)
            let restored = try XCTUnwrap(wallDate(forNetSeconds: net, session: openSession))
            XCTAssertEqual(restored.timeIntervalSince(sampleWall), 0, accuracy: 1.0)
        }
    }

    func testPinyinMatcherUpdateNamesHotReloadAndCooldownPrune() {
        var matcher = PinyinMatcher(names: ["张三", "李四"], stableFor: 0.6, cooldown: 20)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        XCTAssertEqual(matcher.feed(key: "1:1", text: "请张三回答", fin: true, now: t0), "张三")
        XCTAssertEqual(matcher.feed(key: "1:2", text: "请李四回答", fin: true, now: t0), "李四")

        // 删掉李四，加入王五；张三保留冷却，李四冷却清除，王五立刻生效
        matcher.updateNames(["张三", "王五"])
        XCTAssertNil(matcher.feed(key: "1:3", text: "张三再说一下", fin: true, now: t0.addingTimeInterval(5)))
        XCTAssertEqual(matcher.feed(key: "1:4", text: "请王五起来回答", fin: true, now: t0.addingTimeInterval(5)), "王五")

        // 再把李四加回来，原冷却已清掉可立即命中
        matcher.updateNames(["张三", "王五", "李四"])
        XCTAssertEqual(matcher.feed(key: "1:5", text: "李四来说说", fin: true, now: t0.addingTimeInterval(6)), "李四")
    }

    // MARK: - SessionPart.writeFailed 编解码

    func testLegacySessionJSONWithoutWriteFailedDecodesAsFalse() throws {
        let json = """
        {
          "id": "s_legacy",
          "title": "高等数学",
          "startedAt": 1765440000000,
          "parts": [
            {
              "idx": 0,
              "startedAt": 1765440000000,
              "endedAt": 1765440600000,
              "file": "p1.m4a",
              "bytes": 12345
            }
          ],
          "marks": [],
          "pauses": [],
          "ended": true
        }
        """
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .millisecondsSince1970
        let decoded = try dec.decode(ClassSession.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.title, "高等数学")
        XCTAssertEqual(decoded.parts.count, 1)
        XCTAssertEqual(decoded.parts[0].bytes, 12345)
        XCTAssertNil(decoded.parts[0].writeFailed)
        XCTAssertFalse(decoded.parts[0].writeFailed == true)
    }

    func testSessionPartWriteFailedRoundTrip() throws {
        let t0 = Date(timeIntervalSince1970: 1_765_440_000)
        let session = ClassSession(
            id: "s_wf",
            title: "高等数学",
            startedAt: t0,
            parts: [
                SessionPart(idx: 0, startedAt: t0, endedAt: t0.addingTimeInterval(600), file: "p1.m4a", bytes: 1000),
                SessionPart(idx: 1, startedAt: t0.addingTimeInterval(600), endedAt: t0.addingTimeInterval(900), file: "p2.m4a", bytes: 2000, writeFailed: false),
                SessionPart(idx: 2, startedAt: t0.addingTimeInterval(900), endedAt: t0.addingTimeInterval(1200), file: "p3.m4a", bytes: 0, writeFailed: true),
            ],
            ended: true
        )

        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .millisecondsSince1970
        let data = try enc.encode(session)

        let obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rawParts = try XCTUnwrap(obj["parts"] as? [[String: Any]])
        XCTAssertEqual(rawParts.count, 3)
        XCTAssertNil(rawParts[0]["writeFailed"])
        XCTAssertEqual(rawParts[1]["writeFailed"] as? Bool, false)
        XCTAssertEqual(rawParts[2]["writeFailed"] as? Bool, true)

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .millisecondsSince1970
        let decoded = try dec.decode(ClassSession.self, from: data)
        XCTAssertEqual(decoded, session)
        XCTAssertNil(decoded.parts[0].writeFailed)
        XCTAssertEqual(decoded.parts[1].writeFailed, false)
        XCTAssertEqual(decoded.parts[2].writeFailed, true)
    }
}
