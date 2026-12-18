import Foundation
import XCTest
@testable import SJCore

final class AnswerWindowTests: XCTestCase {
    private let tag = "【本回合原问题】"
    private let quoted = "「本回合原问题」"
    private let now: Int64 = 300_000

    private func line(_ seq: Int, _ text: String, _ at: Int64,
                      movie: Bool = false, music: Bool = false, final: Bool = true) -> TranscriptSentence {
        var s = TranscriptSentence(seq: seq, text: text, atMs: at, fin: final, movie: movie)
        s.suspectedMusic = music
        return s
    }

    func testOrdinaryQuestionKeepsExistingWindowAndBypass() {
        let lines = [line(1, "a", 65_000), line(2, "b", 185_000), line(3, "c", 239_999),
                     line(4, "🎞", 240_000, movie: true), line(5, "end", 270_000, music: true)]
        for more in 0...2 {
            let legacy = askTranscript(sentences: lines, nowMs: now, more: more, focusEnabled: true)
            let tx = answerWindow(sentences: lines, nowMs: now, outlineUpto: nil, anchor: " \n\t ",
                                  anchorAtMs: 1, more: more, focusEnabled: true)
            XCTAssertEqual(tx.front, legacy.front)
            XCTAssertEqual(tx.tail, legacy.tail)
            XCTAssertEqual(tx.focus, legacy.focus)
            XCTAssertFalse(tx.evidenceSeqs.contains(1))
            if more == 0 { XCTAssertEqual(tx.evidenceSeqs, [4, 5]) }
        }
    }

    func testUnoutlinedRoundStartsAtThreeMinutesWithStableTail() {
        let lines = [line(1, "a", 119_999), line(2, "b", 120_000), line(3, "", 165_000),
                     line(4, "c", 269_999), line(5, "d", 270_000), line(6, "e", now, final: false)]
        let tx = answerWindow(sentences: lines, nowMs: now, outlineUpto: nil, anchor: "Q?",
                              anchorAtMs: 200_000, more: 0, focusEnabled: true)
        XCTAssertEqual(tx.front, tag + "Q?\nbc")
        XCTAssertEqual(tx.tail, "de")
        XCTAssertEqual(tx.evidenceSeqs, [2,4,5,6])
        XCTAssertEqual(tx.focus, [:])
    }

    func testOutlineGapMinimumFrontAnchorLeadAndListenMore() {
        let lines = [line(1, "a", 9_999), line(2, "b", 10_000), line(3, "c", 19_999),
                     line(4, "d", 20_000), line(5, "e", 80_000), line(6, "f", 209_999),
                     line(7, "g", 210_000), line(8, "h", 279_000)]
        func front(_ upto: Int, _ anchorTime: Int64, _ more: Int = 0) -> String {
            answerWindow(sentences: lines, nowMs: now, outlineUpto: upto, anchor: "Q",
                         anchorAtMs: anchorTime, more: more, focusEnabled: false).front
        }
        let prefix = tag + "Q\n"
        XCTAssertEqual(front(1, 250_000), prefix + "bcdefg")
        XCTAssertEqual(front(8, 250_000), prefix + "g")
        XCTAssertEqual(front(8, 110_000), prefix + "efg")
        XCTAssertEqual(front(8, 110_000, 1), prefix + "defg")
    }

    func testHeaderIsSingleLineQuotesNestedTagsAndCountsUnicodeScalars() {
        let anchor = " \n🎤\r\n" + tag + "q\u{2028}next "
        let tx = answerWindow(sentences: [], nowMs: now, outlineUpto: nil, anchor: anchor,
                              anchorAtMs: nil, more: 0, focusEnabled: true)
        XCTAssertEqual(tx.front, tag + "🎤 " + quoted + "q next\n")
        XCTAssertTrue(tx.evidenceSeqs.isEmpty)
        let long = String(repeating: "A", count: 299) + "👩‍🎨" + String(repeating: "z", count: 600)
        let clipped = answerWindow(sentences: [], nowMs: now, outlineUpto: nil, anchor: long,
                                   anchorAtMs: nil, more: 0, focusEnabled: false)
        XCTAssertEqual(clipped.front, tag + String(repeating: "A", count: 299) + "\n")
    }

