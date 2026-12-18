import Foundation
import XCTest
@testable import SJCore

final class SourceAndContextTests: XCTestCase {
    func testBasisPreservedAndScopeComesFromLabelOnly() {
        let excerpt = "画面上的资料显示每秒 24 帧。"
        for (label, kind) in [("字幕原句", BasisKind.ok), ("资料原句", .doc)] {
            let basis = label + "｜" + excerpt
            let a = parseAnswer("问题：示例\n关键词：帧率\n回答：" + excerpt + "\n依据：" + basis)
            let value = AnswerEvidence(a.basis, answer: a.answer)
            XCTAssertEqual(value.kind, kind)
            XCTAssertEqual(value.title, label)
            XCTAssertEqual(value.excerpt, excerpt)
            XCTAssertEqual(a.basis, basis)
        }
    }

    func testOnlyFirstSentenceIsAttributedAndDecimalPointsArePreserved() {
        let source = "焦距数值为 2.4 毫米。"
        let full = source + "\n另外补充一个观点。"
        for (label, kind) in [("首句见字幕", BasisKind.ok), ("首句见资料", .doc)] {
            let value = AnswerEvidence(label + "｜" + source, answer: full)
            XCTAssertEqual(value.kind, kind)
            XCTAssertEqual(value.title, "仅" + label)
            XCTAssertEqual(value.excerpt, source)
        }
        XCTAssertEqual(AnswerEvidence("资料原句｜" + source, answer: full).kind, .warn)
        XCTAssertEqual(AnswerEvidence("首句见字幕｜" + source, answer: "焦距数值为 24 毫米。").kind, .warn)
        XCTAssertEqual(AnswerEvidence("字幕原句｜" + source, answer: "焦距数值为  2.4 毫米！").kind, .ok)
    }

    func testOnlyRelatedEvidenceIsExpandableButAlwaysMarkedUnconfirmed() {
        for label in ["⚠ 相关资料", "⚠ 相关字幕"] {
            let source = "这一行是相近的表述｜不是相同的原句。"
            let value = AnswerEvidence(label + "｜" + source, answer: "另一个答案。")
            XCTAssertEqual(value.kind, .warn)
            XCTAssertTrue(value.title.contains("待核对"))
            XCTAssertEqual(value.excerpt, source)
        }
    }

    func testUnsupportedClaimsNeverBecomeSourceEvidence() {
        let unsupported = ["", "资料讲过", "课上讲过", "屏幕上有", "⚠ 待核对", "⚠ 画面待核对",
                           "⚠ 来源冲突", "⚠ 仅见摘要", "⚠ 与历史回答重合", "⚠ 一般知识", "⚠ 更正待核对",
                           "⚠ 未附图", "资料原句｜   ", "来自屏幕｜示例", "字幕原句｜第一行\n第二行",
                           "字幕原句｜" + String(repeating: "x", count: 97)]
        for raw in unsupported {
            let value = AnswerEvidence(raw, answer: "示例回答。")
            XCTAssertEqual(value.kind, .warn, raw)
            XCTAssertNil(value.excerpt, raw)
        }
    }

    func testConservativeAsideDetectionNeverSuppressesANameOrQuotedExample() {
        func aside(_ raw: String, nameHit: Bool = false, prev: String = "", delay: Int64 = 1000,
                   clip: Bool = false) -> Bool {
            let s = TranscriptSentence(seq: 1, text: prev, atMs: 0, fin: true, movie: clip)
            return ContextHints.isAside(raw, seq: 2, atMs: delay, sentences: [s], nameHit: nameHit)
        }
        for text in ["中午我们吃什么？", "大家都能听清吗？", "下课后一起去食堂吗", "你的外卖到了吗？"] {
            XCTAssertTrue(aside(text))
            XCTAssertFalse(aside(text, nameHit: true))
            XCTAssertFalse(aside(text, prev: "请翻译下面这句话。", delay: 15_000))
            XCTAssertTrue(aside(text, prev: "请翻译下面这句话。", delay: 15_001))
            XCTAssertTrue(aside(text, prev: "请翻译下面这句话。", clip: true))
        }
        for text in ["吃什么？", "请分析‘中午我们吃什么’。", "中午我们吃什么？如何构图？",
                     "老师问：你们看清了吗？", "今天去吃什么 24 帧？", "每秒改成48帧。", "能听清吗？请回答。"] {
            XCTAssertFalse(aside(text), text)
        }
    }

