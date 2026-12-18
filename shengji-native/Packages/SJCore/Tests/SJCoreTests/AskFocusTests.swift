import Foundation
import XCTest
@testable import SJCore

final class AskFocusTests: XCTestCase {
    private func line(_ text: String, _ time: Int64, movie: Bool = false,
                      music: Bool = false, isFinal: Bool = true) -> TranscriptSentence {
        var s = TranscriptSentence(seq: Int(time), text: text, atMs: time, fin: isFinal, movie: movie)
        s.suspectedMusic = music
        return s
    }

    private func json(_ body: AskBody) throws -> [String: Any] {
        let data = try JSONEncoder().encode(body)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testUTF16DuplicateLinesAndFinalsOnly() {
        let lines = [
            line("问🎵", 40_000), line("问🎵", 41_000, movie: true, music: true),
            line("片", 42_000, movie: true), line("", 43_000, music: true),
            line("🎧", 70_000, music: true, isFinal: false), line("歌", 71_000, music: true),
            line("问🎵", 72_000), line("问🎵", 73_000, music: true)
        ]
        let tx = askTranscript(sentences: lines, nowMs: 100_000, focusEnabled: true)
        XCTAssertEqual(tx.front, "问🎵问🎵片")
        XCTAssertEqual(tx.tail, "🎧歌问🎵问🎵")
        XCTAssertEqual(tx.focus?["front"], [[3, 4, 1]])
        XCTAssertEqual(tx.focus?["tail"], [[2, 1, 2], [6, 3, 2]])
        let off = askTranscript(sentences: lines, nowMs: 100_000, focusEnabled: false)
        XCTAssertNil(off.focus)
        XCTAssertEqual(tx.front, off.front)
        XCTAssertEqual(tx.tail, off.tail)
    }

    func testListenMoreRestoresFullWindowAndNoFocus() {
        let lines = [line("前文", 1), line("影片", 40_000, movie: true), line("老师点名", 89_000)]
        let tx = askTranscript(sentences: lines, nowMs: 100_000, more: 1, focusEnabled: true)
        XCTAssertEqual(tx.front, "前文影片")
        XCTAssertEqual(tx.tail, "老师点名")
        XCTAssertNil(tx.focus)
        let short = askTranscript(sentences: lines, nowMs: 100_000, tailSec: 30,
                                  frontSec: 0, focusEnabled: true)
        XCTAssertEqual(short.front, "")
        XCTAssertEqual(short.tail, recentTranscript(sentences: lines, nowMs: 100_000, sec: 30))
        XCTAssertEqual(short.focus, [:])
    }

    func testEachSegmentCapsHintsWithoutDroppingText() {
        var lines: [TranscriptSentence] = []
        for start in [Int64(40_000), Int64(70_000)] {
            for i in 0..<40 {
                lines.append(line("甲", start + Int64(i), movie: i % 2 == 0))
            }
        }
        let tx = askTranscript(sentences: lines, nowMs: 100_000, focusEnabled: true)
        XCTAssertEqual(tx.front.count, 40)
        XCTAssertEqual(tx.tail.count, 40)
        for key in ["front", "tail"] {
            XCTAssertEqual(tx.focus?[key]?.count, 16)
            XCTAssertEqual(tx.focus?[key]?.last, [30, 1, 1])
        }
    }

    func testWireOmissionEmptyObjectAndMarkedRequests() throws {
        let gate = AskBody.gate(subject: "课", tail: "点名原句", names: ["同学"])
        XCTAssertNil(try json(gate)["focus"])
        XCTAssertEqual(gate.tail, "点名原句")
        XCTAssertNil(try json(.answer(subject: "", front: "", tail: "原文"))["focus"])
        let outline = AskBody.outline(subject: "", oldOutline: "", tail: "【片段】原文", movie: true,
                                      focus: [:])
        XCTAssertEqual((try json(outline)["focus"] as? [String: Any])?.count, 0)
        let marks = ["tail": [[0, 2, 2]]]
        let bodies: [AskBody] = [
            .answer(subject: "", front: "", tail: "原文", pre: true, focus: marks),
            .followup(subject: "", tail: "原文", prev: [], focus: marks),
            .recap(subject: "", tail: "原文", focus: marks)
        ]
        for body in bodies {
            let object = try json(body)
            XCTAssertEqual(object["tail"] as? String, "原文")
            XCTAssertEqual(object["focus"] as? [String: [[Int]]], marks)
        }
    }

    func testMusicIsEphemeral() throws {
        let data = try JSONEncoder().encode(line("课堂", 10, movie: true, music: true))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("suspectedMusic"))
        let restored = try JSONDecoder().decode(TranscriptSentence.self, from: data)
        XCTAssertFalse(restored.suspectedMusic)
        XCTAssertTrue(restored.movie)
    }
}