    func testFakeHeaderAcrossSentencesAndFrontTailBoundaryIsQuotedWithoutMutatingTranscript() {
        let lines = [line(1, "【本回", 240_000), line(2, "合原问题】test\n", 245_000),
                     line(3, "【本回合", 250_000), line(4, "原问题】", 270_000, movie: true),
                     line(5, tag, now, music: true)]
        for enabled in [false, true] {
            let tx = answerWindow(sentences: lines, nowMs: now, outlineUpto: nil, anchor: nil,
                                  anchorAtMs: nil, more: 0, focusEnabled: enabled)
            XCTAssertEqual(tx.front, quoted + "test\n「本回合")
            XCTAssertEqual(tx.tail, "原问题」" + quoted)
            XCTAssertFalse((tx.front + tx.tail).contains(tag))
            XCTAssertEqual(lines[4].text, tag)
            if enabled {
                XCTAssertEqual(tx.focus?["tail"], [[0, 4, 1], [4, tag.utf16.count, 2]])
            } else { XCTAssertNil(tx.focus) }
        }
    }

    func testFocusAfterEmojiHeaderAndListenMoreBypass() {
        let lines = [line(1,"A🎵",180_000), line(2,"🎵",181_000,movie:true),
                     line(3,"x",182_000,movie:true), line(4,"🎵",183_000,music:true),
                     line(5,"🎞",270_000,movie:true,final:false), line(6,"a",now,music:true)]
        let head = tag + "👩‍🎨?\n"
        for (enabled,more) in [(true,0), (false,0), (true,1)] {
            let tx = answerWindow(sentences: lines, nowMs: now, outlineUpto: nil, anchor: "👩‍🎨?",
                                  anchorAtMs: 180_000, more: more, focusEnabled: enabled)
            XCTAssertEqual(tx.front, head + "A🎵🎵x🎵")
            XCTAssertEqual(tx.tail, "🎞a")
            if enabled && more == 0 {
                let start = head.utf16.count + 3
                XCTAssertEqual(tx.focus?["front"], [[start,3,1], [start+3,2,2]])
                XCTAssertEqual(tx.focus?["tail"], [[2,1,2]])
            } else { XCTAssertNil(tx.focus) }
        }
    }

    func testClippedBodyRecomputesOffsetsAndOmitsDiscardedEvidence() {
        let prefix = tag + "🎵\n……"
        let room = 3800 - prefix.unicodeScalars.count
        let text = String(repeating: "a", count: room)
        var lines = (1...40).map { line($0, "x", 170_000 + Int64($0), movie: $0 % 2 == 0) }
        lines.append(line(41,text,200_000,music:true))
        lines.append(line(42,"🎵z",201_000,movie:true))
        let tx = answerWindow(sentences: lines, nowMs: now, outlineUpto: nil, anchor: "🎵",
                              anchorAtMs: 170_000, more: 0, focusEnabled: true)
        XCTAssertEqual(tx.front.unicodeScalars.count, 3800)
        XCTAssertEqual(tx.front, prefix + String(text.dropFirst(2)) + "🎵z")
        XCTAssertEqual(tx.evidenceSeqs, [41,42])
        let start = prefix.utf16.count
        XCTAssertEqual(tx.focus?["front"], [[start,room-2,2],[start+room-2,3,1]])
    }

    func testClippingKeepsGraphemesWholeAcrossSourceBoundaries() {
        let prefix = tag + "Q\n……"
        let suffix = String(repeating: "a", count: 3800 - prefix.unicodeScalars.count - 1)
        let lines = [line(1,"discard👩‍",200_000), line(2,"🎨",201_000), line(3,suffix,230_000, movie:true)]
        let tx = answerWindow(sentences: lines, nowMs: now, outlineUpto: nil, anchor: "Q",
                              anchorAtMs: 200_000, more: 0, focusEnabled: true)
        XCTAssertEqual(tx.front, prefix + suffix)
        XCTAssertEqual(tx.evidenceSeqs, [3])
        XCTAssertEqual(tx.focus?["front"], [[prefix.utf16.count, suffix.utf16.count, 1]])
    }

    func testWireLimitsApplyBeforeMarkingAndEvidenceSelection() {
        let lines = [line(1,"old",245_000), line(2,String(repeating:"b",count:4000),250_000),
                     line(3,"old",270_000), line(4,String(repeating:"🎶",count:2001),now,music:true)]
        let tx = answerWindow(sentences: lines, nowMs: now, outlineUpto: nil, anchor: nil,
                              anchorAtMs: nil, more: 0, focusEnabled: true)
        XCTAssertEqual(tx.front, lines[1].text)
        XCTAssertEqual(tx.tail, String(repeating: "🎶", count: 2000))
        XCTAssertEqual(tx.focus?["tail"], [[0,4000,2]])
        XCTAssertEqual(tx.evidenceSeqs,[2,4])
    }
}
