import SJCore
import SwiftUI
import UIKit

// 设计稿 2「上课中」、2a「⋯ 菜单」、5「状态提示」。
// 全屏盖住标签栏，左上角 ⌄ 收起。录音期间默认深色。
// 保留 12-16 全部课内能力：本轮提问实时预览卡（RoundCardView）、放片模式与提示、暗屏待机（点名自动亮出预览卡）、
// 异常/麦克风权限提示、VoiceOver 播报，次要控制项全部收拢进 ⋯ 菜单，保持主界面简洁。

struct InClassView: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI

    @State private var confirmEnd = false
    @State private var isAtBottom = true
    @State private var quiet = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if quiet {
                standbyScreen
            } else {
                classroomScreen
            }
        }
        .onChange(of: controller.isPaused) { _, paused in
            if paused { quiet = false }
        }
        .onChange(of: controller.isInClass) { _, inClass in
            if !inClass { quiet = false }
        }
        .onChange(of: controller.nameHits) { old, new in
            if new > old { StudyVoice.say("可能点到你了") }
        }
        .confirmationDialog("下课并保存？", isPresented: $confirmEnd, titleVisibility: .visible) {
            Button("下课并保存") {
                controller.endClass()
                ui.reset()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(endClassMessage)
        }
    }

    private var endClassMessage: String {
        let mode = controller.study.selection(for: controller.settings.url)
        if mode == .local {
            return "录音、照片和问答会保存在本机。"
        }
        let cost = mode.paid ? "（按用量计费）" : ""
        return "录音、照片和问答会保存在本机，并按「\(mode.controlTitle)」自动上传云端\(cost)。"
    }

    // MARK: 正常上课页

    private var classroomScreen: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    CaptionFlow(controller: controller)
                        .padding(.horizontal, 20)
                        .padding(.top, 8)
                    Color.clear.frame(height: 1).id(Self.bottomID)
                }
                .defaultScrollAnchor(.bottom)
                .scrollEdgeEffectStyle(.soft, for: .vertical)
                .onScrollGeometryChange(for: Bool.self) { geo in
                    geo.contentOffset.y + geo.containerSize.height >= geo.contentSize.height - 48
                } action: { _, nearBottom in
                    isAtBottom = nearBottom
                }
                .onChange(of: controller.captions.last?.text) { _, _ in
                    guard isAtBottom else { return }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                        proxy.scrollTo(Self.bottomID, anchor: .bottom)
                    }
                }
                .onChange(of: controller.captions.last(where: { $0.fin && !$0.text.isEmpty })?.id) { _, _ in
                    guard !quiet, isAtBottom, controller.modal == nil,
                          let line = controller.captions.last(where: { $0.fin && !$0.text.isEmpty }) else { return }
                    StudyVoice.say(line.text)
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    statusLayers
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    VStack(spacing: 10) {
                        if !isAtBottom && !controller.captions.isEmpty {
                            Button("回到最新", systemImage: "arrow.down") {
                                isAtBottom = true
                                withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                                    proxy.scrollTo(Self.bottomID, anchor: .bottom)
                                }
                            }
                            .font(.subheadline.weight(.semibold))
                            .buttonStyle(.glass)
                        }
                        ClassControlBar(controller: controller, ui: ui)
                    }
                }
            }
            .toolbar { header }
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    // MARK: 暗屏待机（OLED 纯黑省电，确认点名时顶部直接亮出本轮预览卡）

    private var standbyScreen: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            Button {
                quiet = false
            } label: {
                VStack(spacing: 10) {
                    HStack(spacing: 10) {
                        Circle()
                            .fill(controller.isRunning && controller.audioRunning && !controller.isPaused ? Color.red : Color.secondary)
                            .frame(width: 8, height: 8)
                        Text(recordingClock(controller.elapsedSeconds))
                            .font(.system(size: 44, weight: .regular))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.32))
                    }
                    Text("轻点任意处点亮屏幕")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.22))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("暗屏待机，\(controller.recordingSubtitle)，轻点恢复")
        }
        // 暗屏时也要看得到：点名提醒、录音异常和下课倒计时、点名预览卡
        .safeAreaInset(edge: .top, spacing: 0) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(spacing: 10) {
                    if ui.hasPendingRollcall(controller) {
                        RollcallBar(controller: controller, ui: ui)
                    }
                    if let banner = banner(now: context.date) {
                        banner
                    }
                    if let countdown = countdownBanner(now: context.date) {
                        countdown
                    }
                    if controller.roundPreview?.called == true {
                        roundCard
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
        }
    }

    private static let bottomID = "caption-bottom"

    // MARK: 顶部：⌄ 收起 · 课名和录音状态 · ⋯

    @ToolbarContentBuilder
    private var header: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("收起", systemImage: "chevron.down") {
                ui.showClass = false
            }
        }
        ToolbarItem(placement: .principal) {
            VStack(spacing: 1) {
                Text(controller.displayTitle)
                    .font(.headline)
                    .lineLimit(1)
                RecordingStatusLine(controller: controller)
                    .font(.caption)
            }
            .accessibilityElement(children: .combine)
        }
        ToolbarItem(placement: .topBarTrailing) {
            moreMenu
        }
    }

    /// 2a：暂停录音 / 放片模式 / 暗屏待机 / 下课并保存。下课不标红：它是每节课都要点的正常操作。
    private var moreMenu: some View {
        Menu("更多", systemImage: "ellipsis") {
            if controller.isPaused {
                Button("继续录音", systemImage: "record.circle") {
                    Task { await controller.resumeClass() }
                }
                .disabled(controller.statusText == "恢复中")
            } else {
                Button("暂停录音", systemImage: "pause") { controller.pauseClass() }
            }

            Divider()

            Button(
                controller.isMovieMode ? "结束放片" : "放片中",
                systemImage: controller.isMovieMode ? "film.fill" : "film"
            ) {
                controller.toggleMovieMode(!controller.isMovieMode)
            }
            .disabled(controller.isPaused)

            Button("暗屏待机", systemImage: "moon") {
                quiet = true
            }
            .disabled(controller.isPaused)

            Divider()

            Button("下课并保存", systemImage: "stop.circle") { confirmEnd = true }
        }
    }

    // MARK: 状态提示 + 本轮提问实时预览卡

    private var statusLayers: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(spacing: 10) {
                if ui.hasPendingRollcall(controller) {
                    RollcallBar(controller: controller, ui: ui)
                }
                let topBanner = banner(now: context.date)
                if let topBanner {
                    topBanner
                }
                // 倒计时单独一条：有错误横幅时也必须看得到、点得到延长
                let countdown = countdownBanner(now: context.date)
                if let countdown {
                    countdown
                }
                if topBanner == nil, countdown == nil, !ui.hasPendingRollcall(controller), controller.roundPreview == nil,
                   !controller.isPaused, let topic = controller.nowTopic, !topic.topic.isEmpty {
                    TopicLine(topic: topic)
                }
                if controller.movieHintVisible && !controller.isMovieMode && !controller.isPaused {
                    Button {
                        controller.toggleMovieMode(true)
                    } label: {
                        Label("检测到正在播放视频 · 开启放片中", systemImage: "film")
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.glass)
                }
                roundCard
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
    }

    @ViewBuilder
    private var roundCard: some View {
        if !controller.isPaused, controller.modal != .answer,
           let preview = controller.roundPreview {
            RoundCardView(
                preview: preview,
                onOpen: { controller.openRoundAnswer() },
                onReask: { controller.reaskRound() }
            )
        }
    }

    /// ① 顶部横幅：录音异常，同时最多一条，按顺序取第一条
    private func banner(now: Date) -> StatusBanner? {
        if controller.recordingStopped {
            return StatusBanner(
                icon: "exclamationmark.circle",
                iconColor: .red,
                title: "录音停了",
                detail: "已录到 \(recordingClock(controller.elapsedSeconds))",
                action: "继续录音",
                prominent: true
            ) {
                Task { await controller.resumeClass() }
            }
        }
        if !controller.errorText.isEmpty {
            if controller.micDenied {
                return StatusBanner(
                    icon: "mic.slash",
                    iconColor: .red,
                    title: "请允许使用麦克风",
                    detail: controller.errorText,
                    action: "去设置",
                    prominent: true
                ) {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
            }
            if controller.hasConfigError {
                return StatusBanner(
                    icon: "wifi.exclamationmark",
                    iconColor: .orange,
                    title: "连不上字幕服务",
                    detail: controller.errorText,
                    action: "检查设置",
                    prominent: false
                ) {
                    controller.modal = .settings
                }
            }
            if controller.isPaused {
                return StatusBanner(
                    icon: "exclamationmark.circle",
                    iconColor: .red,
                    title: "没能继续录音",
                    detail: controller.errorText,
                    action: "重试",
                    prominent: true
                ) {
                    Task { await controller.resumeClass() }
                }
            }
            return StatusBanner(
                icon: "exclamationmark.circle",
                iconColor: .orange,
                title: "出了点问题",
                detail: controller.errorText,
                action: "知道了",
                prominent: false
            ) {
                controller.errorText = ""
            }
        }
        return nil
    }

    /// 下课倒计时横幅：和错误横幅分开，两条可以同时出现
    private func countdownBanner(now: Date) -> StatusBanner? {
        if let remain = ui.endRemaining(now: now), let end = ui.classEnd(for: controller) {
            return StatusBanner(
                icon: "clock",
                iconColor: .secondary,
                title: "\(hourMinute.string(from: end)) 下课",
                detail: remain == 0 && ui.photoBusySince != nil ? "正在保存照片，存好后停止录音" : "\(remain) 秒后停止录音并保存",
                action: "延长 10 分钟",
                prominent: false
            ) {
                let newEnd = ui.extendClass(controller)
                controller.showToast("已延长到 \(hourMinute.string(from: newEnd))")
            }
        }
        return nil
    }
}

