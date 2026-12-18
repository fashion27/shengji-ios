import Foundation
import XCTest
@testable import SJCore

/// 虚构称呼和时钟。所有场景都只走本机匹配器。
final class PinyinFuzzyTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    func testOptInInitialsAndFinalsInBothDirections() {
        let pairs = [("周禾", "邹禾"), ("陈禾", "岑禾"), ("诗禾", "思禾"),
                     ("方禾", "帆禾"), ("程禾", "陈禾"), ("星禾", "新禾"), ("南禾", "蓝禾")]
        for (a, b) in pairs {
            for (name, heard) in [(a, b), (b, a)] {
                var matcher = PinyinMatcher(names: [name])
                XCTAssertFalse(matcher.fuzzy)
                let line = "请\(heard)同学回答。"
                XCTAssertNil(matcher.match(in: line), line)
                matcher.fuzzy = true
                XCTAssertEqual(matcher.match(in: line), name, line)
                XCTAssertEqual(matcher.match(in: "\(heard)你怎么看？"), name)
                XCTAssertEqual(matcher.match(in: "下一位\(heard)你来说说。"), name)
                matcher.fuzzy = false
                XCTAssertNil(matcher.match(in: line))
            }
        }
    }

    func testExactMatchesTakePriorityAcrossTargetsAndClauses() {
        var matcher = PinyinMatcher(names: ["星禾", "新河", "新禾", "北风"])
        matcher.fuzzy = true
        XCTAssertEqual(matcher.match(in: "请新禾回答。"), "新禾")
        matcher.updateNames(["星禾", "新河", "北风"])
        XCTAssertEqual(matcher.match(in: "请新禾回答。"), "新河")
        matcher.updateNames(["星禾", "北风"])
        XCTAssertEqual(matcher.match(in: "请新禾回答。北风。"), "北风")
        XCTAssertEqual(matcher.match(in: "请新禾回答。北峰。"), "北风")
        XCTAssertEqual(matcher.match(in: "星河"), "星禾")
    }

    func testNoFuzzyHitForNarrationAmbiguousRequestsOrCrossClauseSounds() {
        var matcher = PinyinMatcher(names: ["星禾"])
        matcher.fuzzy = true
        for line in ["新禾", "新禾来了。", "新禾回答了问题。", "新禾回答过。", "请看新禾的图。",
                     "请大家评价新禾。", "新禾。请回答。", "新禾，请回答。", "新禾 请回答。",
                     "请新，禾回答。", "请新 禾回答。", "请新🌱禾回答。", "请新甲禾回答。",
                     "请新he回答。", "请xin禾回答。", "请信号回答。"] {
            XCTAssertNil(matcher.match(in: line), line)
        }
        matcher.updateNames(["新禾", "鑫河"])
        XCTAssertNil(matcher.match(in: "请星河回答。"))
        matcher.updateNames(["星禾", "周禾"])
        XCTAssertNil(matcher.match(in: "请新禾回答。邹禾你来讲讲。"))
    }

    func testSingleCharacterAndLatinNamesKeepExistingRules() {
        var matcher = PinyinMatcher(names: ["星", "Zhou", "A星"])
        matcher.fuzzy = true
        XCTAssertNil(matcher.match(in: "请新回答。"))
        XCTAssertNil(matcher.match(in: "请Zou回答。"))
        XCTAssertNil(matcher.match(in: "请AZhou回答。"))
        XCTAssertNil(matcher.match(in: "请A新回答。"))
        XCTAssertEqual(matcher.match(in: "请星回答。"), "星")
        XCTAssertEqual(matcher.match(in: "请ZHOU回答。"), "Zhou")
    }

    func testApproximateHitUsesTheSameDeadlineRollbackAndCooldown() {
        var matcher = PinyinMatcher(names: ["星禾"])
        matcher.fuzzy = true
        XCTAssertNil(matcher.feed(key: "a", text: "请新禾回答", fin: false, now: t0))
        XCTAssertNil(matcher.poll(now: t0.addingTimeInterval(0.249)))
        XCTAssertEqual(matcher.poll(now: t0.addingTimeInterval(0.25)), "星禾")
        XCTAssertNil(matcher.feed(key: "a", text: "请星禾回答", fin: true, now: t0.addingTimeInterval(0.3)))
        matcher.retractPendingGate(key: "a", name: "星禾")
        XCTAssertEqual(matcher.feed(key: "a", text: "星禾", fin: true, now: t0.addingTimeInterval(0.4)), "星禾")
        XCTAssertNil(matcher.feed(key: "b", text: "新禾你说说", fin: true, now: t0.addingTimeInterval(1)))
    }

    func testRetractionDisableAndHotUpdateInvalidateOnlyUnconfirmedFuzzyCandidates() {
        var matcher = PinyinMatcher(names: ["星禾", "北风"])
        matcher.fuzzy = true
        XCTAssertNil(matcher.feed(key: "a", text: "请新禾回答", fin: false, now: t0))
        XCTAssertNil(matcher.feed(key: "a", text: "新禾", fin: false, now: t0.addingTimeInterval(0.2)))
        XCTAssertNil(matcher.nextDeadline())
        XCTAssertNil(matcher.feed(key: "b", text: "新禾你怎么看", fin: false, now: t0))
        matcher.updateNames(["星禾", "北风", "新禾"])
        XCTAssertNil(matcher.nextDeadline())
        matcher.updateNames(["星禾", "北风"])
        XCTAssertNil(matcher.feed(key: "c", text: "新禾你说说", fin: false, now: t0))
        XCTAssertNil(matcher.feed(key: "d", text: "北风", fin: false, now: t0))
        matcher.fuzzy = false
        XCTAssertEqual(matcher.pollHit(now: t0.addingTimeInterval(0.25))?.key, "d")
        XCTAssertNil(matcher.nextDeadline())
    }
}
