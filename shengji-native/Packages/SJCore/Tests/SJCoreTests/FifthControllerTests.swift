import Foundation
import XCTest
@testable import SJCore

final class FifthControllerTests: XCTestCase {
    private var outlinePending: [String: OutlineLine] = [:]
    private var outlineMerged: Set<String> = []
    private var outlineMergedText: [String: (atMs: Int64, text: String)] = [:]
    private var outlineFixes: [String: OutlineFix] = [:]
    private var outlineLatestMergedAtMs: Int64?
    private var outlinePartialOf: [String: (full: String, sent: Int)] = [:]
    private var outlineJournalSeq = 0
    private var outlineGapped = false
    private var nextSeq = 0
    private var sentenceIndexByKey: [String: Int] = [:]
    private var sentences: [TranscriptSentence] = []
    private let textFocusEnabled = false
    private enum Link { case offline, stopped, connecting }
    private var linkState = Link.connecting
    private struct Health { var outline = true }
    private let health = Health()
    private let settings = (url: "", pass: "")
    private var session: ClassSession? = ClassSession(id: "s", title: "T",
        startedAt: Date(timeIntervalSince1970: 0),
        outline: SessionOutline(text: "0-1｜T｜A", at: Date(), upto: 1, journalSeq: 1))
    private struct Store {
        var rows: [String] = []
        func readOutlineLedger(sessionId: String, base: SessionOutline?) -> OutlineLedger? {
            OutlineLedger.replay(rows, base: base)
        }
    }
    private var store = Store()
    private func snapshotOutlineLedger(sessionId: String, base: ClassSession) {}
    private var episode = EpisodeTracker()
    private var invalidatedAnswers: Set<Date> = []
    private var answerEvidenceByAt: [Date: [String: String]] = [:]
    private var sheetQuestions: [Date: (key: String?, text: String?, corrections: Int, known: [String: String])] = [:]
    private var retitleByAt: [Date: (at: Date, corrections: Int, keys: Set<String>)] = [:]
    private var callWhileOpen: (name: String, key: String, sheetAt: Date, at: Date)?
    private static let pendingCallBindSec: TimeInterval = 60
    private var expiredCalls = 0
    private var expiredCallHit = 0
    private var callWhileOpenHit = 0
    static let outlineFixRoom = 1500
    private func appendLog(event: String) {}
    private enum NetReach { static let shared = (offline: false, 0) }
    // ClassController.swift L3990–3999
    struct OutlineFlight {
        let sessionId: String
        let old: SessionOutline?
        /// 实际发出的那几句（正文快照）
        let batch: OutlineBatch
        /// 顺带发出的更正
        let fixes: [OutlineFix]
        /// 模型输出；失败、中断、没正常结束都是空
        let fetch: Task<String, Never>
    }

    // ClassController.swift L4002–4027
    struct FinalOutlineJob {
        let sessionId: String
        let subject: String
        let old: SessionOutline?
        /// 下课那一刻还没整理的句子；最后一句还没定稿也算进去
        let pending: [String: OutlineLine]
        /// 下课那一刻还有效的定稿待整理（不含补进来的未定稿末句）：在途那次提纲按它校验，
        /// 退回中间稿的句子即使正文一样也不能让旧结果通过
        let finPending: [String: OutlineLine]
        /// 要不要启动补记任务（接在途结果，或允许新发且有东西可补）。不能也照样把剩余正文和未完成标记存下
        let canFetch: Bool
        /// 允许新发补记请求：中转支持提纲，且下课时没有明确离线（B06）。在途那次的结果不受它限制
        let allowNew: Bool
        /// 本节流水有缺口、按字幕补过：提纲一直标“部分未整理”（F12）
        let gapped: Bool
        /// 还没改进提纲的更正：补记请求顺带；补完还剩着就在提纲页总体提示
        let fixes: [OutlineFix]
        /// 下课时这些句子现在的说法（更正、在途请求带的更正都算）：结算时按它重建（六审 01）
        let fixNow: [String: String]
        let latestMergedAtMs: Int64?
        let t0Ms: Int64
        let focus: Bool
        let flight: OutlineFlight?
        let url: String
        let pass: String
    }