    func testTagOffsetsMergeAndBypassKeepOriginalText() throws {
        func line(_ n: Int, _ raw: String, final: Bool = true, movie: Bool = false,
                  music: Bool = false, aside: Bool = false) -> TranscriptSentence {
            var s = TranscriptSentence(seq: n, text: raw, atMs: 99_000, fin: final, movie: movie)
            s.suspectedMusic = music
            s.suspectedAside = aside
            return s
        }
        let lines = [line(1, "🎞"), line(2, "片", movie: true, aside: true),
                     line(3, "歌", music: true, aside: true), line(4, "闲", aside: true),
                     line(5, "聊", aside: true), line(6, "练习", final: false, aside: true)]
        let tx = askTranscript(sentences: lines, nowMs: 100_000, focusEnabled: true)
        XCTAssertEqual(tx.tail, "🎞片歌闲聊练习")
        XCTAssertEqual(tx.focus?["tail"], [[2, 1, 1], [3, 1, 2], [4, 2, 4]])
        XCTAssertEqual(ContextHints.notesQuery(front: "", tail: tx.tail, focus: tx.focus), "🎞 练习")
        XCTAssertEqual(ContextHints.notesQuery(front: "", tail: tx.tail, focus: ["tail": [[1, 2, 4]]]), tx.tail)
        XCTAssertEqual(ContextHints.notesQuery(front: "", tail: tx.tail, focus: ["tail": [[2, 1, 3]]]), tx.tail)
        let more = askTranscript(sentences: lines, nowMs: 100_000, more: 1, focusEnabled: true)
        let off = askTranscript(sentences: lines, nowMs: 100_000, focusEnabled: false)
        XCTAssertNil(more.focus)
        XCTAssertNil(off.focus)
        XCTAssertEqual(more.tail, tx.tail)
        XCTAssertEqual(off.tail, tx.tail)
        XCTAssertEqual(recentTranscript(sentences: lines, nowMs: 100_000, sec: 30), tx.tail)
        let encoded = try JSONEncoder().encode(lines)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("suspectedAside"))
        let saved = try JSONDecoder().decode([TranscriptSentence].self, from: encoded)
        XCTAssertEqual(saved.map(\.text), lines.map(\.text))
        XCTAssertFalse(saved.contains(where: \.suspectedAside))
    }

    func testRejectsSplitEmojiAtEitherEndOfHint() {
        let text = "甲🎞乙"
        for span in [[1, 1, 4], [2, 1, 4], [0, 2, 4], [2, 2, 4], [0, Int.max, 4]] {
            XCTAssertEqual(ContextHints.notesQuery(front: text, tail: "", focus: ["front": [span]]), text)
        }
        XCTAssertEqual(ContextHints.notesQuery(front: text, tail: "", focus: ["front": [[1, 2, 4]]]), "甲 乙")
    }

    func testAsideCapAndAnswerWindowOffsets() {
        var lines: [TranscriptSentence] = []
        for n in 0..<40 {
            var s = TranscriptSentence(seq: n, text: "图", atMs: 50_000, fin: true)
            s.suspectedAside = n.isMultiple(of: 2)
            lines.append(s)
        }
        let tx = answerWindow(sentences: lines, nowMs: 100_000, outlineUpto: nil, anchor: "🎞问句",
                              anchorAtMs: 50_000, more: 0, focusEnabled: true)
        let header = "【本回合原问题】🎞问句\n"
        XCTAssertEqual(tx.front, header + String(repeating: "图", count: 40))
        XCTAssertEqual(tx.focus?["front"]?.count, 16)
        XCTAssertEqual(tx.focus?["front"]?.first, [header.utf16.count, 1, 4])
    }

    func testAsidePreservesCurrentQuestionButSourceRetractionInvalidates() {
        var t = EpisodeTracker()
        XCTAssertTrue(t.observe(key: "q", text: "为什么要使用长镜头？", final: true, atMs: 0))
        XCTAssertFalse(t.observe(key: "other", text: "今天吃什么？", final: true, atMs: 1000, excluded: true))
        XCTAssertEqual(t.current?.key, "q")
        XCTAssertFalse(t.observe(key: "q", text: "", final: false, atMs: 2000))
        XCTAssertNil(t.current)
    }
}
