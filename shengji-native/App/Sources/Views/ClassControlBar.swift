import SwiftUI

// 上课页底部：拍投影（圆，单手够得着）/ 刚讲了啥 / 帮我答（系统蓝，最大）。三个分开的玻璃控件。
// 断网时帮我答变灰（重连中不算断网），拍投影照常；正在出答案或有没看的点名答案时主按钮是「看答案」，
// 断网也能点，被点名的答案用橙色；暂停或录音中断时主按钮换成蓝色「继续录音」，拍照和「刚讲了啥」照常能用
// （只总结已录的内容）。

struct ClassControlBar: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI
    @ObservedObject private var clock: ClassClock

    init(controller: ClassController, ui: ClassUI) {
        self.controller = controller
        self.ui = ui
        self._clock = ObservedObject(initialValue: controller.clock)
    }

    /// 主按钮此刻是「看答案」：只打开已有答案，不发新请求
    private var showsAnswer: Bool {
        controller.isAsking || ui.answerUnseen
    }

    /// 被点名的答案：「看答案」用橙色
    private var rollcallAnswer: Bool {
        ui.answerUnseen || (controller.isAsking && controller.answerIsRollcall)
    }

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    controller.modal = .camera
                } label: {
                    Image(systemName: "camera")
                        .font(.title3)
                        .frame(width: 56, height: 56)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .accessibilityLabel("拍投影")
                .disabled(!controller.canTakePhoto)

                Button {
                    controller.recap()
                } label: {
                    Label("刚讲了啥", systemImage: "clock.arrow.circlepath")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .disabled(!controller.canRecap)

                if controller.isPaused {
                    Button {
                        Task { await controller.resumeClass() }
                    } label: {
                        Text("继续录音")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
                    .disabled(controller.statusText == "恢复中")
                } else {
                    Button {
                        mainAction(controller: controller, ui: ui)
                    } label: {
                        Text(showsAnswer ? "看答案" : "帮我答")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
                    .tint(showsAnswer && rollcallAnswer ? Color.orange : Color.accentColor)
                    .disabled(!showsAnswer && !controller.canStartAsk)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }
}

/// 主按钮：有没看的点名答案就打开它；否则交给 onAskTapped（正在出答案时它只重新弹出答案）
@MainActor
func mainAction(controller: ClassController, ui: ClassUI) {
    if ui.answerUnseen && !controller.isAsking {
        ui.openRollcallAnswer(controller)
    } else {
        controller.onAskTapped()
    }
}

// MARK: 上课附属条

// 收起上课页后，标签栏上方的附属条：左边图标 + 课名 + 一行状态，点一下回到上课页；右边一个按钮。
// 同一时间只显示一种状态，优先级：录音中断 > 下课倒计时 > 其他异常 > 点名 > 平常。
// 平常只一行「世界通史 · 45:12」；倒计时第一行「58 秒后停止并保存」，第二行课名。

struct ClassAccessory: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI
    @ObservedObject private var clock: ClassClock

    init(controller: ClassController, ui: ClassUI) {
        self.controller = controller
        self.ui = ui
        self._clock = ObservedObject(initialValue: controller.clock)
    }
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    private var hasPendingRollcall: Bool {
        ui.hasPendingRollcall(controller) || ui.answerUnseen
            || (controller.roundPreview?.called == true && controller.modal != .answer)
    }

    var body: some View {
        ClassBarView(
            controller: controller,
            ui: ui,
            place: placement == .inline ? .tabBarCollapsed : .tabBarShown
        )
    }

    @ViewBuilder
    private func content(now: Date) -> some View {
        let current = state(now: now)
        HStack(spacing: 10) {
            Button {
                ui.showClass = true
            } label: {
                HStack(spacing: 10) {
                    icon(current)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(headline(current))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if placement != .inline, let sub = secondLine(current) {
                            Text(sub)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(Color.primary.opacity(0.7))
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(controller.displayTitle)，\(subtitle(current))，回到上课页")
            .accessibilityHint("回到上课页")

            trailingButton(current)
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
    }

    private enum Status {
        case problem(String)
        case rollcall(RollcallAnswerState)
        case countdown(Int)
        case normal
    }

    private func state(now: Date) -> Status {
        // 录音中断最先（已中断就不会倒数）；倒计时其次：录音 60 秒内就要停，延长入口必须一直在
        if controller.recordingStopped { return .problem(controller.recordingSubtitle) }
        if let remain = ui.endRemaining(now: now) { return .countdown(remain) }
        if !controller.errorText.isEmpty {
            if controller.micDenied { return .problem("请允许使用麦克风 · 点这里处理") }
            if controller.hasConfigError { return .problem("字幕连接失败 · 录音仍在继续") }
            if controller.isPaused { return .problem("暂时无法继续录音 · 点这里查看") }
            return .problem("出了点问题 · 点这里查看")
        }
        if hasPendingRollcall { return .rollcall(ui.rollcallState(controller)) }
        return .normal
    }

    @ViewBuilder
    private func icon(_ state: Status) -> some View {
        switch state {
        case .problem:
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
        case .rollcall:
            Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
        case .countdown:
            Image(systemName: "clock").foregroundStyle(.secondary)
        case .normal:
            Image(systemName: "waveform")
                .foregroundStyle(controller.isPaused ? Color.secondary : Color.red)
                .symbolEffect(.variableColor.iterative, isActive: controller.hearsVoice)
        }
    }

    /// 第一行：倒计时写秒数，平常写「课名 · 时长」，其余写课名
    private func headline(_ state: Status) -> String {
        switch state {
        case .countdown(let remain):
            return remain == 0 && ui.photoBusySince != nil ? "正在保存照片" : "\(remain) 秒后停止并保存"
        case .normal:
            if controller.isPaused { return controller.displayTitle }
            return "\(controller.displayTitle) · \(recordingClock(controller.elapsedSeconds))"
        default:
            return controller.displayTitle
        }
    }

    /// 第二行：平常（录音中）只有一行，没有第二行
    private func secondLine(_ state: Status) -> String? {
        switch state {
        case .countdown:
            return controller.displayTitle
        case .normal:
            if controller.isPaused { return controller.recordingSubtitle }
            return controller.captionLinkNote
        default:
            return subtitle(state)
        }
    }

    private func subtitle(_ state: Status) -> String {
        switch state {
        case .problem(let text):
            return text
        case .rollcall(let answer):
            switch answer {
            case .preparing: return "可能点到你 · 正在准备"
            case .ready: return "可能点到你 · 答案好了"
            case .failed: return "可能点到你 · 没拿到答案"
            }
        case .countdown(let remain):
            return remain == 0 && ui.photoBusySince != nil ? "正在保存照片" : "\(remain) 秒后停止并保存"
        case .normal:
            if let note = controller.captionLinkNote { return "\(controller.recordingSubtitle) · \(note)" }
            return controller.recordingSubtitle
        }
    }

    @ViewBuilder
    private func trailingButton(_ state: Status) -> some View {
        switch state {
        case .problem:
            if controller.isPaused {
                resumeButton
            }
        case .rollcall(let answer):
            Button(answer == .ready ? "看答案" : "查看") {
                ui.openRollcallAnswer(controller)
                if controller.modal != .answer { ui.showClass = true }
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(.orange)
            .fontWeight(.semibold)
        case .countdown:
            Button("延长 10 分钟") {
                let newEnd = ui.extendClass(controller)
                controller.showToast("已延长到 \(hourMinute.string(from: newEnd))")
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .fontWeight(.semibold)
        case .normal:
            if controller.isPaused {
                resumeButton
            } else {
                let showsAnswer = controller.isAsking || ui.answerUnseen
                let rollcall = ui.answerUnseen || (controller.isAsking && controller.answerIsRollcall)
                Button(showsAnswer ? "看答案" : "帮我答") {
                    mainAction(controller: controller, ui: ui)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(showsAnswer && rollcall ? Color.orange : Color.accentColor)
                .fontWeight(.semibold)
                .disabled(!showsAnswer && !controller.canStartAsk)
            }
        }
    }

    private var resumeButton: some View {
        Button("继续录音") {
            Task { await controller.resumeClass() }
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .fontWeight(.semibold)
        .disabled(controller.statusText == "恢复中")
    }
}