    // ClassController.swift L1878–1881
    static func sameOutlineBody(_ a: SessionOutline?, _ b: SessionOutline?) -> Bool {
        let zero = Date(timeIntervalSince1970: 0)
        return (a?.text ?? "") == (b?.text ?? "") && (a?.upto ?? 0) == (b?.upto ?? 0) && (a?.at ?? zero) == (b?.at ?? zero)
    }

    // ClassController.swift L1940–1950
    private func noteOutlineFix(key: String, sentence s: TranscriptSentence) {
        let text = s.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.fin || text.isEmpty, let base = outlineMergedText[key] else { return }
        let old = outlineFixes[key]?.old ?? base.text
        if PreValidity.compact(text) == PreValidity.compact(old) {
            outlineFixes[key] = nil
        } else if outlineFixes[key]?.new != text {
            // 重复收到同样的定稿不重建（保留“已发送，未确认”）
            outlineFixes[key] = OutlineFix(key: key, atMs: base.atMs, old: old, new: text)
        }
    }

    // ClassController.swift L1954–1957
    private func outlineFixesToSend() -> [OutlineFix] {
        let t0Ms = session.map { Int64(($0.startedAt.timeIntervalSince1970 * 1000).rounded()) } ?? 0
        return Self.pickOutlineFixes(Array(outlineFixes.values), t0Ms: t0Ms)
    }

    // ClassController.swift L1970–1972
    private var outlineFixList: [OutlineFix]? {
        outlineFixes.isEmpty ? nil : outlineFixes.values.sorted { ($0.atMs, $0.key) < ($1.atMs, $1.key) }
    }

    // ClassController.swift L1976–1979
    private func outlineRemaining(key: String, text: String) -> String {
        guard let progress = outlinePartialOf[key], progress.full == text else { return text }
        return outlineRemainder(full: text, sent: progress.sent)
    }

    // ClassController.swift L1984–1990
    private func commitOutlineFixes(_ sent: [OutlineFix], outline: String = "") {
        var now: [String: String] = [:]
        for f in sent { now[f.key] = outlineFixes[f.key]?.new ?? outlineMergedText[f.key]?.text ?? f.new }
        for (key, text) in Self.settleOutlineFixes(sent, outline: outline, now: now, fixes: &outlineFixes) {
            outlineMergedText[key] = text
        }
    }

    // ClassController.swift L4030–4063
    private func finalOutlineJob(flight: OutlineFlight?) -> FinalOutlineJob? {
        guard let s = session else { return nil }
        let old = s.outline
        // 能不能联网补记另算；离线恢复后直接下课也要先把剩余正文存下（网络请求 0 次）
        let usable = health.outline ? flight.flatMap { $0.sessionId == s.id && Self.sameOutlineBody($0.old, old) ? $0 : nil } : nil
        // 支持提纲不等于当前联网：下课前明确收到离线就不新发，只存本地快照（B06）。
        // 先暂停再下课时字幕连接已是 stopped，按设备网络的最后可靠状态判断（五审 S04）
        let allowNew = health.outline && linkState != .offline && !NetReach.shared.offline
        let t0Ms = Int64((s.startedAt.timeIntervalSince1970 * 1000).rounded())
        var pending = outlinePending
        for (key, index) in sentenceIndexByKey where sentences.indices.contains(index) && !outlineMerged.contains(key) {
            let line = sentences[index]
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            // 退回中间稿的分片句：只补还没发过的部分，不把已并入的前缀再发一遍（F13）
            let rest = outlineRemaining(key: key, text: text)
            if !line.fin, !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, pending[key] == nil {
                pending[key] = OutlineLine(key: key, seq: line.seq, atMs: line.atMs, text: rest, movie: line.movie)
            }
        }
        // 短结论也补：按去掉前缀后的字数算，不受分钟数字位数影响
        let rest = outlineBatch(pending: Array(pending.values), t0Ms: t0Ms, newestFirst: false)
        var fixNow: [String: String] = [:]
        for key in Set(outlineFixes.keys).union((usable?.fixes ?? []).map(\.key)) {
            if let text = outlineFixes[key]?.new ?? outlineMergedText[key]?.text { fixNow[key] = text }
        }
        // 五审 M12：只剩更正（或要把存着的更正清掉）也要出 job，下课时同步更正集合；这时请求数为 0
        guard usable != nil || !pending.isEmpty || outlineFixList != nil || old?.fixes != nil else { return nil }
        return FinalOutlineJob(sessionId: s.id, subject: s.title, old: old, pending: pending, finPending: outlinePending,
                               canFetch: usable != nil || (allowNew && rest.content >= 1),
                               allowNew: allowNew, gapped: outlineGapped, fixes: outlineFixList ?? [],
                               fixNow: fixNow,
                               latestMergedAtMs: outlineLatestMergedAtMs, t0Ms: t0Ms,
                               focus: textFocusEnabled, flight: usable, url: settings.url, pass: settings.pass)
    }

