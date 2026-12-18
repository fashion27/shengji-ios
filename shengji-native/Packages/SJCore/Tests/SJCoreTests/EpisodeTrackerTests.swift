import Foundation
import XCTest
@testable import SJCore

final class EpisodeTrackerTests: XCTestCase {
    private let question = "为什么要使用长镜头？"

    func testSyntheticUtterances() throws {
        struct Example: Decodable { let text: String; let kind: String }
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/round_cases.json")
        let examples = try JSONDecoder().decode([Example].self, from: Data(contentsOf: url))
        XCTAssertGreaterThanOrEqual(examples.count, 20)
        for e in examples { XCTAssertEqual(EpisodeRules.classify(e.text).rawValue, e.kind, e.text) }
    }

    func testNoRepeatedSpeculationAcrossNudgesAndDuplicateIDs() {
        var t = EpisodeTracker()
        XCTAssertTrue(t.observe(key: "a", text: question, final: true, atMs: 0))
        for (i, line) in ["还有呢？", "下一位同学呢？", question, "有谁再补充一下？"].enumerated() {
            XCTAssertFalse(t.observe(key: String(i), text: line, final: true, atMs: Int64(i + 1) * 25_000))
            XCTAssertEqual(t.current?.key, "a")
        }
        XCTAssertEqual(t.current?.text, question)
        XCTAssertEqual(t.openedCount, 1)
        XCTAssertFalse(t.expire(atMs: 159_999))
        XCTAssertTrue(t.expire(atMs: 160_000))
        XCTAssertNil(t.current)
    }

    func testLongInteractionStillSuppliesOriginalQuestionAfterDraftExpiry() {
        var t = EpisodeTracker()
        t.observe(key: "q", text: question, final: true, atMs: 0)
        t.observe(key: "b", text: "说得很好。", final: true, atMs: 34_000)
        t.observe(key: "c", text: "下一位同学呢？", final: true, atMs: 68_000)
        t.signal(atMs: 99_000)
        let tx = answerWindow(sentences: [], nowMs: 99_000, outlineUpto: nil,
                              anchor: t.current?.text, anchorAtMs: t.current?.atMs,
                              more: 0, focusEnabled: true)
        XCTAssertEqual(tx.front, "【本回合原问题】" + question + "\n")
        XCTAssertEqual(t.openedCount, 1)
    }

    func testCorrectionOfPriorEvidenceOrSourceRetraction() {
        for (key, edit) in [("n","每秒48帧。"),("n",""),("q","")] {
            var t = EpisodeTracker()
            t.observe(key: "n", text: "每秒24帧。", final: true, atMs: 0)
            XCTAssertTrue(t.observe(key: "q", text: "这个效果怎么做？", final: true, atMs: 1000))
            XCTAssertTrue(t.current?.text.contains("24") == true)
            XCTAssertFalse(t.observe(key: key, text: edit, final: false, atMs: 1500))
            XCTAssertNil(t.current)
        }
    }

    func testSameKeyCorrectionAndNewQuestionNeverInheritOldAnswer() {
        var t = EpisodeTracker()
        t.observe(key: "q", text: question, final: true, atMs: 0)
        XCTAssertTrue(t.observe(key: "q", text: "如何理解景深？", final: true, atMs: 300))
        XCTAssertEqual(t.current?.text, "如何理解景深？")
        XCTAssertFalse(t.observe(key: "r", text: "光圈呢？", final: true, atMs: 600))
        XCTAssertNil(t.current)
        t.signal(atMs: 900)
        XCTAssertEqual(t.current?.text, "光圈呢？")
        XCTAssertTrue(t.observe(key: "s", text: "还有什么方法能让画面更平稳？", final: true, atMs: 1100))
        XCTAssertEqual(t.current?.key, "s")
    }

    func testWeakCandidateOpensOnlyOnceWithinFortyFiveSeconds() {
        for delay: Int64 in [45_000, 45_001] {
            var t = EpisodeTracker()
            XCTAssertFalse(t.observe(key: "a", text: "景深呢？", final: true, atMs: 0))
            XCTAssertNil(t.current)
            XCTAssertEqual(t.observe(key: "b", text: "谁来回答？", final: true, atMs: delay), delay == 45_000)
            XCTAssertFalse(t.observe(key: "c", text: "还有呢？", final: true, atMs: delay + 10))
            XCTAssertEqual(t.openedCount, delay == 45_000 ? 1 : 0)
        }
    }

    func testExcludedAndInterimTextCannotOpenOrResurrect() {
        var t = EpisodeTracker()
        XCTAssertFalse(t.observe(key: "q", text: question, final: false, atMs: 10))
        XCTAssertFalse(t.observe(key: "q", text: question, final: true, atMs: 100, excluded: true))
        t.signal(atMs: 200)
        XCTAssertNil(t.current)
        XCTAssertTrue(t.observe(key: "ok", text: question, final: true, atMs: 500))
        t.reset()
        t.signal(atMs: 600)
        XCTAssertNil(t.current)
        XCTAssertEqual(t.openedCount, 1)
    }

