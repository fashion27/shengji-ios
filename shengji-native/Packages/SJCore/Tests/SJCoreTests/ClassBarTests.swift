import XCTest
@testable import SJCore

final class ClassBarTests: XCTestCase {
    func testRunningNormal() {
        let m = classBar(ClassBarInput(elapsed: 2712))
        XCTAssertEqual(m.left, .pause)
        XCTAssertEqual(m.center, .clock("45:12"))
        XCTAssertTrue(m.showsPhoto)
        XCTAssertTrue(m.showsRecap)
        XCTAssertEqual(m.ask, .normal)
        XCTAssertFalse(m.showsDismiss)
        XCTAssertFalse(m.showsRetry)
        XCTAssertTrue(m.holdToEnd)
        XCTAssertTrue(m.backEnabled)
    }

    func testRunningUnseenAnswerShowsDot() {
        let m = classBar(ClassBarInput(elapsed: 60, hasAnswer: true, answerUnseen: true))
        XCTAssertEqual(m.ask, .dot)
    }

    func testPausedState() {
        let noAnswer = classBar(ClassBarInput(phase: .paused, elapsed: 2712))
        XCTAssertEqual(noAnswer.left, .resume)
        XCTAssertEqual(noAnswer.center, .paused("已暂停"))
        XCTAssertTrue(noAnswer.holdToEnd)
        XCTAssertTrue(noAnswer.showsPhoto)
        XCTAssertTrue(noAnswer.showsRecap)
        XCTAssertEqual(noAnswer.ask, .disabled(hint: "已暂停，暂时不能提问。"))

        let withAnswer = classBar(ClassBarInput(phase: .paused, elapsed: 2712, hasAnswer: true))
        XCTAssertEqual(withAnswer.ask, .dot)
    }

    func testInterruptedWithAndWithoutReason() {
        let withReason = classBar(ClassBarInput(phase: .interrupted(reason: "来电"), elapsed: 2712))
        XCTAssertEqual(withReason.center, .interrupted(title: "录音中断", detail: "已录 45:12 · 来电"))
        XCTAssertEqual(withReason.left, .resume)
        XCTAssertTrue(withReason.holdToEnd)
        XCTAssertTrue(withReason.showsPhoto)
        XCTAssertTrue(withReason.showsRecap)
        XCTAssertEqual(withReason.ask, .disabled(hint: "录音中断，暂时不能提问。"))

        let noReason = classBar(ClassBarInput(phase: .interrupted(reason: nil), elapsed: 2712))
        XCTAssertEqual(noReason.center, .interrupted(title: "录音中断", detail: "已录 45:12"))
    }

    func testCaptionDownAndReconnecting() {
        for link in [CaptionLink.down, CaptionLink.reconnecting] {
            let withAnswer = classBar(ClassBarInput(caption: link, hasAnswer: true))
            XCTAssertEqual(withAnswer.ask, .dot)

            let noAnswer = classBar(ClassBarInput(caption: link, hasAnswer: false))
            XCTAssertEqual(noAnswer.ask, .disabled(hint: "字幕未连接，暂时不能提问。"))
        }
    }

    func testAskDisabledPriority() {
        let m = classBar(ClassBarInput(phase: .interrupted(reason: "来电"), caption: .down))
        XCTAssertEqual(m.ask, .disabled(hint: "录音中断，暂时不能提问。"))
    }

    func testRollcallDetailsAndDismiss() {
        let prep = classBar(ClassBarInput(rollcall: .preparing))
        XCTAssertEqual(prep.center, .rollcall(title: "可能被点名", detail: "正在准备参考答案…"))
        XCTAssertTrue(prep.showsDismiss)
        XCTAssertFalse(prep.showsPhoto)
        XCTAssertFalse(prep.showsRecap)

        let ready = classBar(ClassBarInput(rollcall: .ready))
        XCTAssertEqual(ready.center, .rollcall(title: "可能被点名", detail: "查看题目与参考答案"))

        let failed = classBar(ClassBarInput(rollcall: .failed))
        XCTAssertEqual(failed.center, .rollcall(title: "可能被点名", detail: "未拿到答案 · 点此查看"))

        let pausedRollcall = classBar(ClassBarInput(phase: .paused, rollcall: .ready))
        XCTAssertEqual(pausedRollcall.left, .resume)
        XCTAssertEqual(pausedRollcall.center, .rollcall(title: "可能被点名", detail: "查看题目与参考答案"))

        let dismissed = classBar(ClassBarInput(elapsed: 2712, rollcall: .ready, rollcallDismissed: true, hasAnswer: true, answerUnseen: true))
        XCTAssertEqual(dismissed.center, .clock("45:12"))
        XCTAssertEqual(dismissed.ask, .dot)
        XCTAssertFalse(dismissed.showsDismiss)
    }

    func testRollcallWithCountdown() {
        let m = classBar(ClassBarInput(rollcall: .ready, endRemaining: 58))
        XCTAssertEqual(m.center, .rollcall(title: "可能被点名", detail: "查看题目与参考答案"))
        XCTAssertEqual(m.floatingCountdown, 58)
    }

