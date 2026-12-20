import Foundation
import XCTest
@testable import SJCore

// Astra 第五轮审查附带的 SJCore 回归（按修复后的行为断言）
final class FifthReviewTests: XCTestCase {
    func testBooleanIsNotMilliseconds() {
        for raw in [#"{"done":true,"ms":false}"#, #"{"done":1}"#,
                    #"{"s":"llm","partial":0}"#, #"{"e":"error","fatal":1}"#] {
            XCTAssertEqual(AskStreamEvent.parse(line: raw), .corrupt, raw)
        }
        XCTAssertEqual(AskStreamEvent.parse(line: #"{"done":true,"ms":0}"#), .done(ms: 0))
    }

    func testNewConstraintAcrossLongPrefix() {
        XCTAssertTrue(PreValidity.revisionChangesQuestion(
            old: "分析这段只从背景音乐", new: "分析这段只从背景音乐角度分析。"))
    }

    func testQuantityBeyondShortUnitTable() {
        for suffix in ["三克", "五公斤", "三吨"] {
            XCTAssertTrue(PreValidity.revisionChangesQuestion(
                old: "样品质量为", new: "样品质量为" + suffix + "时如何计算？"), suffix)
        }
        XCTAssertFalse(PreValidity.revisionChangesQuestion(old: "质量为3千克", new: "质量为3千克。"))
    }

    func testUndecodableLastRow() throws {
        let base = SessionOutline(text: "0-1｜主题｜内容", at: Date(), upto: 1, journalSeq: 1)
        let raw = #"{"v":1,"seq":2,"op":"put","line":42}"#
        let ledger = try XCTUnwrap(OutlineLedger.replay([raw], base: base))
        XCTAssertFalse(ledger.trusted)
        XCTAssertEqual(ledger.journalSeq, 1)
        XCTAssertEqual(ledger.maxJournalSeq, 2)
    }

    func testTruncatedTailAfterSnapshot() throws {
        let base = SessionOutline(text: "", at: Date(), upto: 1, journalSeq: 1)
        let ledger = try XCTUnwrap(OutlineLedger.replay([#"{"v":1,"seq":2,"op":"put""#], base: base))
        XCTAssertFalse(ledger.trusted)
        XCTAssertEqual(ledger.journalSeq, 1)
    }

    func testLegacyRevisionStillWins() throws {
        let original = OutlineLine(key: "k", seq: 1, atMs: 10, text: "A", movie: false)
        var changed = original
        changed.text = "B"
        let base = SessionOutline(text: "", at: Date(), upto: 0, pending: [original])
        let row = String(decoding: try JSONEncoder().encode(OutlineJournalEntry.put(changed)), as: UTF8.self)
        let ledger = try XCTUnwrap(OutlineLedger.replay([row], base: base))
        XCTAssertTrue(ledger.migratedLegacy)
        XCTAssertEqual(ledger.pending["k"], changed)
    }

    func testEqualLengthIsNotProofOfSuffix() {
        XCTAssertNil(outlinePartialAdvance(full: "甲乙丙丁", prev: 2, sentText: "戊己", n: 1))
        XCTAssertNil(outlinePartialAdvance(full: "甲乙丙丁", prev: 2, sentText: "丙丁", n: 3))
        XCTAssertEqual(outlinePartialAdvance(full: "甲乙 丙丁", prev: 2, sentText: " 丙丁", n: 1), 4)
    }

    func testSingleMeaningfulTailWithPunctuation() throws {
        let full = String(repeating: "甲", count: 5996) + "对。"
        let s = OutlineLine(key: "k", seq: 1, atMs: 0, text: full, movie: false)
        let b = outlineBatch(pending: [s], t0Ms: 0, newestFirst: false)
        let n = try XCTUnwrap(b.parts["k"])
        XCTAssertGreaterThanOrEqual(outlineMeaningful(outlineRemainder(full: full, sent: n)), 2)
        XCTAssertEqual(outlineMeaningful("嗯，啊。"), 0)
        XCTAssertEqual(outlineMeaningful("对。"), 1)
    }

    func testWindowCanKeepOnlyAnIrrelevantSuffix() {
        let s = TranscriptSentence(seq: 1, text: "原题是什么？" + String(repeating: "甲", count: 2000),
                                   atMs: 1, fin: false, movie: false)
        let w = answerWindow(sentences: [s], nowMs: 1, outlineUpto: nil, anchor: nil,
                             anchorAtMs: nil, more: 0, focusEnabled: false)
        XCTAssertFalse(w.tail.contains("原题"))
        // 序号集合不等价于整条原文：另给出实际送出的片段（五审 S02）
        XCTAssertTrue(w.evidenceSeqs.contains(1))
        XCTAssertEqual(w.evidenceTexts[1].map { $0.contains("原题") }, false)
    }
}