    // ClassController.swift L4067–4083
    static func finalOutlineSnapshot(outline: SessionOutline?, pending: [String: OutlineLine], done: Bool,
                                     gapped: Bool = false, fixes: [OutlineFix] = []) -> SessionOutline? {
        let left = pending.values.sorted { ($0.atMs, $0.seq) < ($1.atMs, $1.seq) }
        // 剩一个有意义的字也算没整理完；只有单独的语气词（嗯、啊、哦）不算
        let content = left.reduce(0) { $0 + outlineMeaningful($1.text) }
        // 流水缺口按字幕补过的：补完也不能声称完整
        let partial = gapped || (done ? content >= 1 : !left.isEmpty)
        if var o = outline {
            o.pending = left.isEmpty ? nil : left
            o.partial = partial ? true : nil
            o.fixes = fixes.isEmpty ? nil : fixes
            return o
        }
        // 一份提纲都没出来：也记下没整理的内容
        return partial ? SessionOutline(text: "", at: Date(timeIntervalSince1970: 0), upto: 0,
                                        pending: left, partial: true) : nil
    }

    // ClassController.swift L1819–1875
    private func restoreOutlinePending(_ unfinished: ClassSession, restored: [TranscriptSentence]) {
        outlinePending = [:]
        outlineMerged = []
        outlineMergedText = [:]
        outlineFixes = [:]
        outlineLatestMergedAtMs = nil
        outlinePartialOf = [:]
        outlineJournalSeq = 0
        outlineGapped = unfinished.outline?.partial == true
        for f in unfinished.outline?.fixes ?? [] {
            outlineFixes[f.key] = f
            outlineMergedText[f.key] = (f.atMs, f.old)
        }
        // 新格式：从提纲快照出发，按身份重放之后的流水（新增、修订、撤回、已整理、最近合并时间）
        if let ledger = store.readOutlineLedger(sessionId: unfinished.id, base: unfinished.outline) {
            outlinePending = ledger.pending
            outlineMerged = ledger.merged
            outlineLatestMergedAtMs = ledger.latestMergedAtMs
            // 新流水从读到的最大序号之后编号；快照存的是当前完整状态（缺口后完整的记录也已按身份用上）
            outlineJournalSeq = ledger.maxJournalSeq
            nextSeq = max(nextSeq, ledger.maxSeq)
            if !ledger.trusted {
                // 流水中间缺了（写失败）、有坏记录或版本不认识：最后连续可信之后的按字幕文件补（宁可重并，不漏；
                // 同样正文的不重复加），并一直标“部分未整理”
                outlineGapped = true
                let since = ledger.lastAtMs ?? 0
                // 五审 M11：不只看现在还待整理的正文。快照和流水里出现过的句子（含刚重放撤回、改写的）
                // 同样正文或同一时刻（字幕文件按秒记，前后 3 秒内）的都不补，宁可少补（整节已标“部分未整理”）
                let seen = ledger.seen + Array(outlinePending.values)
                let known = Set(seen.map { PreValidity.compact($0.text) })
                func sameMoment(_ s: TranscriptSentence) -> Bool { seen.contains { abs($0.atMs - s.atMs) <= 3000 } }
                for s in restored where s.atMs > since && !known.contains(PreValidity.compact(s.text)) && !sameMoment(s) {
                    let key = "restored:\(s.seq)"
                    outlinePending[key] = OutlineLine(key: key, seq: s.seq, atMs: s.atMs, text: s.text, movie: s.movie)
                }
                nextSeq = max(nextSeq, outlinePending.values.map(\.seq).max() ?? 0)
            }
            if !ledger.trusted || ledger.migratedLegacy {
                // 上一版无序号的流水已按原顺序重放：存一份带序号的快照完成迁移，以后从这里接着重放
                snapshotOutlineLedger(sessionId: unfinished.id, base: unfinished)
            }
            return
        }
        // 旧版本上的课（没有快照序号和流水）：存下的积压，加上最后一次提纲之后的字幕
        for line in unfinished.outline?.pending ?? [] { outlinePending[line.key] = line }
        let sinceMs = unfinished.outline.map { Int64(($0.at.timeIntervalSince1970 * 1000).rounded()) }
        for s in restored {
            let isNew = unfinished.outline == nil || s.atMs > (sinceMs ?? 0)
            if isNew {
                outlinePending["restored:\(s.seq)"] = OutlineLine(key: "restored:\(s.seq)", seq: s.seq, atMs: s.atMs,
                                                                  text: s.text, movie: s.movie)
            }
        }
        nextSeq = max(nextSeq, outlinePending.values.map(\.seq).max() ?? 0)
        // 从这里起按新格式：先存一份带序号的快照
        snapshotOutlineLedger(sessionId: unfinished.id, base: unfinished)
    }