/// 点名提醒条：用户确认前一直显示。点按打开本节点名的答案，× 只关提醒（答案仍可从「看答案」打开）
struct RollcallBar: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI

    private var detail: String {
        switch ui.rollcallState(controller) {
        case .preparing: return "正在准备参考答案…"
        case .ready: return "参考答案好了，点这里看"
        case .failed: return "没拿到参考答案，点这里查看"
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Button {
                ui.openRollcallAnswer(controller)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "hand.raised.fill")
                        .font(.title3)
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("可能点到你了").font(.headline)
                        Text(detail).font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)

            Button("关闭点名提醒", systemImage: "xmark") {
                ui.acknowledgeRollcall(controller)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.vertical, 10)
        .glassEffect(.regular.tint(.orange.opacity(0.18)), in: .rect(cornerRadius: 26))
        .sensoryFeedback(.selection, trigger: ui.acknowledgedNameHits)
    }
}

/// 在讲：提纲最近一段的主题。有横幅、点名或预览卡时让位
struct TopicLine: View {
    let topic: ClassController.NowTopic

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(topic.movie ? "放片" : "在讲") · \(topic.a)–\(topic.b) 分")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
            Text(topic.topic)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(topic.movie ? "放片" : "在讲")，第 \(topic.a) 到 \(topic.b) 分钟，\(topic.topic)")
    }
}

