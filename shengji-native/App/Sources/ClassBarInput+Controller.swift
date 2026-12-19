import Foundation
import SJCore

extension ClassBarInput {
    @MainActor
    init(controller: ClassController, ui: ClassUI, now: Date, place: BarPlace) {
        let phase: RecPhase
        // 上一节没存上、新一节已开课：录音条照常显示本节状态，没存上的那节只在首页挂着
        if !controller.isInClass {
            if let failure = controller.endFailure {
                phase = .saveFailed(failure)
            } else {
                phase = .ended
            }
        } else if controller.recordingStopped {
            phase = .interrupted(reason: nil)
        } else if controller.audioInterrupted {
            phase = .interrupted(reason: "等待恢复")
        } else if controller.isPaused {
            phase = controller.statusText == "恢复中" ? .resuming : .paused
        } else {
            phase = .running
        }

        let caption: CaptionLink
        if controller.hasConfigError {
            caption = .down
        } else {
            switch controller.linkState {
            case .live:
                caption = .ok
            case .connecting, .reconnecting:
                caption = .reconnecting
            case .offline, .stopped:
                caption = .down
            }
        }

        let rollcall: RollcallPrep?
        if ui.hasPendingRollcall(controller) {
            switch ui.rollcallState(controller) {
            case .preparing:
                rollcall = .preparing
            case .ready:
                rollcall = .ready
            case .failed:
                rollcall = .failed
            }
        } else {
            rollcall = nil
        }

        let hasAnswer = (controller.activeSheet != nil && !(controller.activeSheet!.isHistory))
            || ui.answerUnseen

        self.init(
            phase: phase,
            elapsed: controller.elapsedSeconds,
            caption: caption,
            rollcall: rollcall,
            rollcallDismissed: false,
            hasAnswer: hasAnswer,
            answerUnseen: ui.answerUnseen,
            endRemaining: ui.endRemaining(now: now),
            notesUnsaved: false,
            place: place
        )
    }
}
