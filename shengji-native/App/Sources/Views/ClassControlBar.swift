import SwiftUI

// 上课页底部：拍投影（圆，单手够得着）/ 刚讲了啥 / 帮我答（系统蓝，最大）。三个分开的玻璃控件。
// 断网时刚讲了啥、帮我答变灰（重连中不算断网），拍投影照常；正在出答案或有没看的点名答案时主按钮是「看答案」，
// 断网也能点；暂停录音时主按钮换成红色「继续录音」。

struct ClassControlBar: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI

    /// 主按钮此刻是「看答案」：只打开已有答案，不发新请求
    private var showsAnswer: Bool {
        controller.isAsking || ui.answerUnseen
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
                .disabled(!controller.canAskNow)

                Button {
                    controller.recap()
                } label: {
                    Label("刚讲了啥", systemImage: "clock.arrow.circlepath")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .disabled(!controller.canStartAsk)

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
                    .tint(.red)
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
private func mainAction(controller: ClassController, ui: ClassUI) {
    if ui.answerUnseen && !controller.isAsking {
        ui.openRollcallAnswer(controller)
    } else {
        controller.onAskTapped()
    }
}

// MARK: 上课附属条

// 收起上课页后，标签栏上方的附属条：左边图标 + 课名 + 一行状态，点一下回到上课页；右边一个按钮。
// 同一时间只显示一种状态，优先级：下课倒计时 > 录音异常 > 点名 > 平常。

struct ClassAccessory: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    private var hasPendingRollcall: Bool {
        ui.hasPendingRollcall(controller) || ui.answerUnseen
            || (controller.roundPreview?.called == true && controller.modal != .answer)
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            content(now: context.date)
        }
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
                        Text(controller.displayTitle)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if placement != .inline {
                            Text(subtitle(current))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(controller.displayTitle)，\(subtitle(current))，回到上课页")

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
        // 倒计时最先：录音 60 秒内就要停，延长入口必须一直在（暂停时不会倒数，录音停了的提示不受影响）
        if let remain = ui.endRemaining(now: now) { return .countdown(remain) }
        if controller.recordingStopped { return .problem("录音停了 · 点这里处理") }
        if !controller.errorText.isEmpty {
            if controller.micDenied { return .problem("请允许使用麦克风 · 点这里处理") }
            if controller.hasConfigError { return .problem("连不上字幕服务 · 点这里处理") }
            if controller.isPaused { return .problem("没能继续录音 · 点这里处理") }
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
                .symbolEffect(.variableColor.iterative, isActive: controller.isRunning && !controller.isPaused)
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
            return remain == 0 && ui.photoBusySince != nil ? "正在保存照片" : "\(remain) 秒后停止录音"
        case .normal:
            if controller.isOffline { return "离线 · \(controller.recordingSubtitle)" }
            if controller.isReconnecting { return "重连中 · \(controller.recordingSubtitle)" }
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
            .fontWeight(.semibold)
        case .countdown:
            Button("延长 10 分") {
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
                Button(showsAnswer ? "看答案" : "帮我答") {
                    mainAction(controller: controller, ui: ui)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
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
        .tint(.red)
        .fontWeight(.semibold)
        .disabled(controller.statusText == "恢复中")
    }
}
