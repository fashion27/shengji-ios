import Foundation
import XCTest
@testable import SJCore

/// 只用合成字幕和传入的时钟，不依赖定时器、麦克风或网络。
final class PinyinDeadlineTests: XCTestCase {
    private let key = "1:1:7"
    private let next = "1:2:7"

    private func at(_ seconds: TimeInterval) -> Date {
        Date(timeIntervalSince1970: 1_700_000_000 + seconds)
    }

    func testSingleInterimFiresAtQuarterSecondWithoutAnotherPacket() {
        var matcher = PinyinMatcher(raw: "Ava")
        XCTAssertNil(matcher.nextDeadline())
        XCTAssertNil(matcher.feed(key: key, text: "Ava", fin: false, now: at(0)))
        XCTAssertEqual(matcher.nextDeadline(), at(0.25))
        XCTAssertNil(matcher.poll(now: at(0.249)))
        let hit = matcher.pollHit(now: at(0.25))
        XCTAssertEqual(hit?.key, key)
        XCTAssertEqual(hit?.name, "Ava")
        XCTAssertNil(matcher.nextDeadline())
        XCTAssertNil(matcher.poll(now: at(0.4)))
        XCTAssertNil(matcher.feed(key: key, text: "Ava?", fin: true, now: at(0.7)))
        XCTAssertNil(matcher.feed(key: key, text: "Ava?", fin: true, now: at(25)))
    }

    func testEarlierFinalAndConcurrentWakeDoNotDoubleFire() {
        for elapsed in [0.1, 0.25, 0.85] {
            var matcher = PinyinMatcher(names: ["Ava"])
            XCTAssertNil(matcher.feed(key: key, text: "Ava", fin: false, now: at(0)))
            XCTAssertEqual(matcher.feed(key: key, text: "Ava, please.", fin: true, now: at(elapsed)), "Ava")
            XCTAssertNil(matcher.poll(now: at(1)))
            XCTAssertNil(matcher.nextDeadline())
        }
    }

    func testInterimGrowthKeepsDeadlineButNameChangeRestartsIt() {
        var matcher = PinyinMatcher(names: ["Ava", "Neo"])
        XCTAssertNil(matcher.feed(key: key, text: "Ava", fin: false, now: at(0)))
        XCTAssertNil(matcher.feed(key: key, text: "Ava, please", fin: false, now: at(0.1)))
        XCTAssertEqual(matcher.nextDeadline(), at(0.25))
        XCTAssertNil(matcher.feed(key: key, text: "Neo", fin: false, now: at(0.2)))
        XCTAssertNil(matcher.poll(now: at(0.25)))
        XCTAssertEqual(matcher.nextDeadline(), at(0.2).addingTimeInterval(0.25))
        XCTAssertEqual(matcher.poll(now: at(0.46)), "Neo")
    }

    func testRetractionsAndRewritesDisarmPendingDeadline() {
        for revision in ["", "  ", "No name here."] {
            for final in [false, true] {
                var matcher = PinyinMatcher(names: ["Ava"])
                XCTAssertNil(matcher.feed(key: key, text: "Ava", fin: false, now: at(0)))
                XCTAssertNil(matcher.feed(key: key, text: revision, fin: final, now: at(0.24)))
                XCTAssertNil(matcher.nextDeadline())
                XCTAssertNil(matcher.poll(now: at(0.3)))
                XCTAssertEqual(matcher.feed(key: key, text: "Ava?", fin: true, now: at(0.4)), "Ava")
            }
        }
    }

    func testDisarmingForPauseRotationOrMoviePreservesConfirmedCooldown() {
        var matcher = PinyinMatcher(names: ["Ava","Neo"])
        XCTAssertEqual(matcher.feed(key: key, text: "Ava", fin: true, now: at(0)), "Ava")
        XCTAssertNil(matcher.feed(key: "1:1:8", text: "Neo", fin: false, now: at(0.1)))
        matcher.clearPending()
        XCTAssertNil(matcher.nextDeadline())
        XCTAssertNil(matcher.poll(now: at(1)))
        XCTAssertNil(matcher.feed(key: next, text: "Ava", fin: true, now: at(5)))
        XCTAssertEqual(matcher.feed(key: "2:1:8", text: "Neo", fin: true, now: at(5)), "Neo")
        XCTAssertNil(matcher.feed(key: key, text: "Ava", fin: true, now: at(20)))
        XCTAssertEqual(matcher.feed(key: next, text: "Ava", fin: true, now: at(20)), "Ava")
    }

    func testCoalescedWakeSkipsCooldownAndReturnsCorrectSentence() {
        var matcher = PinyinMatcher(names: ["Ava","Neo"])
        XCTAssertEqual(matcher.feed(key: key, text: "Ava", fin: true, now: at(0)), "Ava")
        XCTAssertNil(matcher.feed(key: "1:1:8", text: "Ava", fin: false, now: at(1)))
        XCTAssertNil(matcher.feed(key: "1:1:9", text: "Neo", fin: false, now: at(1.1)))
        XCTAssertEqual(matcher.nextDeadline(), at(1.25))
        let hit = matcher.pollHit(now: at(1.5))
        XCTAssertEqual(hit?.key, "1:1:9")
        XCTAssertEqual(hit?.name, "Neo")
        XCTAssertNil(matcher.nextDeadline())
    }

    func testRejectedAndRetractedGateHaveDifferentDeduplicationRules() {
        var matcher = PinyinMatcher(names: ["Ava"])
        XCTAssertNil(matcher.feed(key: key, text: "Ava", fin: false, now: at(0)))
        XCTAssertEqual(matcher.poll(now: at(0.25)), "Ava")
        matcher.rollbackCooldown(for: "Ava")
        XCTAssertNil(matcher.feed(key: key, text: "Ava", fin: true, now: at(0.5)))
        XCTAssertNil(matcher.feed(key: next, text: "Ava", fin: false, now: at(0.6)))
        XCTAssertEqual(matcher.poll(now: at(0.9)), "Ava")
        matcher.retractPendingGate(key: next, name: "Ava")
        XCTAssertEqual(matcher.feed(key: next, text: "Ava", fin: true, now: at(1)), "Ava")
        XCTAssertNil(matcher.poll(now: at(20)))
    }

    func testHotUpdateRemovesObsoleteDeadlineAndKeepsOthers() {
        var matcher = PinyinMatcher(names: ["Ava","Neo"])
        XCTAssertNil(matcher.feed(key: key, text: "Ava", fin: false, now: at(0)))
        XCTAssertNil(matcher.feed(key: next, text: "Neo", fin: false, now: at(0.5)))
        matcher.updateNames(["Neo"])
        XCTAssertEqual(matcher.nextDeadline(), at(0.75))
        XCTAssertEqual(matcher.poll(now: at(0.75)), "Neo")
        XCTAssertNil(matcher.nextDeadline())
    }

    func testExplicitLegacyTimingAndSingleCharacterLiteralMatch() {
        var matcher = PinyinMatcher(names: ["林"], stableFor: ClassroomConstants.nameStableSec)
        XCTAssertNil(matcher.feed(key: key, text: "邻", fin: false, now: at(0)))
        XCTAssertNil(matcher.nextDeadline())
        XCTAssertNil(matcher.feed(key: key, text: "林", fin: false, now: at(1)))
        XCTAssertNil(matcher.poll(now: at(1.25)))
        XCTAssertEqual(matcher.poll(now: at(1.61)), "林")
    }
}
