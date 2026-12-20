import SJCore
import SwiftUI

/// 新录音条（全 App 共用）：上课页底部自己画，别的标签页放在 tabViewBottomAccessory 里。
struct ClassBarView: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI
    @ObservedObject private var clock: ClassClock
    let place: BarPlace
    var accent: Color? = nil
    var onCenterTap: (() -> Void)? = nil
    var onRetrySave: (() -> Void)? = nil

    init(
        controller: ClassController,
        ui: ClassUI,
        place: BarPlace,
        accent: Color? = nil,
        onCenterTap: (() -> Void)? = nil,
        onRetrySave: (() -> Void)? = nil
    ) {
        self.controller = controller
        self.ui = ui
        self._clock = ObservedObject(initialValue: controller.clock)
        self.place = place
        self.accent = accent
        self.onCenterTap = onCenterTap
        self.onRetrySave = onRetrySave
    }

    private var resolvedAccent: Color {
        if let accent { return accent }
        let book = CourseArtStore.shared.color(for: controller.displayTitle)
        return Color(rgb: BookPalette(book: book).block)
    }

    @State private var barID = UUID()
    @State private var hold = HoldToEnd()
    @State private var isPressing = false
    @State private var showRing = false
    @State private var ringProgress: Double = 0
    @State private var showFilledBubble = false
    @State private var filledTrigger = 0
    @State private var holdTask: Task<Void, Never>?

    private var dotColor: Color {
        Color(red: 1.0, green: 163.0 / 255.0, blue: 42.0 / 255.0)
    }

    private var errTextColor: Color {
        Color(red: 1.0, green: 179.0 / 255.0, blue: 173.0 / 255.0)
    }

    private var rollcallSubColor: Color {
        Color(red: 231.0 / 255.0, green: 199.0 / 255.0, blue: 154.0 / 255.0)
    }

    private var pausedTitleColor: Color {
        Color(red: 1.0, green: 0.78, blue: 0.35)
    }

    /// 标签栏上方的小条高度有限，系统自己画玻璃底：按钮缩小、不画自己的胶囊底、不放倒计时行
    private var inAccessory: Bool { place != .classPage }
    private var mainSize: CGFloat { inAccessory ? 34 : 46 }
    private var sideSize: CGFloat { inAccessory ? 30 : 40 }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let input = ClassBarInput(controller: controller, ui: ui, now: context.date, place: place)
            let model = classBar(input)
            barStack(model: model, elapsed: input.elapsed)
        }
        .sensoryFeedback(.impact, trigger: filledTrigger)
        .onDisappear {
            stopHoldLoop()
        }
        .confirmationDialog("下课并保存？", isPresented: $ui.confirmEndFromBar, titleVisibility: .visible) {
            Button("下课并保存", role: .destructive) {
                controller.endClass()
                // 答案页开着、或者没存上：上课页留着（和到点自动下课同一规则）
                ui.reset(keepClassView: controller.modal == .answer || controller.endFailure != nil)
            }
            Button("继续上课", role: .cancel) {}
        } message: {
            Text("已录 \(barClock(controller.elapsedSeconds))")
        }
        .trackExtraSheet(ui, id: "classbar.confirmEnd.\(barID)", active: ui.confirmEndFromBar) {
            ui.confirmEndFromBar = false
        }
    }

    @ViewBuilder
    private func barStack(model: ClassBarModel, elapsed: Int) -> some View {
        let isInterrupted: Bool = {
            if case .interrupted = model.center { return true }
            if case .saveFailed = model.center { return true }
            return false
        }()
        let isRollcall: Bool = {
            if case .rollcall = model.center { return true }
            return false
        }()

        VStack(spacing: 8) {
            if let red = model.redBar {
                Text(red)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.red.opacity(0.9), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            if let remain = model.floatingCountdown, !inAccessory {
                countdownRow(remain: remain)
            }

            HStack(spacing: 8) {
                leftButton(model: model)
                if inAccessory, let remain = model.floatingCountdown {
                    // 小条里放不下浮层：有倒计时时右边换成 +10（不放 ×）；同时有点名时保留点名入口，第二行显示倒计时
                    if case let .rollcall(title, _) = model.center {
                        Button {
                            ui.openRollcallAnswer(controller)
                        } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 4) {
                                    Image(systemName: "hand.raised.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.orange)
                                    Text(title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                }
                                Text(countdownText(remain))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(rollcallSubColor)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                            }
                            .padding(.leading, 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button {
                            ui.showClass = true
                        } label: {
                            Text(countdownText(remain))
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("回到上课页")
                    }
                    extendButton
                } else {
                    centerArea(model: model, elapsed: elapsed, isRollcall: isRollcall)
                    trailingButtons(model: model, isRollcall: isRollcall)
                }
            }
            .padding(.horizontal, inAccessory ? 4 : 8)
            .padding(.vertical, inAccessory ? 0 : 7)
            .background(
                inAccessory ? Color.clear : barBackground(isInterrupted: isInterrupted, isRollcall: isRollcall),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .stroke(
                        isInterrupted
                            ? Color.red.opacity(0.7)
                            : (isRollcall ? Color.orange.opacity(0.45) : Color.white.opacity(0.16)),
                        lineWidth: isInterrupted ? 1.2 : 0.8
                    )
                    .opacity(inAccessory ? 0 : 1)
            )
        }
        .padding(.horizontal, place == .classPage ? 16 : 6)
        .padding(.bottom, place == .classPage ? 8 : 0)
        .onChange(of: model.holdToEnd) { _, enabled in
            hold.enabled = enabled
            if !enabled {
                resetRingUI()
                stopHoldLoop()
            }
        }
        .onAppear {
            hold.enabled = model.holdToEnd
        }
    }

    private func barBackground(isInterrupted: Bool, isRollcall: Bool) -> Color {
        if isInterrupted {
            return Color(red: 0.24, green: 0.08, blue: 0.08).opacity(0.96)
        }
        if isRollcall {
            return Color(red: 0.23, green: 0.14, blue: 0.06).opacity(0.96)
        }
        return Color(red: 0.13, green: 0.10, blue: 0.09).opacity(0.94)
    }

    private func countdownText(_ remain: Int) -> String {
        remain == 0 && ui.photoBusySince != nil ? "正在保存照片" : "\(remain) 秒后停止并保存"
    }

    private func countdownRow(remain: Int) -> some View {
        HStack(spacing: 12) {
            Text(countdownText(remain))
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer(minLength: 8)
            extendButton
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .background(Color(red: 0.14, green: 0.11, blue: 0.10).opacity(0.95), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 0.8)
        )
    }

    private var extendButton: some View {
        Button {
            let newEnd = ui.extendClass(controller)
            controller.showToast("已延长到 \(hourMinute.string(from: newEnd))")
        } label: {
            Text("+10 分钟")
                .font(.system(size: 14, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 13)
                .frame(height: inAccessory ? 32 : 36)
                .background(resolvedAccent, in: Capsule())
                .frame(minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("延长 10 分钟")
    }

    // MARK: 左键（轻点暂停/继续，按住下课）

    private func leftButton(model: ClassBarModel) -> some View {
        let iconName: String
        let fill: Color
        let iconColor: Color
        switch model.left {
        case .pause:
            iconName = "pause.fill"
            fill = Color.white.opacity(0.14)
            iconColor = .white
        case .resume:
            iconName = "play.fill"
            fill = resolvedAccent
            iconColor = .white
        case .disabled:
            iconName = "stop.fill"
            fill = Color.white.opacity(0.08)
            iconColor = Color.white.opacity(0.35)
        }

        return ZStack {
            Circle()
                .fill(fill)
            if showRing {
                Circle()
                    .stroke(Color.white.opacity(0.18), lineWidth: 3)
                Circle()
                    .trim(from: 0, to: ringProgress)
                    .stroke(Color.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            Image(systemName: iconName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(iconColor)
        }
        .frame(width: mainSize, height: mainSize)
        .overlay(alignment: .top) {
            if showFilledBubble {
                Text("松手确认下课")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.88), in: Capsule())
                    .fixedSize()
                    .offset(y: -40)
            }
        }
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard model.left != .disabled else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    if !isPressing {
                        isPressing = true
                        hold.enabled = model.holdToEnd
                        handle(events: hold.down(at: now), left: model.left, uptime: now)
                        startHoldLoop(left: model.left)
                    } else {
                        handle(
                            events: hold.moved(
                                dx: Double(value.translation.width),
                                dy: Double(value.translation.height),
                                at: now
                            ),
                            left: model.left,
                            uptime: now
                        )
                    }
                }
                .onEnded { _ in
                    guard model.left != .disabled else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    isPressing = false
                    stopHoldLoop()
                    handle(events: hold.up(at: now), left: model.left, uptime: now)
                }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.left == .pause ? "暂停录音" : (model.left == .resume ? "继续录音" : "录音不可操作"))
        .accessibilityHint(model.holdToEnd ? "按住可下课并保存" : "")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            guard model.left != .disabled else { return }
            performTap(left: model.left)
        }
        .accessibilityAction(named: "下课") {
            guard model.holdToEnd else { return }
            ui.confirmEndFromBar = true
        }
    }

    private func startHoldLoop(left: ClassBarModel.Left) {
        stopHoldLoop()
        holdTask = Task { @MainActor in
            while !Task.isCancelled && isPressing {
                try? await Task.sleep(for: .milliseconds(33))
                guard !Task.isCancelled && isPressing else { break }
                let now = ProcessInfo.processInfo.systemUptime
                let events = hold.tick(at: now)
                handle(events: events, left: left, uptime: now)
                if showRing {
                    ringProgress = hold.progress(at: now)
                }
            }
        }
    }

    private func stopHoldLoop() {
        holdTask?.cancel()
        holdTask = nil
    }

    private func resetRingUI() {
        showRing = false
        ringProgress = 0
        showFilledBubble = false
        isPressing = false
    }

    private func handle(events: [HoldToEnd.Event], left: ClassBarModel.Left, uptime: TimeInterval) {
        for event in events {
            switch event {
            case .tap:
                resetRingUI()
                performTap(left: left)
            case .ringStarted:
                showRing = true
                ringProgress = hold.progress(at: uptime)
            case .filled:
                showRing = true
                ringProgress = 1
                showFilledBubble = true
                filledTrigger += 1
            case .confirmEnd:
                resetRingUI()
                ui.confirmEndFromBar = true
            case .cancel:
                // 不清空 isPressing：滑出取消后手指仍贴在屏幕上，等 onEnded 再放开，避免误判为轻点或重新开始计时
                showRing = false
                ringProgress = 0
                showFilledBubble = false
                stopHoldLoop()
            }
        }
    }

    private func performTap(left: ClassBarModel.Left) {
        switch left {
        case .pause:
            controller.pauseClass()
        case .resume:
            guard controller.statusText != "恢复中" else { return }
            Task { await controller.resumeClass() }
        case .disabled:
            break
        }
    }

    // MARK: 中间状态

    private func centerArea(model: ClassBarModel, elapsed: Int, isRollcall: Bool) -> some View {
        Button {
            if isRollcall {
                ui.openRollcallAnswer(controller)
            } else if place == .classPage {
                onCenterTap?()
            } else {
                ui.showClass = true
            }
        } label: {
            HStack(spacing: 6) {
                centerContent(model: model, elapsed: elapsed)
                Spacer(minLength: 0)
            }
            .padding(.leading, 4)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func centerContent(model: ClassBarModel, elapsed: Int) -> some View {
        switch model.center {
        case .clock(let text):
            HStack(spacing: 6) {
                Circle()
                    .fill(Color.red)
                    .frame(width: 7, height: 7)
                Text(text)
                    .font(.body.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
        case .paused(let title):
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(pausedTitleColor)
                    .lineLimit(1)
                Text(barClock(elapsed))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.68))
                    .lineLimit(1)
            }
        case .interrupted(let title, let detail):
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(inAccessory ? Color.white : errTextColor)
                    .lineLimit(1)
                Text(detail)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(inAccessory ? Color.white.opacity(0.92) : errTextColor.opacity(0.85))
                    .lineLimit(1)
            }
        case .rollcall(let title, let detail):
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Image(systemName: "hand.raised.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(rollcallSubColor)
                    .lineLimit(1)
            }
        case .resuming(let title):
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.white.opacity(0.75))
                .lineLimit(1)
        case .saving(let title):
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text("\(controller.displayTitle) · \(barClock(elapsed))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.68))
                    .lineLimit(1)
            }
        case .saveFailed(let title, let detail):
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(inAccessory ? Color.white : errTextColor)
                    .lineLimit(1)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(inAccessory ? Color.white.opacity(0.92) : errTextColor.opacity(0.85))
                    .lineLimit(1)
            }
        case .ended(let title):
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.white.opacity(0.75))
                .lineLimit(1)
        }
    }

    // MARK: 右侧按钮

    @ViewBuilder
    private func trailingButtons(model: ClassBarModel, isRollcall: Bool) -> some View {
        HStack(spacing: 6) {
            if model.showsDismiss {
                Button {
                    ui.acknowledgeRollcall(controller)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: sideSize, height: sideSize)
                        .background(Color.white.opacity(0.14), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭点名提醒")
            }

            if model.showsRetry {
                Button {
                    if let onRetrySave {
                        onRetrySave()
                    } else {
                        controller.retrySave()
                    }
                    // 上课页上重试成功：收起上课页。只在这里收，不监听 endFailure 变 nil，
                    // 免得开新课时清掉旧失败把刚推出的上课页又收回去
                    if place == .classPage, !controller.isInClass, controller.endFailure == nil,
                       controller.modal != .answer {
                        ui.showClass = false
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: mainSize, height: mainSize)
                        .background(resolvedAccent, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("重试保存")
            }

            if model.showsPhoto {
                Button {
                    controller.modal = .camera
                } label: {
                    Image(systemName: "camera")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: sideSize, height: sideSize)
                        .background(Color.white.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(!controller.canTakePhoto)
                .opacity(controller.canTakePhoto ? 1 : 0.4)
                .accessibilityLabel("拍屏")
            }

            if model.showsRecap {
                Button {
                    controller.recap()
                } label: {
                    Image(systemName: "list.bullet.rectangle")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: sideSize, height: sideSize)
                        .background(Color.white.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(!controller.canRecap)
                .opacity(controller.canRecap ? 1 : 0.4)
                .accessibilityLabel("刚讲了啥")
            }

            if !isRollcall, let ask = model.ask {
                askButton(ask)
            }
        }
    }

    private func askButton(_ ask: ClassBarModel.Ask) -> some View {
        let isDisabled: Bool
        if case .disabled = ask { isDisabled = true } else { isDisabled = false }
        let showDot = (ask == .dot)

        return Button {
            switch ask {
            case .normal:
                mainAction(controller: controller, ui: ui)
            case .dot:
                if ui.unseenRollcall != nil {
                    ui.openRollcallAnswer(controller)
                } else {
                    controller.modal = .answer
                }
            case .disabled(let hint):
                controller.showToast(hint)
            }
        } label: {
            Image(systemName: "bubble.left.and.text.bubble.right")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: mainSize, height: mainSize)
                .background(resolvedAccent, in: Circle())
                .opacity(isDisabled ? 0.4 : 1)
                .overlay(alignment: .topTrailing) {
                    if showDot {
                        Circle()
                            .fill(dotColor)
                            .frame(width: 8, height: 8)
                            .offset(x: -2, y: 2)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(showDot ? "查看答案" : "帮我答")
    }
}
