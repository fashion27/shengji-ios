import Foundation
import XCTest
@testable import SJCore

/// Astra 第二轮复审（d6329a9）后的修复
final class SecondReviewTests: XCTestCase {
    private func line(_ key: String, _ seq: Int, _ min: Int, _ text: String, movie: Bool = false) -> OutlineLine {
        OutlineLine(key: key, seq: seq, atMs: Int64(min) * 60_000, text: text, movie: movie)
    }

    // M04：同一字幕改了数值、加了否定算换题；只补标点、补完后半句不算
    func testRevisionChangesQuestion() {
        XCTAssertTrue(PreValidity.revisionChangesQuestion(old: "宽度800像素时怎么设置", new: "宽度600像素时怎么设置？"))
        XCTAssertTrue(PreValidity.revisionChangesQuestion(old: "这个要开启吗", new: "这个不要开启吗"))
        XCTAssertTrue(PreValidity.revisionChangesQuestion(old: "宽度800像素", new: ""))
        XCTAssertFalse(PreValidity.revisionChangesQuestion(old: "宽度800像素时怎么设置", new: "宽度800像素时怎么设置？"))
        XCTAssertFalse(PreValidity.revisionChangesQuestion(old: "宽度800像素时", new: "宽度800像素时怎么设置"))
    }

    // M07：发出后被撤回或改写，整份结果作废；新来的无关字幕不影响
    func testOutlineBatchValidity() {
        var pending = ["a": line("a", 1, 1, "第一句内容"), "b": line("b", 2, 2, "第二句内容")]
        let sent = outlineBatch(pending: Array(pending.values), t0Ms: 0, newestFirst: true)
        pending["c"] = line("c", 3, 3, "后来的一句")
        XCTAssertTrue(outlineBatchValid(pending: pending, sent: sent))
        var withdrawn = pending
        withdrawn["a"] = nil
        XCTAssertFalse(outlineBatchValid(pending: withdrawn, sent: sent))
        var revised = pending
        revised["b"]?.text = "第二句改了"
        XCTAssertFalse(outlineBatchValid(pending: revised, sent: sent))
    }

    // M10：新旧混批只给旧句标【补】，说明计入预算；按 Unicode 标量算长度
    func testOutlineBatchMixedBackfill() {
        let pending = [line("old", 1, 2, "第二分钟漏掉的"), line("new", 2, 8, "第八分钟新的")]
        let b = outlineBatch(pending: pending, t0Ms: 0, newestFirst: false, latestMergedAtMs: 5 * 60_000)
        XCTAssertTrue(b.backfill)
        XCTAssertEqual(b.text, outlineBackfillNote + "\n【补】[2] 第二分钟漏掉的\n[8] 第八分钟新的")
        // 全新内容不加说明
        let fresh = outlineBatch(pending: pending, t0Ms: 0, newestFirst: false, latestMergedAtMs: 60_000)
        XCTAssertFalse(fresh.backfill)
        // 满批不超过上限（含说明），中转不会再裁
        let many = (0..<400).map { line("k\($0)", $0, 1, "一二三四五六七八九十😀") }
        let full = outlineBatch(pending: many, t0Ms: 0, newestFirst: false, latestMergedAtMs: 10 * 60_000, maxChars: 600)
        XCTAssertTrue(full.text.hasPrefix(outlineBackfillNote))
        XCTAssertLessThanOrEqual(full.text.unicodeScalars.count, 600)
    }

    // M10：超长单句分片，只销掉发出的部分，后半段留着下一批
    func testOutlineBatchSplitsLongSentence() {
        let long = String(repeating: "很长的一句话", count: 20)  // 120 字
        var pending = ["x": line("x", 1, 1, long)]
        let b = outlineBatch(pending: Array(pending.values), t0Ms: 0, newestFirst: false, maxChars: 50)
        XCTAssertEqual(b.lines.map(\.key), ["x"])
        XCTAssertEqual(b.text.unicodeScalars.count, 50)
        let sent = b.parts["x"]!
        let merged = outlineCommit(pending: &pending, sent: b)
        XCTAssertTrue(merged.isEmpty)
        XCTAssertEqual(pending["x"]?.text, String(long.dropFirst(sent)))
        XCTAssertEqual(pending["x"]?.atMs, 60_000)
    }

