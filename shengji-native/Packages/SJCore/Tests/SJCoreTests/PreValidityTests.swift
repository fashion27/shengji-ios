import Foundation
import XCTest
@testable import SJCore

final class PreValidityTests: XCTestCase {
    private let source = "3:1:7"
    private let names = ["小明"]
    private let question = "为什么要使用长镜头？"

    func testRetractionAndRewriteApplyOnlyToOriginalKey() {
        let job = PreValidity(key: source, text: question)
        XCTAssertFalse(job.invalidated(by: "", key: "4:1:7", names: names))
        XCTAssertTrue(job.invalidated(by: "", key: source, names: names))
        XCTAssertTrue(job.invalidated(by: "   ", key: source, names: names))
        XCTAssertTrue(job.invalidated(by: "这个地方只看声音。", key: source, names: names))
        XCTAssertFalse(job.invalidated(by: "为什么要使用长镜头。", key: source, names: names))
        XCTAssertFalse(job.invalidated(by: question + "请回答。", key: source, names: names))
    }

    func testChangedQuestionAndPromptAreDistinct() {
        let job = PreValidity(key: source, text: question)
        for line in ["更正一下，看下一个例子。", "我说错了。", "不是问镜头，而是问声音。",
                     "请比较这两种剪辑。", "如何理解景深？", "光圈呢？"] {
            XCTAssertTrue(job.invalidated(by: line, key: "3:1:8", names: names), line)
        }
        for line in ["小明，你来说说看。", "你怎么看？", "小明，回答一下这个问题。", "小明的作业。", question] {
            XCTAssertFalse(job.invalidated(by: line, key: "3:1:8", names: names), line)
        }
        let partial = PreValidity(key: source, text: "小明")
        XCTAssertFalse(partial.invalidated(by: "小明，回答一下。", key: source, names: names))
        XCTAssertTrue(partial.invalidated(by: "小明，为什么声音变了？", key: source, names: names))
    }

