import XCTest
@testable import SJCore

/// 五审补充：成句判定、分片记账边界、流水坏行定位
final class FifthReviewExtraTests: XCTestCase {
    func testDecimalPointIsNotSentenceEnd() {
        XCTAssertFalse(leadSentenceComplete(splitLead("系数是2.")))
        XCTAssertTrue(leadSentenceComplete(splitLead("系数是2.4。")))
        XCTAssertTrue(leadSentenceComplete(splitLead("It works.")))
        XCTAssertFalse(leadSentenceComplete(splitLead("答案是「甲」")))
        XCTAssertTrue(leadSentenceComplete(splitLead("答案是甲。」")))
        XCTAssertTrue(leadSentenceComplete(splitLead("先说结论。再说原因")))
    }

    func testPartialAdvanceBounds() {
        XCTAssertEqual(outlinePartialAdvance(full: "甲乙丙丁", prev: 2, sentText: "丙丁", n: 2), 4)
        XCTAssertNil(outlinePartialAdvance(full: "甲乙丙丁", prev: 2, sentText: "丙丁", n: 0))
        XCTAssertNil(outlinePartialAdvance(full: "甲乙丙丁", prev: -1, sentText: "甲乙丙丁甲", n: 1))
    }

    func testSmallBudgetDoesNotLeaveSingleChar() throws {
        let body = String(repeating: "甲", count: 21)
        let s = OutlineLine(key: "k", seq: 1, atMs: 0, text: body, movie: false)
        let b = outlineBatch(pending: [s], t0Ms: 0, newestFirst: false, maxChars: 24)
        let n = try XCTUnwrap(b.parts["k"])
        XCTAssertNotEqual(outlineMeaningful(outlineRemainder(full: body, sent: n)), 1)
    }

    func testUnplacedBadRowCoveredByNextContiguousRow() throws {
        let base = SessionOutline(text: "", at: Date(), upto: 0, journalSeq: 2)
        var e = OutlineJournalEntry.del("x")
        e.seq = 3
        let row = String(decoding: try JSONEncoder().encode(e), as: UTF8.self)
        // 读不出序号的残行后面紧跟 3：残行在快照（2）之内，不算缺口
        let ok = try XCTUnwrap(OutlineLedger.replay(["{\"v\":1,\"op", row], base: base))
        XCTAssertTrue(ok.trusted)
        XCTAssertEqual(ok.journalSeq, 3)
        // 残行在最后：说不清丢了什么
        let bad = try XCTUnwrap(OutlineLedger.replay([row, "{\"v\":1,\"op"], base: base))
        XCTAssertFalse(bad.trusted)
    }

    func testSeenKeepsWithdrawnLines() throws {
        let a = OutlineLine(key: "a", seq: 1, atMs: 1000, text: "撤回的句子", movie: false)
        var del = OutlineJournalEntry.del("a")
        del.seq = 3
        let base = SessionOutline(text: "", at: Date(), upto: 0, pending: [a], journalSeq: 1)
        let ledger = try XCTUnwrap(OutlineLedger.replay([String(decoding: try JSONEncoder().encode(del), as: UTF8.self)],
                                                        base: base))
        XCTAssertNil(ledger.pending["a"])
        XCTAssertTrue(ledger.seen.contains(a))
    }