    // M08：按身份重放新增、修订、撤回、已整理；坏行跳过；没有流水返回 nil
    func testOutlineLedgerReplay() throws {
        let enc = JSONEncoder()
        var n = 0
        func j(_ e: OutlineJournalEntry) throws -> String {
            var e = e
            n += 1
            e.seq = n      // 三审起流水带连续序号
            return String(decoding: try enc.encode(e), as: UTF8.self)
        }
        let rows = [
            try j(.put(line("r1:1:1:7", 101, 1, "旧积压"))),
            try j(.put(line("r2:1:1:7", 102, 2, "重启后同编号的新句"))),
            try j(.put(line("r2:1:1:8", 103, 3, "相同的话"))),
            try j(.put(line("r2:1:1:9", 104, 4, "相同的话"))),
            try j(.put(line("r2:1:1:10", 105, 5, "后来撤回"))),
            try j(.del("r2:1:1:10")),
            try j(.put(line("r2:1:1:11", 106, 6, "已整理", movie: true))),
            try j(.merged(["r2:1:1:11"], latest: 6 * 60_000)),
            try j(.put(line("r2:1:1:11", 106, 6, "已整理的迟到修订"))),
            "{\"v\":1,\"op\":\"put\",\"line\":{\"key\":",
        ]
        let ledger = try XCTUnwrap(OutlineLedger.replay(rows))
        XCTAssertEqual(Set(ledger.pending.keys), ["r1:1:1:7", "r2:1:1:7", "r2:1:1:8", "r2:1:1:9"])
        XCTAssertEqual(ledger.pending["r1:1:1:7"]?.text, "旧积压")
        XCTAssertEqual(ledger.merged, ["r2:1:1:11"])
        XCTAssertEqual(ledger.latestMergedAtMs, 6 * 60_000)
        XCTAssertEqual(ledger.maxSeq, 106)
        XCTAssertNil(OutlineLedger.replay([]))
        XCTAssertNil(OutlineLedger.replay(["坏行"]))
    }
}

/// Astra 第三轮复审（ea99a5a）后的修复
final class ThirdReviewTests: XCTestCase {
    private func line(_ key: String, _ seq: Int, _ min: Int, _ text: String) -> OutlineLine {
        OutlineLine(key: key, seq: seq, atMs: Int64(min) * 60_000, text: text, movie: false)
    }

    private func entry(_ e: OutlineJournalEntry, _ seq: Int) -> String {
        var e = e
        e.seq = seq
        return String(decoding: try! JSONEncoder().encode(e), as: UTF8.self)
    }

    // R05：对调数值、改单位、改词、在末尾数字后接着说都算换题；只接着说完不算
    func testRevisionStrict() {
        XCTAssertTrue(PreValidity.revisionChangesQuestion(old: "宽度800像素高度600像素怎么设置", new: "宽度600像素高度800像素怎么设置？"))
        XCTAssertTrue(PreValidity.revisionChangesQuestion(old: "时长30秒怎么算", new: "时长30毫秒怎么算"))
        XCTAssertTrue(PreValidity.revisionChangesQuestion(old: "要开启吗", new: "要关闭吗"))
        XCTAssertTrue(PreValidity.revisionChangesQuestion(old: "时长30", new: "时长30秒"))
        XCTAssertTrue(PreValidity.revisionChangesQuestion(old: "宽度8", new: "宽度800"))
        XCTAssertTrue(PreValidity.revisionChangesQuestion(old: "这个参数", new: "这个参数要关闭"))
        XCTAssertFalse(PreValidity.revisionChangesQuestion(old: "宽度800像素时", new: "宽度800像素时怎么设置？"))
        XCTAssertFalse(PreValidity.revisionChangesQuestion(old: "宽度800像素时怎么设置", new: "宽度800像素时怎么设置？"))
    }

