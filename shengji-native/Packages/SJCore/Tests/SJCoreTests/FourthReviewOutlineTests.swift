import XCTest
@testable import SJCore

/// 四审 F13 / B05 / F08：分片按原文区间记账、门槛按正文字数、照片失效给具体原因
final class FourthReviewOutlineTests: XCTestCase {
    /// 按控制器的做法循环：待整理 = 原文剩余部分，分批、记账，直到发完。返回每批实际发出的正文
    private func drain(_ full: String, maxRounds: Int = 10) -> [String] {
        var sent = 0
        var chunks: [String] = []
        for _ in 0..<maxRounds {
            let rest = outlineRemainder(full: full, sent: sent)
            if rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { break }
            var pending = ["k": OutlineLine(key: "k", seq: 1, atMs: 0, text: rest, movie: false)]
            let batch = outlineBatch(pending: Array(pending.values), t0Ms: 0, newestFirst: false)
            XCTAssertEqual(batch.lines.count, 1)
            let row = batch.text.components(separatedBy: "\n").last ?? ""
            chunks.append(String(row.drop(while: { $0 != " " }).dropFirst()))
            outlineCommit(pending: &pending, sent: batch)
            guard let n = batch.parts["k"] else { break }
            guard let next = outlinePartialAdvance(full: full, prev: sent, sentText: rest, n: n) else {
                XCTFail("进度对不上")
                break
            }
            XCTAssertGreaterThan(next, sent, "进度必须前进")
            // 记账后留在待整理里的，正好是原文剩下的部分（去掉开头空白）
            XCTAssertEqual(pending["k"]?.text.trimmingCharacters(in: .whitespaces),
                           outlineRemainder(full: full, sent: next).trimmingCharacters(in: .whitespaces))
            sent = next
        }
        return chunks
    }

    func testSpaceAtSplitBoundaryKeepsProgressMoving() {
        let full = String(repeating: "甲", count: 5996) + " " + String(repeating: "乙", count: 5996)
            + String(repeating: "丙", count: 40)
        let chunks = drain(full)
        XCTAssertGreaterThanOrEqual(chunks.count, 2)
        // 每个有效片段只出现一次：拼起来正好是原文（去空白）
        XCTAssertEqual(chunks.joined().filter { !$0.isWhitespace }, full.filter { !$0.isWhitespace })
    }

    func testLongSentenceWithoutSpaces() {
        let full = String(repeating: "甲", count: 6500)
        let chunks = drain(full)
        XCTAssertEqual(chunks.joined(), full)
    }

    func testRewrittenSentenceRestarts() {
        XCTAssertNil(outlinePartialAdvance(full: "甲乙丙丁", prev: 2, sentText: "乙丙丁", n: 1))
        XCTAssertEqual(outlinePartialAdvance(full: "甲乙 丙丁", prev: 2, sentText: " 丙丁", n: 1), 4)
        XCTAssertEqual(outlineRemainder(full: "甲乙 丙丁", sent: 4), "丁")
    }

    /// B05：插补说明和前缀不算正文
    func testBackfillNoteDoesNotCountAsContent() {
        let old = OutlineLine(key: "a", seq: 1, atMs: 0, text: "好的", movie: false)
        let batch = outlineBatch(pending: [old], t0Ms: 0, newestFirst: true, latestMergedAtMs: 60_000)
        XCTAssertTrue(batch.backfill)
        XCTAssertGreaterThanOrEqual(batch.text.count, 40)
        XCTAssertEqual(batch.content, 2)
    }

    /// F08：照片不能用时给出具体原因，题目变了和过期分开
    func testPhotoUnusableReason() {
        let scope = AnswerPhotoPolicy.Scope(lesson: "L", capture: 1, consent: UUID())
        let t0 = Date(timeIntervalSince1970: 1_000)
        var policy = AnswerPhotoPolicy(scope: scope, capturedAt: t0)
        policy.reserve(for: "k1", evidence: PreValidity(key: "k1", text: "看屏幕上这张图", evidence: [:]))
        XCTAssertNil(policy.unusableReason(in: scope, now: t0.addingTimeInterval(5), question: "k1"))
        XCTAssertEqual(policy.unusableReason(in: scope, now: t0.addingTimeInterval(5), question: "k2"), .question)
        XCTAssertEqual(policy.unusableReason(in: scope, now: t0.addingTimeInterval(700), question: "k1"), .expired)
        let other = AnswerPhotoPolicy.Scope(lesson: "L", capture: 2, consent: UUID())
        XCTAssertEqual(policy.unusableReason(in: other, now: t0.addingTimeInterval(5), question: "k1"), .scope)
        XCTAssertFalse(policy.usable(in: scope, now: t0.addingTimeInterval(5), question: "k2"))
    }
}

/// 三个取舍：单字保留、分片不让单字落单、语气词不算；已整理内容的更正写法
final class TradeoffOutlineTests: XCTestCase {
    func testMeaningfulKeepsSingleCharButDropsFillers() {
        XCTAssertEqual(outlineMeaningful("对。"), 1)
        XCTAssertEqual(outlineMeaningful("嗯。"), 0)
        XCTAssertEqual(outlineMeaningful("啊啊，哦"), 0)
        XCTAssertEqual(outlineMeaningful("好吧"), 2)
        let single = OutlineLine(key: "a", seq: 1, atMs: 0, text: "对", movie: false)
        XCTAssertEqual(outlineBatch(pending: [single], t0Ms: 0, newestFirst: false).content, 1)
    }

    func testSplitDoesNotLeaveSingleMeaningfulChar() {
        // 4 字前缀 “[0] ” + 5996 字正好放满；第 5997 个字会单独落下
        let full = String(repeating: "甲", count: 5996) + "乙"
        let line = OutlineLine(key: "k", seq: 1, atMs: 0, text: full, movie: false)
        let batch = outlineBatch(pending: [line], t0Ms: 0, newestFirst: false)
        let n = try! XCTUnwrap(batch.parts["k"])
        XCTAssertGreaterThanOrEqual(outlineMeaningful(outlineRemainder(full: full, sent: n)), 2)
    }

    func testFixText() {
        let fixes = [OutlineFix(key: "b", atMs: 180_000, old: "宽度是800", new: ""),
                     OutlineFix(key: "a", atMs: 60_000, old: "宽度是800", new: "宽度是600")]
        let text = outlineFixText(fixes, t0Ms: 0)
        XCTAssertEqual(text, outlineFixNote + "\n【更正】[1] “宽度是800”改为“宽度是600”\n【更正】[3] “宽度是800”这句已撤回")
        XCTAssertEqual(outlineFixText([], t0Ms: 0), "")
    }
}