    // ClassController.swift L3690–3695
    private func answerUsed(_ at: Date, key: String) -> Bool {
        guard let text = answerEvidenceByAt[at]?[key], !text.isEmpty else { return false }
        guard let index = sentenceIndexByKey[key], sentences.indices.contains(index) else { return true }
        let sent = PreValidity.compact(text), now = PreValidity.compact(sentences[index].text)
        return now.isEmpty || now.hasPrefix(sent) || sent.hasPrefix(now)
    }

    // ClassController.swift L3698–3707
    private func noteAnswerRevision(key: String, text: String, excluded: Bool) {
        for (at, evidence) in answerEvidenceByAt {
            guard let old = evidence[key], !invalidatedAnswers.contains(at) else { continue }
            // 和当时送出的原文比（原文不改写）：只补标点、接着说完才算同一题
            if excluded || PreValidity.revisionChangesQuestion(old: old, new: text) {
                // 这一句本身是明确更正才算“已计过的更正”，之后同一句的中间帧不再重新计时
                markInvalid(at, key: !excluded && PreValidity.isCorrectionCue(text) ? key : nil)
            }
        }
    }

    // ClassController.swift L3717–3728
    private func questionMovedOn(at: Date) -> Bool {
        if invalidatedAnswers.contains(at) { return true }
        guard let rec = sheetQuestions[at] else { return false }
        if episode.corrections > rec.corrections { return true }
        guard let cur = episode.current, !cur.text.isEmpty else { return false }
        if let key = rec.key {
            return cur.key != key || PreValidity.compact(cur.text) != PreValidity.compact(rec.text ?? "")
        }
        // 出答案时还没识别出题目：快答看过的句子后来成了题不算（那就是这道题），之后新出现的句子成题才算换题。
        // 看过的句子改了数值等由 noteAnswerRevision 判
        return !answerUsed(at, key: cur.key)
    }