    func testEmptyFinalAndInterimRestartNameStability() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        for fin in [false, true] {
            var matcher = PinyinMatcher(names: names, stableFor: 0.6)
            XCTAssertNil(matcher.feed(key: source, text: "小明", fin: false, now: now))
            XCTAssertNil(matcher.feed(key: source, text: "", fin: fin, now: now.addingTimeInterval(0.5)))
            XCTAssertNil(matcher.feed(key: source, text: "小明", fin: false, now: now.addingTimeInterval(0.7)))
            XCTAssertEqual(matcher.feed(key: source, text: "小明", fin: true, now: now.addingTimeInterval(0.8)), "小明")
        }
    }

    func testNameTriggeredPreTracksQuestionAndNumericEvidence() {
        let lines = [
            TranscriptSentence(seq: 1, text: "旧句", atMs: 39_999, fin: true),
            TranscriptSentence(seq: 2, text: "每秒24帧", atMs: 40_000, fin: true),
            TranscriptSentence(seq: 3, text: question, atMs: 70_000, fin: false),
            TranscriptSentence(seq: 4, text: "", atMs: 95_000, fin: true),
            TranscriptSentence(seq: 5, text: "小明", atMs: 99_000, fin: false)
        ]
        let index = ["old": 0, "rate": 1, "question": 2, "empty": 3, source: 4]
        let pre = PreValidity(key: source, text: "小明", sentences: lines,
                              indexByKey: index, nowMs: 100_000)
        XCTAssertTrue(pre.invalidated(by: "每秒48帧", key: "rate", names: names))
        XCTAssertTrue(pre.invalidated(by: "", key: "question", names: names))
        XCTAssertTrue(pre.invalidated(by: "小明", key: "question", names: names))
        XCTAssertFalse(pre.invalidated(by: "每秒 24 帧。", key: "rate", names: names))
        XCTAssertFalse(pre.invalidated(by: question + "请回答。", key: "question", names: names))
        XCTAssertFalse(pre.invalidated(by: "小明，回答一下。", key: source, names: names))
        for key in ["old", "empty", "4:1:7"] {
            XCTAssertFalse(pre.invalidated(by: "", key: key, names: names))
        }
    }

    func testDecimalAndDifferentKeyQuantities() {
        let job = PreValidity(key: source, text: question, evidence: ["rate": "每秒24帧。", "time": "2.4秒。"])
        XCTAssertTrue(job.invalidated(by: "24秒。", key: "time", names: names))
        XCTAssertFalse(job.invalidated(by: "2.4 秒.", key: "time", names: names))
        for text in ["每秒48帧。", "二十四毫米。", "改用12秒。", "参数为0.5。", "A=24，B=48", "频率为60赫兹。"] {
            XCTAssertTrue(job.invalidated(by: text, key: "different", names: names), text)
        }
        for text in ["每秒24帧。", "帧率为24帧。", "2.4秒。", "第2组请回答。", "翻到第8页。", "编号32。",
                     String(repeating: "9", count: 4_000)] {
            XCTAssertFalse(job.invalidated(by: text, key: "different", names: names), text)
        }
    }

    func testPromptAndAsideStaySeparateFromNewQuestion() {
        let job = PreValidity(key: source, text: question)
        for text in ["请大家看一下。", "请看这张图。", "这叫什么来着？", "怎么行呢？",
                     "你们都明白了吗？", "你认为呢？", "有谁再补充一下？"] {
            XCTAssertFalse(job.invalidated(by: text, key: "new", names: names), text)
        }
        for text in ["色温呢", "光圈？", "还有什么方法能提高对比度？", "请大家更正一下。", "请看这幅图，为什么景深浅？"] {
            XCTAssertTrue(job.invalidated(by: text, key: "new", names: names), text)
        }
    }

    func testExcludedTextOnlyInvalidatesExistingEvidence() {
        let job = PreValidity(key: source, text: question, evidence: ["rate": "每秒24帧。"])
        XCTAssertFalse(job.invalidated(by: "改用每秒48帧？", key: "film", names: names, excluded: true))
        XCTAssertTrue(job.invalidated(by: question, key: source, names: names, excluded: true))
        XCTAssertTrue(job.invalidated(by: "每秒24帧。", key: "rate", names: names, excluded: true))
    }

    func testRetractedGateAllowsCorrectedFinalOnce() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var matcher = PinyinMatcher(names: names, stableFor: 0.6, cooldown: 20)
        XCTAssertNil(matcher.feed(key: source, text: "小明", fin: false, now: now))
        XCTAssertEqual(matcher.feed(key: source, text: "小明", fin: false, now: now.addingTimeInterval(1)), "小明")
        matcher.retractPendingGate(key: source, name: "小明")
        XCTAssertNil(matcher.feed(key: source, text: "", fin: false, now: now.addingTimeInterval(2)))
        XCTAssertNil(matcher.feed(key: source, text: "小明", fin: false, now: now.addingTimeInterval(3)))
        XCTAssertEqual(matcher.feed(key: source, text: "小明", fin: true, now: now.addingTimeInterval(3.1)), "小明")
        XCTAssertNil(matcher.feed(key: source, text: "小明", fin: true, now: now.addingTimeInterval(25)))
    }
}

final class MarkPositionTests: XCTestCase {
    func testAnswerArrivingAfterSplitStillPointsToTriggerPart() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        func at(_ offset: Double) -> Date { start.addingTimeInterval(offset) }
        var session = ClassSession(id: "test", title: "", startedAt: start)
        XCTAssertNil(session.markPosition(at: start))
        session.parts = [
            SessionPart(idx: 0, startedAt: start, endedAt: at(30), file: "a.m4a"),
            SessionPart(idx: 1, startedAt: at(30), endedAt: at(44), file: "b.m4a"),
            SessionPart(idx: 2, startedAt: at(80), file: "c.m4a")
        ]
        let cases: [(Double, Int, Int)] = [
            (0, 0, 0), (29.9, 0, 29), (30, 1, 0), (41.6, 1, 11),
            (43.9, 1, 13), (80, 2, 0), (88.3, 2, 8)
        ]
        for time in [-1.0, 44.0, 60.0, 79.9] {
            XCTAssertNil(session.markPosition(at: at(time)))
        }
        for (time, part, seconds) in cases {
            let position = session.markPosition(at: at(time))
            XCTAssertEqual(position?.part, part)
            XCTAssertEqual(position?.t, seconds)
        }
    }
}