    func testAutomaticLimitSurvivesResets() {
        var t = EpisodeTracker()
        for i in 0..<16 {
            let opened = t.observe(key: String(i), text: question, final: true, atMs: Int64(i * 30_000))
            XCTAssertEqual(opened, i < 15)
            t.reset()
        }
        XCTAssertEqual(t.openedCount, 15)
        XCTAssertEqual(ClassroomConstants.preMax, 60)
        XCTAssertEqual(ClassroomConstants.preGapSec, 30)
    }

    func testClassLastingTwoHoursKeepsManualAnchorAfterAutomaticCap() {
        var tracker = EpisodeTracker()
        var starts = 0
        for n in 0..<120 {
            let t = Int64(n) * 60_000
            let text = "如何计算镜头\(n)的时长？"
            if tracker.observe(key: "q\(n)", text: text, final: true, atMs: t) { starts += 1 }
            XCTAssertEqual(tracker.current?.text, text)
            XCTAssertEqual(tracker.openedCount, min(n + 1, 15))
        }
        XCTAssertEqual(starts, 15)
        let t: Int64 = 7_200_000
        XCTAssertFalse(tracker.observe(key: "short", text: "焦距呢", final: true, atMs: t))
        XCTAssertNil(tracker.current)
        XCTAssertFalse(tracker.observe(key: "call", text: "谁再补充一下？", final: true, atMs: t + 45_000))
        XCTAssertEqual(tracker.current?.text, "焦距呢")
        let body = answerWindow(sentences: [], nowMs: t + 45_001, outlineUpto: nil,
                                anchor: tracker.current?.text, anchorAtMs: tracker.current?.atMs,
                                more: 0, focusEnabled: true)
        XCTAssertEqual(body.front, "【本回合原问题】焦距呢\n")
        XCTAssertEqual(tracker.openedCount, 15)
    }

    func testSameKeyAppendedPromptConfirmsOnceAndRepeatedPacketDoesNotExtendIdleTimer() {
        var t = EpisodeTracker()
        XCTAssertFalse(t.observe(key: "q", text: "光圈呢？", final: true, atMs: 0))
        let joined = "光圈呢？谁来回答？"
        XCTAssertFalse(t.observe(key: "q", text: joined, final: false, atMs: 100))
        XCTAssertTrue(t.observe(key: "q", text: joined, final: true, atMs: 300))
        XCTAssertEqual(t.current?.text, "光圈呢？")
        XCTAssertFalse(t.observe(key: "q", text: joined, final: true, atMs: 30_000))
        XCTAssertEqual(t.openedCount, 1)
        XCTAssertTrue(t.expire(atMs: 60_300))
    }

    func testLateCorrectionOfSupersededQuestionCannotReplaceNewSubject() {
        var t = EpisodeTracker()
        XCTAssertTrue(t.observe(key: "a", text: question, final: true, atMs: 0))
        XCTAssertTrue(t.observe(key: "b", text: "如何理解景深？", final: true, atMs: 600))
        for fin in [false, true] {
            XCTAssertFalse(t.observe(key: "a", text: "为什么使用短镜头？", final: fin, atMs: 900))
            XCTAssertEqual(t.current?.key, "b")
        }
        XCTAssertTrue(t.observe(key: "b", text: "请解释曝光时间。", final: true, atMs: 1200))
        XCTAssertEqual(t.current?.text, "请解释曝光时间。")
    }

    func testNewQuantitiesInvalidateButGroupNumbersDoNotReplaceQuestion() {
        var t = EpisodeTracker()
        t.observe(key: "n", text: "每秒24帧。", final: true, atMs: 10)
        XCTAssertTrue(t.observe(key: "a", text: "这个效果怎么做？", final: true, atMs: 100))
        XCTAssertFalse(t.observe(key: "g", text: "第2组请回答。", final: true, atMs: 200))
        XCTAssertEqual(t.current?.key, "a")
        XCTAssertFalse(t.observe(key: "b", text: "每秒48帧。", final: true, atMs: 300))
        XCTAssertNil(t.current)
        XCTAssertTrue(t.observe(key: "c", text: "这个效果怎么做？", final: true, atMs: 400))
        XCTAssertEqual(t.current?.text, "每秒48帧。 这个效果怎么做？")
    }

    func testShortFollowupWithoutQuestionMarkRequiresFreshInteraction() {
        var t = EpisodeTracker()
        t.observe(key: "old", text: question, final: true, atMs: 0)
        XCTAssertFalse(t.observe(key: "b", text: "那焦距呢", final: true, atMs: 100))
        XCTAssertNil(t.current)
        XCTAssertFalse(t.observe(key: "a", text: "怎么可能？", final: true, atMs: 110))
        XCTAssertNil(t.current)
        XCTAssertTrue(t.observe(key: "n", text: "下一位同学来回答一下。", final: true, atMs: 150))
        XCTAssertEqual(t.current?.text, "那焦距呢")
    }

    func testRepeatedQuestionWithOverlappingNamesDoesNotOpenAnotherRound() {
        var t = EpisodeTracker()
        let names = ["小", "小明"]
        XCTAssertTrue(t.observe(key: "a", text: question, final: true, atMs: 0, names: names))
        XCTAssertFalse(t.observe(key: "b", text: "小明，" + question, final: true, atMs: 100, names: names))
        XCTAssertEqual(t.openedCount, 1)
        XCTAssertEqual(t.current?.key, "a")
    }
}