    // R11：坏尾行之后追加，新记录独立起行，两次重启都读得到
    func testJournalTailRepair() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("j-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let a = entry(.put(line("a", 1, 1, "第一句")), 1)
        try JournalFile.append(Data((a + "\n").utf8), to: url)
        // 写到一半崩溃（半个汉字、没有换行）
        var half = Data(#"{"v":1,"seq":2,"op":"put","line":{"key":"x","text":"第"#.utf8)
        half.removeLast()
        let fh = try FileHandle(forWritingTo: url)
        _ = try fh.seekToEnd()
        try fh.write(contentsOf: half)
        try fh.close()
        let first = try XCTUnwrap(OutlineLedger.replay(JournalFile.lines(at: url)))
        XCTAssertEqual(Set(first.pending.keys), ["a"])
        XCTAssertEqual(first.journalSeq, 1)
        // 五审 M10：残行在快照之外，丢了什么说不清，标不可信；它的号 2 不再复用
        XCTAssertFalse(first.trusted)
        XCTAssertEqual(first.maxJournalSeq, 2)
        // 控制器恢复后把当前状态写成覆盖到 2 的快照，接着从 3 编号追加 B；再次重启：B 不被坏尾吞掉，残行已被快照覆盖
        let snap = SessionOutline(text: "", at: Date(), upto: 0, pending: Array(first.pending.values),
                                  journalSeq: first.maxJournalSeq)
        let b = entry(.put(line("b", 2, 2, "第二句")), 3)
        try JournalFile.append(Data((b + "\n").utf8), to: url)
        let second = try XCTUnwrap(OutlineLedger.replay(JournalFile.lines(at: url), base: snap))
        XCTAssertEqual(Set(second.pending.keys), ["a", "b"])
        XCTAssertTrue(second.trusted)
        // 完整但缺换行的末行也能读，之后追加照样独立起行
        let c = entry(.del("a"), 4)
        try JournalFile.append(Data(c.utf8), to: url)
        let d = entry(.put(line("d", 3, 3, "第三句")), 5)
        try JournalFile.append(Data((d + "\n").utf8), to: url)
        let third = try XCTUnwrap(OutlineLedger.replay(JournalFile.lines(at: url), base: snap))
        XCTAssertEqual(Set(third.pending.keys), ["b", "d"])
        XCTAssertTrue(third.trusted)
    }

    // R10/R11：从快照出发只重放之后的流水；缺号、未知版本停下并标不可信
    func testLedgerSnapshotAndGaps() {
        let base = SessionOutline(text: "0-5｜引入｜目标", at: Date(), upto: 2, pending: [line("s", 2, 2, "快照里的")],
                                  journalSeq: 2, latestMergedAtMs: 60_000)
        let rows = [entry(.put(line("old", 1, 1, "快照前的")), 1),
                    entry(.merged(["old"], latest: 60_000), 2),
                    entry(.put(line("n", 3, 3, "快照后的")), 3)]
        let ok = OutlineLedger.replay(rows, base: base)!
        XCTAssertEqual(Set(ok.pending.keys), ["s", "n"])
        XCTAssertTrue(ok.trusted)
        XCTAssertEqual(ok.latestMergedAtMs, 60_000)
        XCTAssertEqual(ok.journalSeq, 3)
        // 四审 F12：缺号之后完整的记录照样按身份用上；快照只声明连续用上的 3，新编号从读到的最大 5 之后
        let gap = OutlineLedger.replay(rows + [entry(.put(line("m", 5, 5, "缺号之后")), 5)], base: base)!
        XCTAssertFalse(gap.trusted)
        XCTAssertEqual(gap.pending["m"]?.text, "缺号之后")
        XCTAssertEqual(gap.journalSeq, 3)
        XCTAssertEqual(gap.maxJournalSeq, 5)
        var future = OutlineJournalEntry.put(line("f", 4, 4, "新版本"))
        future.v = 9
        future.seq = 4
        let unknown = OutlineLedger.replay(rows + [String(decoding: try! JSONEncoder().encode(future), as: UTF8.self)], base: base)!
        XCTAssertFalse(unknown.trusted)
        // 快照本身就能恢复（流水全丢）
        XCTAssertEqual(Set(OutlineLedger.replay([], base: base)!.pending.keys), ["s"])
        XCTAssertNil(OutlineLedger.replay([], base: nil))
    }
}