    // 取舍 T01：新提纲里旧说法还原样在，不算改好；旧版存档没有 sent 字段也能读
    func testFixStillInOutline() throws {
        let f = OutlineFix(key: "k", atMs: 0, old: "摩擦系数是 0.2", new: "摩擦系数是 0.25")
        XCTAssertTrue(outlineStillHasOld("5-14｜受力分析｜摩擦系数是0.2；倾角30度", fix: f))
        XCTAssertFalse(outlineStillHasOld("5-14｜受力分析｜摩擦系数是0.25", fix: f))
        // 六审 02：行尾旧值后面接着下一行的分钟数、同一行分号后的数字，都还算找到
        XCTAssertTrue(outlineStillHasOld("5-14｜受力分析｜摩擦系数是0.2\n15-20｜实验｜记录结果", fix: f))
        XCTAssertTrue(outlineStillHasOld("5-14｜受力分析｜摩擦系数是0.2；15个样本", fix: f))
        XCTAssertFalse(outlineStillHasOld("5-14｜受力分析｜摩擦系数是0.25\n15-20｜实验｜记录结果", fix: f))
        XCTAssertFalse(outlineStillHasOld("对", fix: OutlineFix(key: "k", atMs: 0, old: "对", new: "")))
        // 七审 01：旧说法整句跨两个要点（中间是分号）也算找到；分号两边的数字边界照旧
        let w = OutlineFix(key: "w", atMs: 0, old: "宽度600像素，高度400像素", new: "宽度800像素，高度400像素")
        XCTAssertTrue(outlineStillHasOld("10-15｜画布｜宽度600像素；高度400像素", fix: w))
        XCTAssertFalse(outlineStillHasOld("10-15｜画布｜宽度800像素；高度400像素", fix: w))
        let n = OutlineFix(key: "n", atMs: 0, old: "取值0.2", new: "取值0.25")
        XCTAssertFalse(outlineStillHasOld("5-14｜参数｜取值0.2；5个", fix: OutlineFix(key: "x", atMs: 0, old: "取值0.25", new: "")))
        XCTAssertTrue(outlineStillHasOld("5-14｜参数｜取值0.2；5个", fix: n))
        // 八审 02：原话在两个数字之间本来就有分隔符，提纲里改成分号仍算找到旧说法
        let rpm = OutlineFix(key: "rpm", atMs: 0, old: "转速设为600，2分钟后停机", new: "转速设为800，2分钟后停机")
        XCTAssertTrue(outlineStillHasOld("10-15｜设备参数｜转速设为600；2分钟后停机", fix: rpm))
        // 第 2 轮 R2-02：原话两个数字之间是句号或空白，也算分隔；小数点不算
        let stop = OutlineFix(key: "stop", atMs: 0, old: "转速设为600。2分钟后停机。", new: "转速设为800。2分钟后停机。")
        XCTAssertTrue(outlineStillHasOld("10-15｜设备参数｜转速设为600；2分钟后停机", fix: stop))
        XCTAssertTrue(outlineStillHasOld("10-15｜设备参数｜转速设为600。2分钟后停机", fix: stop))
        XCTAssertFalse(outlineStillHasOld("10-15｜设备参数｜转速设为800；2分钟后停机", fix: stop))
        XCTAssertFalse(outlineStillHasOld("10-15｜设备参数｜转速设为6002分钟后停机", fix: stop))
        let gap = OutlineFix(key: "gap", atMs: 0, old: "编号12 3号机停用", new: "编号12 4号机停用")
        XCTAssertTrue(outlineStillHasOld("10-15｜设备｜编号12；3号机停用", fix: gap))
        XCTAssertFalse(outlineStillHasOld("10-15｜设备｜编号123号机停用", fix: gap))
        let dec = OutlineFix(key: "dec", atMs: 0, old: "系数取0.25不变", new: "系数取0.3不变")
        XCTAssertFalse(outlineStillHasOld("5-14｜参数｜系数取0.2；5不变", fix: dec))
        XCTAssertTrue(outlineStillHasOld("5-14｜参数｜系数取0.25不变", fix: dec))
        let old = try JSONDecoder().decode(OutlineFix.self, from: Data(#"{"key":"k","atMs":1,"old":"A","new":"B"}"#.utf8))
        XCTAssertNil(old.sent)
    }

    /// 六审 03：put(A)、del(A) 都被快照覆盖，之后流水有坏行：A 仍在 seen 里，补缺时不复活
    func testCoveredPutStillSeen() throws {
        func row(_ e: OutlineJournalEntry, _ seq: Int) throws -> String {
            var e = e
            e.seq = seq
            return String(decoding: try JSONEncoder().encode(e), as: UTF8.self)
        }
        let a = OutlineLine(key: "a", seq: 1, atMs: 1000, text: "撤回的那句", movie: false)
        let base = SessionOutline(text: "0-1｜T｜B", at: Date(), upto: 2, journalSeq: 3)
        let rows = [try row(.put(a), 1), try row(.del("a"), 2), try row(.merged(["b"], latest: 2000), 4), "{\"v\":1,\"se"]
        let ledger = try XCTUnwrap(OutlineLedger.replay(rows, base: base))
        XCTAssertFalse(ledger.trusted)
        XCTAssertNil(ledger.pending["a"])
        XCTAssertTrue(ledger.seen.contains { $0.text == "撤回的那句" })
    }
}