/// 标题下的副标题：红色声波 + 录音中 32:15；离线时前面加「离线」；放片时末尾加「放片」
struct RecordingStatusLine: View {
    @ObservedObject var controller: ClassController

    var body: some View {
        HStack(spacing: 4) {
            if controller.isOffline {
                Image(systemName: "wifi.slash")
                Text("离线").fontWeight(.semibold)
                Text("·")
            } else if controller.isReconnecting {
                Text("重连中").fontWeight(.semibold)
                Text("·")
            }
            Image(systemName: "waveform")
                .foregroundStyle(controller.isPaused ? Color.secondary : Color.red)
                .symbolEffect(.variableColor.iterative, isActive: controller.isRunning && !controller.isPaused)
            Text(controller.recordingSubtitle)
                .monospacedDigit()
            if controller.isMovieMode && !controller.isPaused {
                Text("· 放片")
            }
        }
        .foregroundStyle(.secondary)
    }
}

/// 顶部横幅（设计稿 5 ①）。按钮 44pt 高。
struct StatusBanner: View {
    let icon: String
    let iconColor: Color
    let title: String
    let detail: String
    let action: String
    let prominent: Bool
    let perform: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(iconColor)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline)
                Text(detail).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    .lineLimit(3)
            }
            Spacer(minLength: 8)
            Group {
                if prominent {
                    Button(action, action: perform)
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                } else {
                    Button(action, action: perform)
                        .buttonStyle(.bordered)
                }
            }
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .fontWeight(.semibold)
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 26))
        .accessibilityElement(children: .combine)
    }
}

// MARK: 字幕

/// 字幕按段落显示；被叫到的名字橙色加粗，不用色块。
struct CaptionFlow: View {
    @ObservedObject var controller: ClassController

    private var names: [String] { NameMatcher.parse(controller.settings.namesRaw) }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 16) {
            if controller.captions.isEmpty {
                Text(controller.isPaused ? "录音已暂停" : "等老师开口…")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .padding(.top, 24)
            }
            let latest = controller.captions.last(where: { $0.fin })?.id
            ForEach(controller.captions) { line in
                Text(highlighted(line.text))
                    .font(.title3)
                    .lineSpacing(5)
                    .foregroundStyle(isCurrent(line, latest: latest) ? .primary : .secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func isCurrent(_ line: ClassController.CaptionLine, latest: String?) -> Bool {
        if controller.isPaused { return false }
        return !line.fin || line.id == latest
    }

    private func highlighted(_ text: String) -> AttributedString {
        var out = AttributedString(text)
        for name in names where !name.isEmpty {
            var searchStart = out.startIndex
            while let r = out[searchStart...].range(of: name) {
                out[r].foregroundColor = Color.orange
                out[r].inlinePresentationIntent = .stronglyEmphasized
                searchStart = r.upperBound
            }
        }
        return out
    }
}
