import XCTest
@testable import SJCore

final class HoldToEndTests: XCTestCase {
    func testQuickTap() {
        var h = HoldToEnd()
        XCTAssertEqual(h.down(at: 0), [])
        XCTAssertEqual(h.up(at: 0.1), [.tap])
    }

    func testExactTapThresholdCancelsRing() {
        var h = HoldToEnd()
        XCTAssertEqual(h.down(at: 0), [])
        XCTAssertEqual(h.up(at: 0.15), [.ringStarted, .cancel])
    }

    func testHalfFilledReleaseCancels() {
        var h = HoldToEnd()
        XCTAssertEqual(h.down(at: 0), [])
        XCTAssertEqual(h.tick(at: 0.2), [.ringStarted])
        XCTAssertEqual(h.up(at: 0.8), [.cancel])
    }

    func testFilledThenConfirmEnd() {
        var h = HoldToEnd()
        XCTAssertEqual(h.down(at: 0), [])
        XCTAssertEqual(h.tick(at: 0.2), [.ringStarted])
        XCTAssertEqual(h.tick(at: 1.4), [.filled])
        XCTAssertEqual(h.up(at: 2.0), [.confirmEnd])
    }

    func testUpWithoutTickEmitsMissingEvents() {
        var h = HoldToEnd()
        XCTAssertEqual(h.down(at: 0), [])
        XCTAssertEqual(h.up(at: 1.5), [.ringStarted, .filled, .confirmEnd])
    }

    func testSingleTickCrossesBothThresholds() {
        var h = HoldToEnd()
        XCTAssertEqual(h.down(at: 0), [])
        XCTAssertEqual(h.tick(at: 1.5), [.ringStarted, .filled])
    }

    func testSlideOutCancelsAndSuppressesUp() {
        var h = HoldToEnd()
        XCTAssertEqual(h.down(at: 0), [])
        XCTAssertEqual(h.tick(at: 0.3), [.ringStarted])
        XCTAssertEqual(h.moved(dx: 15, dy: 15, at: 0.4), [.cancel])
        XCTAssertEqual(h.up(at: 2.0), [])
    }

    func testSlideAtExactSlopDoesNotCancel() {
        var h = HoldToEnd()
        XCTAssertEqual(h.down(at: 0), [])
        XCTAssertEqual(h.moved(dx: 12, dy: 16, at: 0.1), [])
    }

    func testSlideOutAfterFilledCancels() {
        var h = HoldToEnd()
        XCTAssertEqual(h.down(at: 0), [])
        XCTAssertEqual(h.tick(at: 1.5), [.ringStarted, .filled])
        XCTAssertEqual(h.moved(dx: 30, dy: 0, at: 1.6), [.cancel])
        XCTAssertEqual(h.up(at: 2.0), [])
    }

    func testDisabledReturnsEmptyAndClearsState() {
        var h = HoldToEnd(enabled: false)
        XCTAssertEqual(h.down(at: 0), [])
        XCTAssertEqual(h.tick(at: 2.0), [])
        XCTAssertEqual(h.up(at: 2.0), [])
        XCTAssertEqual(h.progress(at: 1.0), 0)

        h.enabled = true
        XCTAssertEqual(h.down(at: 0), [])
        XCTAssertEqual(h.tick(at: 0.3), [.ringStarted])
        h.enabled = false
        XCTAssertEqual(h.progress(at: 0.5), 0)
        h.enabled = true
        XCTAssertEqual(h.up(at: 2.0), [])
    }

    func testRepeatedTickDoesNotDuplicate() {
        var h = HoldToEnd()
        XCTAssertEqual(h.down(at: 0), [])
        XCTAssertEqual(h.tick(at: 1.4), [.ringStarted, .filled])
        XCTAssertEqual(h.tick(at: 1.5), [])
    }

    func testProgress() {
        var h = HoldToEnd()
        XCTAssertEqual(h.down(at: 0), [])
        XCTAssertEqual(h.progress(at: 0.1), 0, accuracy: 0.0001)
        XCTAssertEqual(h.progress(at: 0.75), 0.5, accuracy: 0.0001)
        XCTAssertEqual(h.progress(at: 5.0), 1.0, accuracy: 0.0001)
    }

    func testTwoConsecutiveTaps() {
        var h = HoldToEnd()
        XCTAssertEqual(h.down(at: 0), [])
        XCTAssertEqual(h.up(at: 0.1), [.tap])
        XCTAssertEqual(h.down(at: 1.0), [])
        XCTAssertEqual(h.up(at: 1.08), [.tap])
    }

    func testSecondDownWhileHolding() {
        var h = HoldToEnd()
        XCTAssertEqual(h.down(at: 0), [])
        XCTAssertEqual(h.down(at: 0.05), [])
        XCTAssertEqual(h.tick(at: 0.3), [.ringStarted])
        XCTAssertEqual(h.down(at: 0.4), [.cancel])
        XCTAssertEqual(h.up(at: 0.45), [.tap])
    }

    func testBackwardsTimeClampedToZero() {
        var h = HoldToEnd()
        XCTAssertEqual(h.down(at: 5.0), [])
        XCTAssertEqual(h.progress(at: 4.0), 0)
        XCTAssertEqual(h.up(at: 4.5), [.tap])
    }

    func testSlideOutThenQuickReleaseDoesNotTap() {
        var h = HoldToEnd()
        XCTAssertEqual(h.down(at: 0), [])
        XCTAssertEqual(h.moved(dx: 25, dy: 0, at: 0.04), [.cancel])
        XCTAssertEqual(h.moved(dx: 30, dy: 5, at: 0.07), [])
        XCTAssertEqual(h.up(at: 0.1), [])
        // 解锁后下一次轻点正常生效
        XCTAssertEqual(h.down(at: 1.0), [])
        XCTAssertEqual(h.up(at: 1.08), [.tap])
    }

    func testSlideOutThenHoldTwoSecondsDoesNotStartRingOrFill() {
        var h = HoldToEnd()
        XCTAssertEqual(h.down(at: 0), [])
        XCTAssertEqual(h.moved(dx: 25, dy: 0, at: 0.05), [.cancel])
        XCTAssertEqual(h.down(at: 0.1), [])
        XCTAssertEqual(h.tick(at: 0.5), [])
        XCTAssertEqual(h.tick(at: 2.05), [])
        XCTAssertEqual(h.progress(at: 2.05), 0)
        XCTAssertEqual(h.up(at: 2.1), [])
    }
}