    // ClassController.swift L3923–3926
    private func markInvalid(_ at: Date, key: String? = nil) {
        guard invalidatedAnswers.insert(at).inserted else { return }
        if retitleByAt[at] == nil { retitleByAt[at] = (Date(), episode.corrections, key.map { [$0] } ?? []) }
    }

    // ClassController.swift L3930–3953
    private func noteRetitle(key: String, text: String, excluded: Bool) {
        let cue = !excluded && !text.isEmpty && PreValidity.isCorrectionCue(text)
        for (at, rec) in sheetQuestions {
            // 没有当前题可作废（比如重答后），答案出来后的新句子里又说“说错了、改一下”：这份答案作废
            if cue, episode.current == nil, rec.key == nil, !answerUsed(at, key: key) {
                markInvalid(at, key: key)
            }
            guard questionMovedOn(at: at), episode.current?.text.isEmpty ?? true else {
                if retitleByAt[at] != nil { retitleByAt[at] = nil }
                continue
            }
            if let r = retitleByAt[at], r.corrections == episode.corrections {
                if cue, !r.keys.contains(key) {
                    // 第 0 秒“刚才说错了”（或换链撤回、没有具体句子），第 4 秒又“我再更正一下”：
                    // 是另一个事件，从第二次重新计 5 秒；同一句的中间帧不重计
                    retitleByAt[at] = (Date(), r.corrections, r.keys.union([key]))
                }
            } else {
                // keys 只记已经算过一次“明确更正”的句子：普通句子的中间帧不占位，
                // 否则同一句后来说出“刚才说错了”就不会重新计时
                retitleByAt[at] = (Date(), episode.corrections, cue ? [key] : [])
            }
        }
    }

    // ClassController.swift L3956–3961
    private func bindPendingCall() {
        guard let call = callWhileOpen, call.key.isEmpty, let cur = episode.current, !cur.text.isEmpty else { return }
        // 超时后才听清新题（暂停期间、或先于下一拍计时器）：同样作废并通知界面撤提醒（五审 M09）
        if expirePendingCall() { return }
        callWhileOpen = (call.name, cur.key, call.sheetAt, call.at)
    }

    // ClassController.swift L3980–3985
    private var livePendingCall: (name: String, key: String, sheetAt: Date, at: Date)? {
        guard let call = callWhileOpen else { return nil }
        if call.key.isEmpty { return Date().timeIntervalSince(call.at) < Self.pendingCallBindSec ? call : nil }
        guard let cur = episode.current, !cur.text.isEmpty, call.key == cur.key else { return nil }
        return call
    }

    // ClassController.swift L1961–1968
    static func pickOutlineFixes(_ fixes: [OutlineFix], room: Int = outlineFixRoom, t0Ms: Int64 = 0) -> [OutlineFix] {
        var out: [OutlineFix] = []
        for f in fixes.sorted(by: { ($0.atMs, $0.key) < ($1.atMs, $1.key) }) {
            if outlineFixText(out + [f], t0Ms: t0Ms).unicodeScalars.count > room { continue }
            out.append(f)
        }
        return out
    }

    // ClassController.swift L3969–3977
    private func expirePendingCall() -> Bool {
        guard let call = callWhileOpen, call.key.isEmpty,
              Date().timeIntervalSince(call.at) >= Self.pendingCallBindSec else { return false }
        callWhileOpen = nil
        expiredCallHit = callWhileOpenHit
        expiredCalls += 1
        appendLog(event: "call_expired(hit=\(callWhileOpenHit))")
        return true
    }

