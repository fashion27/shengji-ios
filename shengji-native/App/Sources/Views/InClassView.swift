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
    @ObservedObject private var clock: ClassClock

    init(controller: ClassController, ui: ClassUI) {
        self.controller = controller
        self.ui = ui
        self._clock = ObservedObject(initialValue: controller.clock)
    }

    @State private var isAtBottom = true
    @State private var headerCompact = false
    /// 手指正在拖或惯性滚动。字幕变长把内容顶出底部时不算离开底部，只有自己往上翻才算
    @State private var userScrolling = false
    @State private var quiet = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var bookRGB: RGB {
        CourseArtStore.shared.color(for: controller.displayTitle)
    }

    private var palette: BookPalette {
        BookPalette(book: bookRGB)
    }

    var body: some View {
        Group {
            if quiet {
                standbyScreen
            } else {
                classroomScreen
            }
        }
        .toolbar(.hidden, for: .tabBar)
        // 下课后录音没存好：不让返回，免得报警一闪就被带走（课次没存上、录音已存好时可以回首页）
        .navigationBarBackButtonHidden(!controller.isInClass && controller.endFailure == .audio)
        .onChange(of: controller.isPaused) { _, paused in
            if paused { quiet = false }
        }
        .onChange(of: controller.isInClass) { _, inClass in
            if !inClass { quiet = false }
        }
        .onChange(of: controller.nameHits) { old, new in
            if new > old { StudyVoice.say("可能点到你了") }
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
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                ClassHeader(
                    controller: controller,
                    subtitle: ui.classEndLabel(for: controller) ?? controller.recordingSubtitle,
                    book: bookRGB,
                    palette: palette,
                    compact: headerCompact
                )

                ScrollView {
                    CaptionFlow(captions: controller.captions, isPaused: controller.isPaused,
                                namesRaw: controller.settings.namesRaw)
                        .equatable()
                        .padding(.horizontal, 20)
                        .padding(.top, 12)
                    Color.clear.frame(height: 1).id(Self.bottomID)
                }
                .defaultScrollAnchor(.bottom)
                .scrollEdgeEffectStyle(.soft, for: .vertical)
                .onScrollPhaseChange { _, phase in
                    userScrolling = phase == .tracking || phase == .interacting || phase == .decelerating
                }
                .onScrollGeometryChange(for: Bool.self) { geo in
                    geo.contentOffset.y + geo.containerSize.height >= geo.contentSize.height - 48
                } action: { _, nearBottom in
                    if nearBottom {
                        isAtBottom = true
                    } else if userScrolling {
                        isAtBottom = false
                    }
                }
                .onScrollGeometryChange(for: CGFloat.self) { geo in
                    max(0, geo.contentSize.height - geo.containerSize.height - geo.contentOffset.y)
                } action: { _, distFromBottom in
                    guard userScrolling else { return }
                    let shouldCompact = distFromBottom > 112
                    if shouldCompact != headerCompact {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                            headerCompact = shouldCompact
                        }
                    }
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
                        ClassBarView(
                            controller: controller,
                            ui: ui,
                            place: .classPage,
                            accent: Color(rgb: palette.block),
                            onCenterTap: {
                                isAtBottom = true
                                withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                                    proxy.scrollTo(Self.bottomID, anchor: .bottom)
                                }
                            }
                        )
                    }
                }
            }
            .background(Color(rgb: palette.note).ignoresSafeArea())
        }
        .toolbar { header }
        .navigationBarTitleDisplayMode(.inline)
        .tint(.white)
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
                    if let countdown = countdownBanner(now: context.date) {
                        countdown
                    }
                    if let banner = banner(now: context.date) {
                        banner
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
        ToolbarItem(placement: .topBarTrailing) {
            moreMenu
        }
    }

    /// v4 ⑬：放片模式 / 暗屏待机 / 设置
    private var moreMenu: some View {
        Menu("更多", systemImage: "ellipsis") {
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

            Button("设置", systemImage: "gearshape") {
                controller.modal = .settings
            }
        }
    }

    // MARK: 状态提示 + 本轮提问实时预览卡

    private var statusLayers: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(spacing: 10) {
                // 下课倒计时和点名提醒都在录音条里显示，这里不再重复；暗屏待机没有录音条，仍在顶部显示
                let topBanner = banner(now: context.date)
                if let topBanner {
                    topBanner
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
        // 录音中断：只说原因和已录时长，「继续录音」只在底部一个
        if controller.recordingStopped {
            return StatusBanner(
                icon: "exclamationmark.circle",
                iconColor: .red,
                title: "录音中断",
                detail: "麦克风暂时不可用 · 已录 \(recordingClock(controller.elapsedSeconds))",
                action: nil,
                prominent: false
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
                let stopped = controller.isPaused || !controller.isRunning
                return StatusBanner(
                    icon: "wifi.exclamationmark",
                    iconColor: .orange,
                    title: "字幕连接失败",
                    detail: stopped ? "录音已停止" : "录音仍在继续",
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
                    title: "暂时无法继续录音",
                    detail: "麦克风暂时不可用 · 已录 \(recordingClock(controller.elapsedSeconds))，点下方继续录音再试",
                    action: nil,
                    prominent: false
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
            let photo = remain == 0 && ui.photoBusySince != nil
            return StatusBanner(
                icon: "timer",
                iconColor: .secondary,
                title: photo ? "正在保存照片" : "\(remain) 秒后停止并保存",
                detail: photo ? "存好后停止录音" : (ui.classEndLabel(for: controller) ?? "\(hourMinute.string(from: end)) 下课"),
                action: "延长 10 分钟",
                prominent: true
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
        case .preparing: return "正在准备回答…"
        case .ready: return "参考答案已备好 ›"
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
                        Text(detail).font(.footnote).foregroundStyle(Color.primary.opacity(0.72))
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
            .tint(.gray)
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

/// 标题下的副标题：红色声波 + 录音中 32:15；字幕重连或断开时末尾橙字「· 字幕重连中」；放片时末尾加「放片」。
/// 声波只在有人说话时动（省电）
struct RecordingStatusLine: View {
    @ObservedObject var controller: ClassController

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "waveform")
                .foregroundStyle(controller.isPaused ? Color.secondary : Color.red)
                .symbolEffect(.variableColor.iterative, isActive: controller.hearsVoice)
            Text(controller.recordingSubtitle)
                .monospacedDigit()
            if controller.isMovieMode && !controller.isPaused {
                Text("· 放片")
            }
            if let note = controller.captionLinkNote {
                Text("· \(note)")
                    .fontWeight(.semibold)
                    .foregroundStyle(.orange)
            }
        }
        .foregroundStyle(Color.primary.opacity(0.7))
    }
}

/// 顶部横幅（设计稿 5 ①）。按钮 44pt 高。
/// action 为 nil 时不放按钮（例如录音中断：「继续录音」只在底部一个）。prominent 用蓝色实心按钮
struct StatusBanner: View {
    let icon: String
    let iconColor: Color
    let title: String
    let detail: String
    let action: String?
    let prominent: Bool
    let perform: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(iconColor)
            VStack(alignment: .leading, spacing: 1) {
                // 标题一行放下（如「58 秒后停止并保存」），放不下就略缩小字号，不折行
                Text(title).font(.headline.monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                // 灰字提亮到 4.5:1 以上
                Text(detail).font(.footnote.monospacedDigit()).foregroundStyle(Color.primary.opacity(0.72))
                    .lineLimit(3)
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            if let action {
                // 标准尺寸按钮加上下留白，点按区域仍接近 44pt，又不挤占标题
                let label = Text(action).padding(.vertical, 5)
                Group {
                    if prominent {
                        Button(action: perform) { label }
                            .buttonStyle(.borderedProminent)
                            // 上课页整页 tint 是白色，醒目按钮会变成白底白字
                            .tint(Color.accentColor)
                    } else {
                        Button(action: perform) { label }
                            .buttonStyle(.bordered)
                    }
                }
                .buttonBorderShape(.capsule)
                .controlSize(.regular)
                .fontWeight(.semibold)
                .fixedSize()
            }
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
/// 只收值不收控制器：录音计时每秒刷新时，字幕没变就不重画（省电）。没识别出字的空行不显示
struct CaptionFlow: View, Equatable {
    let captions: [ClassController.CaptionLine]
    let isPaused: Bool
    let namesRaw: String

    private var names: [String] { NameMatcher.parse(namesRaw) }

    var body: some View {
        let shown = captions.filter { !$0.text.isEmpty }
        LazyVStack(alignment: .leading, spacing: 16) {
            if shown.isEmpty {
                Text(isPaused ? "录音已暂停" : "等老师开口…")
                    .font(.title3)
                    .foregroundStyle(Color.white.opacity(0.6))
                    .padding(.top, 24)
            }
            let latest = shown.last(where: { $0.fin })?.id
            ForEach(shown) { line in
                Text(highlighted(line.text))
                    .font(.title3)
                    .lineSpacing(5)
                    .foregroundStyle(isCurrent(line, latest: latest) ? Color.white : Color.white.opacity(0.62))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func isCurrent(_ line: ClassController.CaptionLine, latest: String?) -> Bool {
        if isPaused { return false }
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
