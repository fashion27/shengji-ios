import Foundation
import XCTest
@testable import SJCore

/// Astra 审查第一、二批后的修复
final class ReviewFixTests: XCTestCase {
    private let names = ["小明"]

    // 第 5 条：老师给原题加限制，旧备答作废；普通的“就看这里”不算
    func testNewConstraintInvalidatesAnswer() {
        let job = PreValidity(key: "1:1:1", text: "这一段表达了什么主题？")
        for line in ["先不谈主题，就看声音。", "抛开剧情不说，你注意镜头。", "只从光线的角度说一说。", "暂时不考虑配乐。"] {
            XCTAssertTrue(job.invalidated(by: line, key: "1:1:2", names: names), line)
        }
        for line in ["大家就看这个画面。", "小明，你来说说看。", "就看这里。"] {
            XCTAssertFalse(job.invalidated(by: line, key: "1:1:2", names: names), line)
        }
    }

    // 第 4、5 条：题目作废会记一次更正，超时过期不算
    func testCorrectionsCountOnlyInvalidation() {
        var t = EpisodeTracker()
        t.observe(key: "a", text: "为什么要使用长镜头？", final: true, atMs: 0)
        XCTAssertNotNil(t.current)
        XCTAssertEqual(t.corrections, 0)
        t.observe(key: "b", text: "不对，我问的是声音。", final: true, atMs: 5_000)
        XCTAssertEqual(t.corrections, 1)

        var u = EpisodeTracker()
        u.observe(key: "a", text: "为什么要使用长镜头？", final: true, atMs: 0)
        XCTAssertTrue(u.expire(atMs: 120_000))
        XCTAssertEqual(u.corrections, 0)
    }

    // 第 8 条：压缩提纲时【片段】行最后才删
    func testOutlineTrimKeepsClipLines() {
        let filler = String(repeating: "讲", count: 60)
        var raw = "【片段】0-5｜站台等人｜车来了人没来\n"
        for i in 1...20 { raw += "\(i * 5)-\(i * 5 + 5)｜第\(i)段｜\(filler)\n" }
        let parsed = try! XCTUnwrap(parseOutline(raw))
        XCTAssertLessThanOrEqual(parsed.text.count, ClassroomConstants.outlineMaxChars)
        XCTAssertTrue(parsed.text.hasPrefix("【片段】0-5｜站台等人"))
        XCTAssertTrue(parsed.text.contains("第20段"))
    }

    // 第 8 条：下课补记按时间顺序分批，upto 只推进到真正取到的那句
    func testBacklogTakesOldestFirst() {
        let t0: Int64 = 1_700_000_000_000
        let s = (1...5).map { TranscriptSentence(seq: $0, text: "第\($0)句内容", atMs: t0 + Int64($0) * 60_000, fin: true) }
        let first = outlineBacklog(sentences: s, upto: 0, t0Ms: t0, maxChars: 22)
        XCTAssertEqual(first.text, "[1] 第1句内容\n[2] 第2句内容")
        XCTAssertEqual(first.upto, 2)
        let second = outlineBacklog(sentences: s, upto: first.upto, t0Ms: t0, maxChars: 22)
        XCTAssertEqual(second.upto, 4)
        let rest = outlineBacklog(sentences: s, upto: 4, t0Ms: t0, maxChars: 22)
        XCTAssertEqual(rest.text, "[5] 第5句内容")
        XCTAssertEqual(outlineBacklog(sentences: s, upto: 5, t0Ms: t0).n, 0)
        // 单句超长也要取，否则永远卡住
        let long = [TranscriptSentence(seq: 9, text: String(repeating: "长", count: 50), atMs: t0, fin: true)]
        XCTAssertEqual(outlineBacklog(sentences: long, upto: 0, t0Ms: t0, maxChars: 10).upto, 9)
    }

    // 第 1 条配套：深想请求带上快答同一份字幕坐标
    func testDeepBodyCarriesFocus() throws {
        let body = AskBody.deep(subject: "s", front: "f", tail: "t", draft: QAItem(q: "q", a: "a"),
                                focus: ["tail": [[0, 1, 1]]])
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(body)) as? [String: Any]
        XCTAssertNotNil(json?["focus"])
    }

    // 复审第 8 条 / G：上课中优先最新，跳过的留在待整理；下课按时间补，补插提示
    func testOutlineBatchNewestFirstKeepsSkipped() {
        let t0: Int64 = 1_700_000_000_000
        var pending: [String: OutlineLine] = [:]
        for i in 1...5 {
            pending["k\(i)"] = OutlineLine(key: "k\(i)", seq: i, atMs: t0 + Int64(i) * 60_000, text: "第\(i)句内容", movie: false)
        }
        let live = outlineBatch(pending: Array(pending.values), t0Ms: t0, newestFirst: true, maxChars: 22)
        XCTAssertEqual(live.text, "[4] 第4句内容\n[5] 第5句内容")
        XCTAssertFalse(live.backfill)
        outlineCommit(pending: &pending, sent: live)
        XCTAssertEqual(Set(pending.keys), ["k1", "k2", "k3"])
        // 下课：从最早的补，早于已并进的内容时加插回提示
        // 说明的长度预留在预算里（中转按 Unicode 标量裁剪，不能把说明挤掉）
        let note = outlineBackfillNote.unicodeScalars.count + 1
        let back = outlineBatch(pending: Array(pending.values), t0Ms: t0, newestFirst: false,
                                latestMergedAtMs: t0 + 5 * 60_000, maxChars: note + 25)
        XCTAssertTrue(back.backfill)
        XCTAssertEqual(back.text, outlineBackfillNote + "\n【补】[1] 第1句内容\n【补】[2] 第2句内容")
        XCTAssertLessThanOrEqual(back.text.unicodeScalars.count, note + 25)
        XCTAssertEqual(back.lines.map(\.key), ["k1", "k2"])
    }

    // 复审第 7 条：发出后被修订的句子不记为已整理
    func testOutlineCommitSkipsRevised() {
        var pending = ["a": OutlineLine(key: "a", seq: 1, atMs: 0, text: "旧说法", movie: false),
                       "b": OutlineLine(key: "b", seq: 2, atMs: 1, text: "第二句", movie: false)]
        let sent = outlineBatch(pending: Array(pending.values), t0Ms: 0, newestFirst: true)
        pending["a"]?.text = "新说法"
        XCTAssertFalse(outlineBatchValid(pending: pending, sent: sent))
        let merged = outlineCommit(pending: &pending, sent: sent)
        XCTAssertEqual(merged.map(\.key), ["b"])
        XCTAssertEqual(pending["a"]?.text, "新说法")
    }

    // 复审第 8 条：短结论按内容字数，不受分钟位数影响
    func testOutlineBatchContentIgnoresPrefix() {
        let t0: Int64 = 0
        let early = [OutlineLine(key: "a", seq: 1, atMs: 60_000, text: "好了", movie: false)]
        let late = [OutlineLine(key: "a", seq: 1, atMs: 100 * 60_000, text: "好了", movie: true)]
        XCTAssertEqual(outlineBatch(pending: early, t0Ms: t0, newestFirst: false).content, 2)
        XCTAssertEqual(outlineBatch(pending: late, t0Ms: t0, newestFirst: false).content, 2)
    }

    // 旧数据没有 pending、partial 字段也能读
    func testSessionOutlineDecodesOldData() throws {
        let json = #"{"text":"0-5｜引入｜目标","at":0,"upto":3}"#
        let o = try JSONDecoder().decode(SessionOutline.self, from: Data(json.utf8))
        XCTAssertNil(o.pending)
        XCTAssertNil(o.partial)
    }
}