    // ClassController.swift L1997–2012
    nonisolated static func settleOutlineFixes(_ sent: [OutlineFix], outline: String, now: [String: String],
                                   fixes: inout [String: OutlineFix]) -> [String: (atMs: Int64, text: String)] {
        var adopted: [String: (atMs: Int64, text: String)] = [:]
        for f in sent {
            let cur = now[f.key] ?? fixes[f.key]?.new ?? f.new
            let base = outlineStillHasOld(outline, fix: f) ? f.old : f.new
            if base == f.new { adopted[f.key] = (f.atMs, f.new) }
            if PreValidity.compact(cur) == PreValidity.compact(base) {
                fixes[f.key] = nil
            } else {
                let unconfirmed = base == f.old && PreValidity.compact(cur) == PreValidity.compact(f.new)
                fixes[f.key] = OutlineFix(key: f.key, atMs: f.atMs, old: base, new: cur, sent: unconfirmed ? true : nil)
            }
        }
        return adopted
    }
    private func edit(_ text: String) {
        noteOutlineFix(key: "k", sentence: TranscriptSentence(seq: 1, text: text, atMs: 5, fin: true, movie: false))
    }

    func testUnconfirmedFixStays() {
        outlineMergedText["k"] = (1, "摩擦系数是0.2")
        edit("摩擦系数是0.25")
        let sent = outlineFixesToSend()
        commitOutlineFixes(sent, outline: "受力分析｜摩擦系数是0.2")
        XCTAssertEqual(outlineFixes["k"]?.sent, true)
        XCTAssertEqual(outlineFixes["k"]?.old, "摩擦系数是0.2")
        commitOutlineFixes(outlineFixesToSend(), outline: "受力分析｜摩擦系数是0.25")
        XCTAssertNil(outlineFixes["k"])
    }

    // 六审 01：在途带着 600→800，回包前改回 600 再下课；提纲回来写的是 800，要留下 800→600
    func testFinalSettleRevertAndThirdValue() {
        let sent = [OutlineFix(key: "k", atMs: 1, old: "宽度为600像素", new: "宽度为800像素")]
        var fixes: [String: OutlineFix] = [:]
        Self.settleOutlineFixes(sent, outline: "1-5｜画布｜宽度为800像素", now: ["k": "宽度为600像素"], fixes: &fixes)
        XCTAssertEqual(fixes["k"]?.old, "宽度为800像素")
        XCTAssertEqual(fixes["k"]?.new, "宽度为600像素")
        // 改成第三个值：旧说法是提纲里实际的 800，不是早已过时的 600
        fixes = ["k": OutlineFix(key: "k", atMs: 1, old: "宽度为600像素", new: "宽度为900像素")]
        Self.settleOutlineFixes(sent, outline: "1-5｜画布｜宽度为800像素", now: ["k": "宽度为900像素"], fixes: &fixes)
        XCTAssertEqual(fixes["k"]?.old, "宽度为800像素")
        XCTAssertEqual(fixes["k"]?.new, "宽度为900像素")
        // 提纲仍写 600、现在是 800：标已发送未确认
        fixes = [:]
        Self.settleOutlineFixes(sent, outline: "1-5｜画布｜宽度为600像素", now: ["k": "宽度为800像素"], fixes: &fixes)
        XCTAssertEqual(fixes["k"]?.sent, true)
        XCTAssertEqual(fixes["k"]?.old, "宽度为600像素")
    }

    func testRepeatFinalKeepsSent() {
        outlineMergedText["k"] = (1, "摩擦系数是0.2")
        edit("摩擦系数是0.25")
        commitOutlineFixes(outlineFixesToSend(), outline: "受力分析｜摩擦系数是0.2")
        edit("摩擦系数是0.25")
        XCTAssertEqual(outlineFixes["k"]?.sent, true)
    }

    func testOnlyFixAtEnd() throws {
        outlineMergedText["k"] = (1, "A")
        edit("B")
        let job = try XCTUnwrap(finalOutlineJob(flight: nil))
        XCTAssertFalse(job.canFetch)
        XCTAssertEqual(job.fixes.first?.new, "B")
    }

