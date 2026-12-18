import Foundation
import XCTest
@testable import SJCore

// 针对 c3ef61b 的回归草案，未编译、未运行。
// 放入 SJCore/Tests/SJCoreTests 后执行 swift test --filter FourthReviewTests。
// 假设迁移在 OutlineLedger.replay 内处理。若单设迁移入口，两个迁移用例应改为调用该入口。
final class FourthReviewTests: XCTestCase {
    private func line(_ key: String, _ n: Int, _ text: String) -> OutlineLine {
        OutlineLine(key: key, seq: n, atMs: Int64(n) * 1000, text: text, movie: false)
    }

    private func json(_ input: OutlineJournalEntry, seq: Int? = nil) throws -> String {
        var entry = input
        entry.seq = seq
        return String(decoding: try JSONEncoder().encode(entry), as: UTF8.self)
    }

    func testKnownFieldsRejectIncorrectType() {
        for raw in [#"{"d":42}"#, #"{"e":[]}"#, #"{"s":false}"#, #"{"done":"yes"}"#] {
            XCTAssertEqual(AskStreamEvent.parse(line: raw), .corrupt, raw)
        }
        XCTAssertEqual(AskStreamEvent.parse(line: #"{"hb":1}"#), .ignored)
    }

    func testInvalidUTF8ThenDoneIsStillAnError() {
        var decoder = NDJSONLineDecoder()
        let first = decoder.push(Data(#"{"d":"半句"}"#.utf8) + Data([0x0A, 0xff]))
        let last = decoder.push(Data([0x0A]) + Data(#"{"done":true}"#.utf8))
        let lines = first + last + decoder.finish()
        XCTAssertEqual(lines.map { AskStreamEvent.parse(line: $0) },
                       [.delta("半句"), .corrupt, .done(ms: nil)])
    }

    func testNewQuantityAtEndOfInterim() {
        XCTAssertTrue(PreValidity.revisionChangesQuestion(old: "镜头距主体", new: "镜头距主体三米时如何对焦？"))
        XCTAssertTrue(PreValidity.revisionChangesQuestion(old: "总共需要", new: "总共需要五帧。"))
        XCTAssertFalse(PreValidity.revisionChangesQuestion(old: "宽度800像素时", new: "宽度800像素时怎么设置？"))
    }

    func testCueStraddlesOriginalEnd() {
        XCTAssertTrue(PreValidity.revisionChangesQuestion(old: "同步功能要关", new: "同步功能要关闭吗？"))
        XCTAssertTrue(PreValidity.revisionChangesQuestion(old: "分析这部作品只", new: "分析这部作品只从声音角度分析。"))
    }

    func testLegacyJournalPreservesIdentityAndRevision() throws {
        // ea99a5a 的 v=1 没有外层 seq，但 line.seq 已经存在。
        let original = line("old", 1, "原稿")
        let revised = line("old", 1, "新稿")
        let base = SessionOutline(text: "0-1｜引入｜例子", at: Date(), upto: 2, pending: [original])
        let entries = [
            try json(.put(original)), try json(.put(revised)),
            try json(.put(line("gone", 2, "撤回"))), try json(.del("gone")),
            try json(.put(line("done", 3, "已经合并"))),
            try json(.merged(["done"], latest: 3000))
        ]
        let r = try XCTUnwrap(OutlineLedger.replay(entries, base: base))
        XCTAssertEqual(r.pending, ["old": revised])
        XCTAssertEqual(r.latestMergedAtMs, 3000)
    }

    func testCoveredUnknownVersionDoesNotBlockNewRows() throws {
        // 已校验快照覆盖到 10，应能恢复明确属于快照之后的第 11 条。
        let base = SessionOutline(text: "0-1｜引入｜例子", at: Date(), upto: 10, pending: [], journalSeq: 10)
        var old = OutlineJournalEntry.del("covered")
        old.v = 9
        let later = line("new", 11, "后来新增")
        let rows = [try json(old, seq: 7), try json(.put(later), seq: 11)]
        let r = try XCTUnwrap(OutlineLedger.replay(rows, base: base))
        XCTAssertEqual(r.pending["new"], later)
    }

    func testInvalidPutDoesNotAdvanceTrustedState() throws {
        let rows = [try json(.put(line("a", 1, "完整")), seq: 1),
                    #"{"v":1,"seq":2,"op":"put"}"#]
        let r = try XCTUnwrap(OutlineLedger.replay(rows))
        XCTAssertFalse(r.trusted)
        XCTAssertEqual(r.pending["a"]?.text, "完整")
    }
}

/// 四审 F12 的两次重启：缺号后 del(A) 要真的用上，控制器写快照后再启动也不能让 A 复活
final class FourthReviewRestartTests: XCTestCase {
    private func line(_ key: String, _ n: Int) -> OutlineLine {
        OutlineLine(key: key, seq: n, atMs: Int64(n) * 1000, text: "第\(n)句", movie: false)
    }
    private func row(_ e: OutlineJournalEntry, _ seq: Int) -> String {
        var e = e
        e.seq = seq
        return String(decoding: try! JSONEncoder().encode(e), as: UTF8.self)
    }

    func testGapThenSecondRestart() throws {
        let base = SessionOutline(text: "0-1｜引入｜例子", at: Date(), upto: 2, pending: [line("A", 1)], journalSeq: 2)
        var rows = [row(.put(line("B", 3)), 3), row(.del("A"), 5)]           // 4 缺了
        let first = try XCTUnwrap(OutlineLedger.replay(rows, base: base))
        XCTAssertFalse(first.trusted)
        XCTAssertNil(first.pending["A"])
        XCTAssertEqual(first.journalSeq, 3)
        // 控制器：按读到的最大序号接着编号，快照写当前状态，并一直标部分未整理
        var snap = base
        snap.pending = first.pending.values.sorted { $0.seq < $1.seq }
        snap.journalSeq = first.maxJournalSeq
        snap.partial = true
        rows.append(row(.put(line("C", 6)), first.maxJournalSeq + 1))
        let second = try XCTUnwrap(OutlineLedger.replay(rows, base: snap))
        XCTAssertNil(second.pending["A"])
        XCTAssertEqual(Set(second.pending.keys), ["B", "C"])
        XCTAssertTrue(second.trusted)
    }

    func testLegacyThenNewEntries() throws {
        // 上一版无序号流水迁移后，存了新版快照（journalSeq 0），之后的新流水从 1 起编号；旧行不再重放、也不阻断
        let legacy = [String(decoding: try JSONEncoder().encode(OutlineJournalEntry.put(line("old", 1))), as: UTF8.self)]
        let migrated = try XCTUnwrap(OutlineLedger.replay(legacy, base: nil))
        XCTAssertTrue(migrated.migratedLegacy)
        XCTAssertEqual(Set(migrated.pending.keys), ["old"])
        let snap = SessionOutline(text: "", at: Date(), upto: 0, pending: Array(migrated.pending.values), journalSeq: 0)
        let next = try XCTUnwrap(OutlineLedger.replay(legacy + [row(.del("old"), 1), row(.put(line("n", 2)), 2)], base: snap))
        XCTAssertTrue(next.trusted)
        XCTAssertFalse(next.migratedLegacy)
        XCTAssertEqual(Set(next.pending.keys), ["n"])
    }
}