    func testCountdownWithoutRollcall() {
        let m = classBar(ClassBarInput(elapsed: 2712, endRemaining: 42))
        XCTAssertEqual(m.center, .clock("45:12"))
        XCTAssertEqual(m.floatingCountdown, 42)
    }

    func testSaving() {
        let m = classBar(ClassBarInput(phase: .saving, elapsed: 2712, endRemaining: 10, notesUnsaved: true))
        XCTAssertEqual(m.left, .disabled)
        XCTAssertEqual(m.center, .saving("正在保存…"))
        XCTAssertNil(m.ask)
        XCTAssertFalse(m.showsPhoto)
        XCTAssertFalse(m.showsRecap)
        XCTAssertFalse(m.holdToEnd)
        XCTAssertFalse(m.backEnabled)
        XCTAssertNil(m.floatingCountdown)
        XCTAssertNil(m.redBar)
    }

    func testSaveFailedKinds() {
        let sessionOnly = classBar(ClassBarInput(phase: .saveFailed(.sessionOnly), endRemaining: 5, notesUnsaved: true))
        XCTAssertEqual(sessionOnly.center, .saveFailed(title: "课次没存上", detail: "录音已存好"))
        XCTAssertEqual(sessionOnly.left, .disabled)
        XCTAssertNil(sessionOnly.ask)
        XCTAssertTrue(sessionOnly.showsRetry)
        XCTAssertTrue(sessionOnly.backEnabled)
        XCTAssertFalse(sessionOnly.holdToEnd)
        XCTAssertNil(sessionOnly.floatingCountdown)
        XCTAssertNil(sessionOnly.redBar)
        XCTAssertEqual(homeSaveBanner(.sessionOnly), "没能保存 · 重试")

        let audio = classBar(ClassBarInput(phase: .saveFailed(.audio)))
        XCTAssertEqual(audio.center, .saveFailed(title: "录音没存好", detail: "请检查本机空间后重试"))
        XCTAssertTrue(audio.showsRetry)
        XCTAssertFalse(audio.backEnabled)
        XCTAssertEqual(homeSaveBanner(.audio), "录音没存好 · 重试")
        XCTAssertNil(homeSaveBanner(nil))
        XCTAssertEqual(homeSaveBanner(.sessionOnly, count: 2), "2 节课没能保存 · 重试")
        XCTAssertEqual(homeSaveBanner(.audio, count: 2), "2 节课录音没存好 · 重试")
    }

    func testEnded() {
        let m = classBar(ClassBarInput(phase: .ended, elapsed: 2712, rollcall: .ready, hasAnswer: true, answerUnseen: true, endRemaining: 12, notesUnsaved: true))
        XCTAssertEqual(m.left, .disabled)
        XCTAssertEqual(m.center, .ended("已下课"))
        XCTAssertFalse(m.showsPhoto)
        XCTAssertFalse(m.showsRecap)
        XCTAssertNil(m.ask)
        XCTAssertFalse(m.showsDismiss)
        XCTAssertFalse(m.showsRetry)
        XCTAssertNil(m.floatingCountdown)
        XCTAssertNil(m.redBar)
        XCTAssertFalse(m.holdToEnd)
        XCTAssertTrue(m.backEnabled)
    }

    func testResuming() {
        let m = classBar(ClassBarInput(phase: .resuming, elapsed: 2712))
        XCTAssertEqual(m.center, .resuming("正在恢复录音…"))
        XCTAssertEqual(m.left, .disabled)
        XCTAssertFalse(m.holdToEnd)
    }

    func testTabBarCollapsedHidesPhotoAndRecap() {
        let m = classBar(ClassBarInput(elapsed: 2712, place: .tabBarCollapsed))
        XCTAssertFalse(m.showsPhoto)
        XCTAssertFalse(m.showsRecap)
        XCTAssertEqual(m.ask, .normal)
    }

    func testRedBar() {
        let unsaved = classBar(ClassBarInput(notesUnsaved: true))
        XCTAssertEqual(unsaved.redBar, "笔记未保存，请检查本机空间")

        let saving = classBar(ClassBarInput(phase: .saving, notesUnsaved: true))
        XCTAssertNil(saving.redBar)
    }

    func testFollowupAllowed() {
        XCTAssertTrue(followupAllowed(phase: .running, caption: .ok))
        XCTAssertFalse(followupAllowed(phase: .interrupted(reason: nil), caption: .ok))
        XCTAssertFalse(followupAllowed(phase: .paused, caption: .ok))
        XCTAssertFalse(followupAllowed(phase: .running, caption: .reconnecting))
        XCTAssertFalse(followupAllowed(phase: .running, caption: .down))
    }

    func testBarClock() {
        XCTAssertEqual(barClock(0), "00:00")
        XCTAssertEqual(barClock(59), "00:59")
        XCTAssertEqual(barClock(2712), "45:12")
        XCTAssertEqual(barClock(3725), "1:02:05")
    }
}