    func testLateReturnToOriginalCannotLeaveUntrackedEdit() {
        outlineMergedText["k"] = (1, "A")
        edit("B")
        let sent = outlineFixesToSend()
        XCTAssertEqual(sent.count, 1)
        edit("A")
        // 条件测试：若调用方已接收包含 B 的输出，必须留下 B→A。若改成提交前拒绝整批，请改测新入口。
        commitOutlineFixes(sent)
        XCTAssertEqual(outlineFixes["k"]?.old, "B")
        XCTAssertEqual(outlineFixes["k"]?.new, "A")
    }

    func testOversizedEditMustLeaveRoomForContent() {
        outlineMergedText["k"] = (1, String(repeating: "A", count: 3100))
        edit(String(repeating: "B", count: 3100))
        let sent = outlineFixText(outlineFixesToSend(), t0Ms: 0)
        let pending = [OutlineLine(key: "p", seq: 2, atMs: 2, text: String(repeating: "C", count: 40), movie: false)]
        let batch = outlineBatch(pending: pending, t0Ms: 0, newestFirst: true,
                                 maxChars: 6000 - (sent.isEmpty ? 0 : sent.unicodeScalars.count + 1))
        XCTAssertGreaterThanOrEqual(batch.content, 30)
    }

    func testGapCannotReinsertDeletedCaption() throws {
        let item = OutlineLine(key: "a", seq: 1, atMs: 1000, text: "withdrawn", movie: false)
        session?.outline?.pending = [item]
        var deletion = OutlineJournalEntry.del("a")
        deletion.seq = 3
        store.rows = [String(decoding: try JSONEncoder().encode(deletion), as: UTF8.self)]
        let old = TranscriptSentence(seq: 1, text: item.text, atMs: 1000, fin: true, movie: false)
        restoreOutlinePending(try XCTUnwrap(session), restored: [old])
        XCTAssertTrue(outlineGapped)
        XCTAssertFalse(outlinePending.values.contains { $0.text == item.text })
    }

    func testOfflineKeepsSingleWordWithoutFetch() throws {
        linkState = .offline
        outlinePending["k"] = OutlineLine(key: "k", seq: 2, atMs: 2, text: "对", movie: false)
        let job = try XCTUnwrap(finalOutlineJob(flight: nil))
        XCTAssertFalse(job.canFetch)
        XCTAssertEqual(Self.finalOutlineSnapshot(outline: job.old, pending: job.pending, done: true)?.partial, true)
    }

    func testFirstCueAfterDisconnectRestartsExactlyOnce() throws {
        let t = Date(timeIntervalSince1970: 1)
        sheetQuestions[t] = (nil, nil, 0, [:])
        answerEvidenceByAt[t] = ["old": "草稿"]
        noteAnswerRevision(key: "old", text: "", excluded: false)
        retitleByAt[t]?.at = t
        noteRetitle(key: "k", text: "刚才说错了", excluded: false)
        let renewed = try XCTUnwrap(retitleByAt[t]?.at)
        XCTAssertGreaterThan(renewed, t)
        noteRetitle(key: "k", text: "刚才说错了这部分", excluded: false)
        XCTAssertEqual(retitleByAt[t]?.at, renewed)
    }

    func testExpiryAtBindingMustNotifyUI() {
        let t = Date(timeIntervalSinceNow: -61)
        callWhileOpen = ("N", "", t, t)
        _ = episode.observe(key: "new", text: "这个问题如何计算？", final: true, atMs: 100_000)
        XCTAssertNotNil(episode.current)
        bindPendingCall()
        XCTAssertNil(livePendingCall)
        XCTAssertNil(callWhileOpen)
        XCTAssertEqual(expiredCalls, 1)
    }

    func testFreshBoundCallIsStillLive() {
        let t = Date()
        callWhileOpen = ("N", "", t, t)
        _ = episode.observe(key: "new", text: "这个问题如何计算？", final: true, atMs: 100_000)
        bindPendingCall()
        XCTAssertEqual(livePendingCall?.key, "new")
        XCTAssertEqual(expiredCalls, 0)
    }
}
