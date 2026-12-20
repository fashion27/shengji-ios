import SJCore
import SwiftUI

// 设计稿 3「答案」，按示意图第二版与复审合成重排（docs/示意图/答案与上课页-v2）。
// 不压暗的浮起面板，约占半屏，上面还能看到老师刚问的那句；可上拉到全屏。
// 从上到下：来源与时间 → 问题 → 首句（能直接说出口）→ 其余按句分行 → 换个开头 → 笔记出处 → 依据。
// 规则：白字正文只放能念出口的话，系统说明一律灰色小字；顶部最多一条提示（字幕断开）；
// 下课倒计时细条放在底部按钮正上方；异步更新不滚动、不改变正在读的位置。

struct AnswerSheet: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI
    @ObservedObject private var clock: ClassClock

    init(controller: ClassController, ui: ClassUI) {
        self.controller = controller
        self.ui = ui
        self._clock = ObservedObject(initialValue: controller.clock)
    }
    @State private var announced: Date?
    // 补充修正（C2）：已滑过快答时锁住正在看的内容，顶部提示“上方有修正”
    @State private var scroll = ScrollPosition()
    @State private var metrics = ScrollMetrics()
    @State private var scrollIdle = true
    /// 已插入的修正身份（答案时间 + 修正正文；拖动、惯性滑动中先不插，停下再插）：同一页来了另一份修正也会重新走一遍
    @State private var fixShownFor: String?
    /// 快答块底边在可视区里的位置
    @State private var quickMaxY: CGFloat = .infinity
    @State private var fixFrame: FixFrame?
    /// 插入修正前的基准：哪份修正、当时的滚动位置。几何回调到了再复核，不对就不补偿
    @State private var compensateFix: (key: String, offsetY: CGFloat)?

    struct ScrollMetrics: Equatable {
        var offsetY: CGFloat = 0
        var topInset: CGFloat = 0
    }

    struct FixFrame: Equatable {
        var minY: CGFloat
        var maxY: CGFloat
        var height: CGFloat
    }

    var body: some View {
        Group {
            if let sheet = controller.activeSheet {
                NavigationStack {
                    content(sheet)
                        .toolbar(.hidden, for: .navigationBar)
                }
                .onChange(of: sheet, initial: true) { _, latest in
                    guard !latest.isError, !latest.isHistory, announced != latest.at,
                          !AnswerText.isUnclear(latest.answer.question) else { return }
                    // 已经不是老师当前的题（换题、改题、作废）：旧答案不播报，以后也不补播
                    if controller.sheetMovedOn {
                        announced = latest.at
                        return
                    }
                    let split = splitLead(latest.answer.answer)
                    let lead = split.lead
                    // 只念两种：明确成功的，或正常流里已经成句的首句（保留低延迟；数字后的点不算句末）。
                    // 被取消、中断、下课截断的半句不念
                    guard !lead.isEmpty, !latest.unfinished,
                          latest.complete || (latest.isStreaming && leadSentenceComplete(split))
                    else { return }
                    announced = latest.at
                    StudyVoice.say(lead)
                }
            } else {
                ContentUnavailableView("没有答案", systemImage: "text.bubble")
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .presentationDragIndicator(.visible)
    }

    // MARK: 答案

    private func content(_ sheet: ClassController.ActiveSheet) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if sheet.kind == .recap {
                    RecapBody(recap: sheet.recap)
                } else if sheet.isError {
                    EmptyView()
                } else {
                    AnswerBody(controller: controller, ui: ui, sheet: sheet,
                               showFix: fixShownFor != nil && fixShownFor == fixKey(sheet),
                               onQuickMaxY: { quickMaxY = $0 },
                               onFixFrame: { handleFixFrame($0, sheet) })
                }
                if sheet.isError {
                    errorBlock(sheet)
                }
                if sheet.unfinished {
                    // 半截答案不能看起来像完整答案
                    Label(sheet.interrupted ? "中断，未完成：后面没有了"
                          : sheet.classEnded ? "没生成完：下课时停在这里，后面没有了" : "没生成完：已取消，后面没有了",
                          systemImage: "scissors")
                        .font(.footnote)
                        .foregroundStyle(AnswerPalette.amberText)
                        .padding(.top, 14)
                    if sheet.interrupted, !sheet.isHistory, sheet.kind == .answer {
                        // 照片失效：按原字幕重试；题目已变：按钮自动变成切到新题或等新题
                        Button(errorRetryTitle(sheet) == "重试" ? "按原字幕重试" : errorRetryTitle(sheet)) {
                            controller.retryAnswer(sheet)
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .disabled(retitledWaiting(sheet) || controller.isAsking)
                        .padding(.top, 8)
                    }
                }
                if sheet.classEnded {
                    Label("已到下课时间，录音已停止并保存", systemImage: "checkmark.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.top, 18)
                } else if sheet.classSaveFailed {
                    // 只在存上后才写“已保存”
                    Label("已到下课时间，录音已停止，但本机没存上。请检查本机空间", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(AnswerPalette.amberText)
                        .padding(.top, 18)
                } else if sheet.classAudioIncomplete {
                    Label("课次已保存，但录音不完整，缺的部分无法补回", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(AnswerPalette.amberText)
                        .padding(.top, 18)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 22)
            .padding(.bottom, 20)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollPosition($scroll)
        .onScrollGeometryChange(for: ScrollMetrics.self) { g in
            ScrollMetrics(offsetY: g.contentOffset.y, topInset: g.contentInsets.top)
        } action: { _, m in
            metrics = m
        }
        .onScrollPhaseChange { _, phase in
            scrollIdle = phase == .idle
            if scrollIdle { releaseFix(sheet) }
        }
        .onChange(of: fixKey(sheet), initial: true) { releaseFix(sheet) }
        .task(id: sheet.at) {
            // 演示截图：摆出“已滑过快答”
            guard controller.demoFixAbove else { return }
            try? await Task.sleep(for: .milliseconds(400))
            scroll.scrollTo(edge: .bottom)
        }
        .onChange(of: sheet.at) {
            // 切题：新页从头开始（滚到顶），修正状态全部重来；新页已经有修正的，复位之后再按顺序释放一次
            fixFrame = nil
            compensateFix = nil
            fixShownFor = nil
            quickMaxY = .infinity
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { scroll.scrollTo(edge: .top) }
            releaseFix(sheet)
        }
        // 用 safeAreaBar：内容滚到按钮下面时有系统边缘效果。底部用实底分隔，
        // 「重新回答」是无底色的文字按钮，软模糊挡不住正文
        .scrollEdgeEffectStyle(.hard, for: .bottom)
        .safeAreaBar(edge: .top, spacing: 0) {
            header(sheet)
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if controller.isInClass && ui.endDeadline != nil {
                    countdownStrip(isHistory: sheet.isHistory)
                }
                actions(sheet)
            }
        }
    }

    // MARK: 补充修正到达（C2）

    /// 这页已到的修正的身份；没有修正是 nil。连续两份带修正的答案身份不同，onChange 一定触发
    private func fixKey(_ sheet: ClassController.ActiveSheet) -> String? {
        guard let state = controller.deepState(for: sheet), state.status == .done, !state.result.fix.isEmpty else { return nil }
        return "\(sheet.at.timeIntervalSince1970)|\(state.result.fix)"
    }

    /// 修正到了：手指没在拖、没在惯性滑动时才插入。已经滑过快答的，记下插入前的位置，
    /// 插入后按修正块的实际高度补回去，正在看的那行不动
    private func releaseFix(_ sheet: ClassController.ActiveSheet) {
        guard let key = fixKey(sheet), fixShownFor != key, scrollIdle else { return }
        compensateFix = quickMaxY < metrics.topInset + 4 ? (key, metrics.offsetY) : nil
        fixShownFor = key
    }

    private func handleFixFrame(_ frame: FixFrame, _ sheet: ClassController.ActiveSheet) {
        // 先核对：回调来自当前这页、当前这份已插入的修正。旧页迟到的几何回调不动新页的位置和补偿
        guard controller.activeSheet?.at == sheet.at, let key = fixKey(sheet), key == fixShownFor else { return }
        fixFrame = frame
        guard let base = compensateFix, base.key == key, frame.height > 0 else { return }
        compensateFix = nil
        // 手指没在动、插入后位置没被别的操作改过才补偿
        guard scrollIdle, abs(metrics.offsetY - base.offsetY) < 2 else { return }
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            scroll.scrollTo(y: base.offsetY + frame.height)
        }
    }

    /// 修正整块已经在可视区上方
    private func fixAbove(_ sheet: ClassController.ActiveSheet) -> Bool {
        if controller.demoFixAbove { return true }
        guard fixShownFor != nil, fixShownFor == fixKey(sheet), let f = fixFrame else { return false }
        return f.maxY < metrics.topInset + 30
    }

    private func scrollToFix() {
        guard let f = fixFrame else { return }
        withAnimation {
            scroll.scrollTo(y: max(0, metrics.offsetY + f.minY - metrics.topInset - 8))
        }
    }

    // MARK: 顶部提示（B2：只有一个位置，盖在固定的来源和题目上，不推动正文）

    private enum TopNotice {
        case call(String)
        case newQuestion(String)
        case retitled(since: Date)
        case fixAbove
        case offline(String)
    }

    /// 优先级：点名新题 > 换题 / 改题 > 上方有修正 > 字幕断开
    private func topNotice(_ sheet: ClassController.ActiveSheet) -> TopNotice? {
        guard !sheet.isHistory, sheet.kind != .recap else { return nil }
        switch controller.sheetNotice {
        case .call(let q): return .call(q)
        case .newQuestion(let q): return .newQuestion(q)
        case .retitled(let since): return .retitled(since: since)
        case nil: break
        }
        if fixAbove(sheet) { return .fixAbove }
        guard controller.isOffline else { return nil }
        if let last = controller.lastCaptionAt {
            return .offline("字幕断开 · 只参考 \(hourMinute.string(from: last)) 前的内容")
        }
        return .offline("字幕断开 · 只参考断开前的内容")
    }

    @ViewBuilder
    private func noticeCard(_ sheet: ClassController.ActiveSheet) -> some View {
        if let notice = topNotice(sheet) {
            switch notice {
            case .call(let q):
                card(top: "又点到你 · 下面是上一题的答案", main: "新题：\(q)", button: "切换 ›", tint: .blue) {
                    controller.switchToNewQuestion()
                }
            case .newQuestion(let q):
                card(top: "老师换题了 · 下面是上一题的答案", main: "新题：\(q)", button: "切换 ›", tint: .blue) {
                    controller.switchToNewQuestion()
                }
            case .retitled(let since):
                // 改题后 5 秒内只提示；还没听清新题才给“重答”，用点下那一刻的字幕
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    if ctx.date.timeIntervalSince(since) < 5 {
                        card(top: "老师改题了 · 正在听新题…", main: "下面是上一题的答案，先别念", button: nil, tint: .amber, action: nil)
                    } else {
                        card(top: "还没听清新题 · 下面是上一题的答案", main: "可以用最新字幕重答", button: "重答 ›", tint: .amber) {
                            controller.reanswerAfterRetitle()
                        }
                    }
                }
            case .fixAbove:
                card(top: sheet.answer.question, main: "↑ 上方有修正，点这里看", button: nil, tint: .amber) {
                    scrollToFix()
                }
            case .offline(let text):
                card(top: text, main: sheet.answer.question.isEmpty ? "下面是断开前的答案"
                                                                     : "最后识别的问题：\(sheet.answer.question)",
                     button: nil, tint: .gray, action: nil)
            }
        }
    }

    private enum NoticeTint { case blue, amber, gray }

    /// 两行都单行截断，尺寸跟着下面的来源和题目区域走，出现、切换、消失都不改变顶部栏高度
    private func card(top: String, main: String, button: String?, tint: NoticeTint,
                      action: (() -> Void)?) -> some View {
        let fg: Color = tint == .blue ? AnswerPalette.blueText : tint == .amber ? AnswerPalette.amberText : .secondary
        let fill: Color = tint == .blue ? AnswerPalette.blueFill : tint == .amber ? AnswerPalette.amberFill : .clear
        let body = VStack(alignment: .leading, spacing: 3) {
            Text(top)
                .font(.caption)
                .lineLimit(1)
                .opacity(0.85)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(main)
                    .font(.subheadline)
                    .lineLimit(1)
                    .foregroundStyle(tint == .gray ? Color.primary : fg)
                Spacer(minLength: 6)
                if let button {
                    Text(button).font(.subheadline.weight(.semibold))
                }
            }
        }
        .foregroundStyle(fg)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background {
            // 不透明底，盖住下面的灰字
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(uiColor: .systemGray6))
                .overlay(RoundedRectangle(cornerRadius: 12).fill(fill))
                .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
        }
        .padding(.horizontal, -8)
        .contentShape(.rect)
        return Group {
            if let action {
                Button(action: action) { body }.buttonStyle(.plain)
            } else {
                body
            }
        }
    }

    private func header(_ sheet: ClassController.ActiveSheet) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                if sheet.kind == .recap {
                    Text("刚讲了啥").font(.title2.bold())
                } else {
                    sourceLine(sheet)
                    questionLine(sheet)
                }
            }
            // 最低高度固定，放得下两行提示；提示盖在上面，不改变顶部栏高度
            .frame(maxWidth: .infinity, minHeight: sheet.kind == .recap ? nil : 50, alignment: .topLeading)
            .padding(.top, 10)
            .overlay { noticeCard(sheet) }

            Button("关闭", systemImage: "xmark") {
                controller.modal = nil
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.large)
        }
        .padding(.leading, 22)
        .padding(.trailing, 16)
        .padding(.top, 16)
        .padding(.bottom, 6)
    }

    /// 灰色小字：这份答案从哪来、多久前
    private func sourceLine(_ sheet: ClassController.ActiveSheet) -> some View {
        let source: String
        if controller.sheetMovedOn && !sheet.isHistory {
            source = "上一题"
        } else if sheet.isHistory && !sheet.classEnded && !sheet.classSaveFailed && !sheet.classAudioIncomplete {
            source = "回看"
        } else if sheet.kind == .followup {
            source = "追问"
        } else if sheet.isNameCall {
            source = "被点名"
        } else if sheet.fromPre {
            source = "提前备答"
        } else {
            source = "手动"
        }
        return TimelineView(.periodic(from: .now, by: 5)) { ctx in
            let isOld = sheet.isHistory || (controller.sheetMovedOn && !sheet.isHistory)
            let timeText = isOld ? "提问于 \(hourMinute.string(from: sheet.at))" : AnswerText.ago(sheet.at, now: ctx.date)
            Text("\(source) · \(timeText)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func questionLine(_ sheet: ClassController.ActiveSheet) -> some View {
        let q = sheet.answer.question
        if AnswerText.isUnclear(q) {
            Text("没听清老师的问题")
                .font(.body)
                .foregroundStyle(.secondary)
        } else if !q.isEmpty {
            // 断线说明只放在顶部提示层（“最后识别的问题”），底层只排原题，联网、断线、恢复时高度不变
            Text(q)
                .font(.body)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        } else if sheet.isStreaming {
            Text("正在听清老师的问题…")
                .font(.body)
                .foregroundStyle(.secondary)
        }
    }

    /// 被点名或回看旧答案时到了下课：倒计时细条放在底部按钮正上方，不从顶部插入推动答案
    private func countdownStrip(isHistory: Bool) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            if let remain = countdownRemain(ctx.date) {
                let text = isHistory
                    ? "《\(controller.displayTitle)》\(remain) 秒后停止录音"
                    : "\(remain) 秒后停止并保存"
                HStack(spacing: 10) {
                    Label(text, systemImage: "timer")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 8)
                    Button("延长 10 分钟") {
                        let newEnd = ui.extendClass(controller)
                        controller.showToast("已延长到 \(hourMinute.string(from: newEnd))")
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .fixedSize()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.thinMaterial, in: .rect(cornerRadius: 14))
                .padding(.horizontal, 16)
                .padding(.top, 6)
            }
        }
    }

    private func countdownRemain(_ now: Date) -> Int? {
        if case .countdown(_, let remain) = ui.endPhase(controller, now: now) { return remain }
        return nil
    }

    /// 老师改了题、新题还没听清：出错页不给重试旧题
    private func retitledWaiting(_ sheet: ClassController.ActiveSheet) -> Bool {
        guard sheet.kind == .answer, case .retitled = controller.sheetNotice else { return false }
        return true
    }

    private func errorRetryTitle(_ sheet: ClassController.ActiveSheet) -> String {
        guard sheet.kind == .answer else { return "重试" }
        if controller.newQuestionWhileOpen != nil { return "切到新题" }
        if retitledWaiting(sheet) { return "等新题" }
        return "重试"
    }

    private func errorBlock(_ sheet: ClassController.ActiveSheet) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(sheet.kind == .recap ? "暂时没拿到总结" : "暂时没拿到答案")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.top, 8)
            if !sheet.status.isEmpty {
                Text(sheet.status)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if sheet.kind != .recap {
                // 快答没出来时先给一句能直接说出口的求证
                VStack(alignment: .leading, spacing: 4) {
                    Text("可以先说")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AnswerPalette.label)
                    Text(AnswerText.askAgain)
                        .font(.title3.weight(.semibold))
                }
                .padding(.top, 4)
            }
            HStack(spacing: 10) {
                // 快答失败：重试用失败那次的字幕；已认出新题就改成切到新题，不在旧题上反复重试
                Button(errorRetryTitle(sheet)) {
                    // 按失败的是哪种请求重试：回顾还是回顾，追问沿用原追问链
                    switch sheet.kind {
                    case .recap: controller.recap()
                    case .followup: controller.followup()
                    case .answer: controller.retryAnswer(sheet)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(sheet.isHistory || retitledWaiting(sheet))
                Button("看老师原话") {
                    controller.modal = nil
                    ui.showClass = true
                }
                .buttonStyle(.bordered)
            }
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .padding(.top, 4)
        }
    }

    @ViewBuilder
    private func actions(_ sheet: ClassController.ActiveSheet) -> some View {
        if !sheet.isHistory, sheet.kind != .recap, !sheet.isError {
            let barInput = ClassBarInput(controller: controller, ui: ui, now: Date(), place: .classPage)
            let canFollow = followupAllowed(phase: barInput.phase, caption: barInput.caption)
            // 生成期间两个按钮都禁用，位置不变，免得答案出来时底栏跳动
            HStack(spacing: 10) {
                // 老师已换题、改题时不给「重新回答」，免得照旧题又答一遍；切换、重答用顶部提示
                if !controller.sheetMovedOn {
                    Button {
                        controller.ask(more: 0, why: "", fresh: true)
                    } label: {
                        Text("重新回答").font(.headline).frame(maxWidth: .infinity, minHeight: 34)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .accessibilityHint("按老师最新的话再答一遍")
                    .disabled(sheet.isStreaming || !canFollow)
                }
                Button {
                    controller.followup()
                } label: {
                    Text("听追问").font(.headline).frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.bordered)
                .tint(.primary)
                .disabled(sheet.isStreaming || !controller.canFollowup || controller.isOffline || !canFollow)
            }
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
        }
    }
}

// MARK: 文案与颜色

enum AnswerText {
    static let askAgain = "老师，能再说一遍问题吗？"

    /// 中转约定：没有明确问题时问题一行写「未听到明确提问｜老师刚在讲：……」
    static func isUnclear(_ question: String) -> Bool {
        question.hasPrefix("未听到明确提问")
    }

    static func unclearContext(_ question: String) -> String {
        guard let r = question.range(of: "老师刚在讲") else { return "" }
        return String(question[r.upperBound...])
            .trimmingCharacters(in: CharacterSet(charactersIn: "：: ").union(.whitespaces))
    }

    static func ago(_ date: Date, now: Date) -> String {
        let s = max(0, Int(now.timeIntervalSince(date)))
        if s < 10 { return "刚刚" }
        if s < 60 { return "\(s / 5 * 5) 秒前" }
        if s < 3600 { return "\(s / 60) 分钟前" }
        return hourMinute.string(from: date)
    }
}

enum AnswerPalette {
    /// 依据：蓝灰（绿色像“答对了”）
    static let basis = Color(red: 0.55, green: 0.64, blue: 0.76)
    /// 一般知识：暖灰
    static let general = Color(red: 0.78, green: 0.68, blue: 0.55)
    /// 小标签（换个开头、可以先说）
    static let label = Color(red: 0.56, green: 0.77, blue: 1.0)
    static let amberText = Color(red: 1.0, green: 0.78, blue: 0.45)
    static let blueText = Color(red: 0.56, green: 0.77, blue: 1.0)
    static let blueFill = Color(red: 0.04, green: 0.52, blue: 1.0).opacity(0.15)
    static let amberFill = Color(red: 1.0, green: 0.70, blue: 0.25).opacity(0.14)
}

// MARK: 答案正文

private struct AnswerBody: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI
    let sheet: ClassController.ActiveSheet
    /// 修正已到且可以插入（不在拖动、惯性滑动中）
    var showFix = true
    var onQuickMaxY: (CGFloat) -> Void = { _ in }
    var onFixFrame: (AnswerSheet.FixFrame) -> Void = { _ in }

    var body: some View {
        let a = sheet.answer
        if AnswerText.isUnclear(a.question) {
            unclearBody(a)
        } else {
            answerBody(a)
        }
    }

    /// 没听清题目：不编答案，只给一句能直接说出口的求证和老师刚在讲什么
    private func unclearBody(_ a: ParsedAnswer) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(AnswerText.askAgain)
                .font(.title2.weight(.semibold))
                .lineSpacing(4)
                .padding(.top, 10)
            let context = AnswerText.unclearContext(a.question)
            if !context.isEmpty {
                Text("老师刚在讲：\(context)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.top, 10)
            }
        }
    }

    /// 深想核对过的修正（快答被老师原话证明说错时才有）
    private var fix: ParsedDeep? {
        guard showFix, let state = controller.deepState(for: sheet), state.status == .done, !state.result.fix.isEmpty
        else { return nil }
        return state.result
    }

    private func answerBody(_ a: ParsedAnswer) -> some View {
        let split = splitLead(a.answer)
        let rest = answerSentences(split.rest)
        let fixed = fix
        // 老师已换题、改题：旧答案压暗但看得清（误报时还能用）
        let stale = controller.sheetMovedOn && !sheet.isHistory
        return VStack(alignment: .leading, spacing: 0) {
            quick(a, lead: split.lead, rest: rest, struck: fixed != nil)
                .opacity(fixed != nil ? 0.4 : 1)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .scrollView).maxY } action: { onQuickMaxY($0) }

            if let fixed {
                fixBlock(fixed)
                    .onGeometryChange(for: AnswerSheet.FixFrame.self) { g in
                        let f = g.frame(in: .scrollView)
                        return AnswerSheet.FixFrame(minY: f.minY, maxY: f.maxY, height: f.height)
                    } action: { onFixFrame($0) }
            }

            // 笔记出处
            if let note = noteSource(sheet) {
                NavigationLink {
                    NoteView(controller: controller, ui: ui, course: note.course, focus: note.heading)
                } label: {
                    Label {
                        Text("\(note.label) ›")
                    } icon: {
                        Image(systemName: "book")
                    }
                    .font(.subheadline)
                    .frame(minHeight: 44)
                }
                .padding(.top, 6)
            }

            // 依据（生成完才显示，避免还没核对就先给标签）
            if !sheet.isStreaming && !a.answer.isEmpty {
                evidenceBlock(AnswerEvidence(a.basis, answer: a.answer))
                    .id(sheet.at)
                    .padding(.top, 14)
            }

            // 深想：在快答下方追加，不替换、不推走快答
            DeepSection(controller: controller, sheet: sheet)

            // 多听 1 分钟上下文（收在正文末尾，不挤占底部按钮）
            let barInput = ClassBarInput(controller: controller, ui: ui, now: Date(), place: .classPage)
            let canFollow = followupAllowed(phase: barInput.phase, caption: barInput.caption)
            if !sheet.isStreaming && !sheet.isHistory && !sheet.isError && controller.canListenMore && canFollow && !stale {
                Button {
                    controller.ask(more: sheet.moreCount + 1, why: "", fresh: true)
                } label: {
                    Label("多听 1 分钟上下文", systemImage: "clock.arrow.circlepath")
                        .font(.subheadline)
                }
                .buttonStyle(.borderless)
                .padding(.top, 10)
            }
        }
        .opacity(stale ? 0.62 : 1)
    }

    /// 快答：首句、其余按句分行、换个开头
    @ViewBuilder
    private func quick(_ a: ParsedAnswer, lead: String, rest: [String], struck: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // 首句：站起来就能说
            if !lead.isEmpty {
                Text(lead)
                    .font(.title2.weight(.semibold))
                    .strikethrough(struck, color: AnswerPalette.amberText)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .padding(.top, 10)
            } else if sheet.isStreaming {
                preparing
            }

            // 其余按句分行
            if !rest.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(rest.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.body)
                            .foregroundStyle(Color.primary.opacity(0.88))
                            .lineSpacing(3)
                            .textSelection(.enabled)
                    }
                }
                .padding(.top, 12)
            }

            // 换个开头：前面同学说过类似的话时，用它开口
            if !a.alt.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("换个开头")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AnswerPalette.label)
                    Text(a.alt)
                        .font(.body)
                        .foregroundStyle(Color.primary.opacity(0.8))
                        .textSelection(.enabled)
                }
                .padding(.top, 16)
            }
        }
    }

    /// 快答说错：原快答压暗加删除线，正确结论最大，「如果已经说出口」的圆场话单独一行
    private func fixBlock(_ r: ParsedDeep) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("说法有误")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AnswerPalette.amberText)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(AnswerPalette.amberFill, in: .capsule)
            Text("补充修正")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AnswerPalette.label)
                .padding(.top, 8)
            Text(r.fix)
                .font(.title.weight(.bold))
                .textSelection(.enabled)
            if !r.save.isEmpty {
                Text("如果已经说出口：“\(r.save)”")
                    .font(.subheadline)
                    .foregroundStyle(Color.primary.opacity(0.8))
                    .padding(.top, 2)
            }
            Text("老师原话：“\(r.quote)”")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
        }
        .padding(.top, 12)
    }

    /// 还没命中提前备答的头一两秒：一行灰字加占位条，不留白屏
    private var preparing: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ProgressView()
                Text("正在准备回答…")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            RoundedRectangle(cornerRadius: 8).fill(.quaternary).frame(height: 28).frame(maxWidth: .infinity)
                .padding(.trailing, 40)
            RoundedRectangle(cornerRadius: 8).fill(.quaternary).frame(height: 20).padding(.trailing, 90)
            RoundedRectangle(cornerRadius: 8).fill(.quaternary).frame(height: 20).padding(.trailing, 140)
        }
        .padding(.top, 12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在准备回答")
    }

    private func evidenceColor(_ source: AnswerEvidence) -> Color {
        if source.title.hasPrefix("一般知识") { return AnswerPalette.general }
        return source.kind == .warn ? Color.orange : AnswerPalette.basis
    }

    @ViewBuilder
    private func evidenceBlock(_ source: AnswerEvidence) -> some View {
        let icon = source.kind == .warn ? "exclamationmark.triangle" : "quote.opening"
        let color = evidenceColor(source)
        if let excerpt = source.excerpt {
            DisclosureGroup {
                Text(verbatim: excerpt)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(.top, 4)
            } label: {
                Label(source.title, systemImage: icon)
                    .font(.footnote)
                    .foregroundStyle(color)
            }
            .tint(color)
        } else {
            Label(source.title, systemImage: icon)
                .font(.footnote)
                .foregroundStyle(color)
        }
    }

    private struct NoteSource {
        let course: String
        let heading: String?
        let label: String
    }

    /// 依据写的是笔记或资料时，给出能点开的出处；否则不显示
    private func noteSource(_ sheet: ClassController.ActiveSheet) -> NoteSource? {
        let a = sheet.answer
        let ev = AnswerEvidence(a.basis, answer: a.answer)
        guard basisKind(a.basis) == .doc || ev.kind == .doc else { return nil }
        // 旧课答案按它自己的课程找笔记；找不到就不给出处，免得指到别的课
        let course = sheet.isHistory ? (sheet.course ?? "") : (controller.session?.title ?? controller.settings.subject)
        guard !course.isEmpty, controller.noteSummary(for: course) != nil else { return nil }
        let rawLabel = a.basis.split(separator: "｜", maxSplits: 1).first.map(String.init) ?? a.basis
        let heading = rawLabel
            .replacingOccurrences(of: "笔记", with: "")
            .replacingOccurrences(of: "资料原句", with: "")
            .replacingOccurrences(of: "首句见资料", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return NoteSource(
            course: course,
            heading: heading.isEmpty ? nil : heading,
            label: "笔记 · \(heading.isEmpty ? displayCourseName(course) : heading)"
        )
    }
}

// MARK: 深想

/// 快答下方的补充：正在深想 / 可以接着说 + 其他角度 / 暂时未能生成补充。没有可补充的就不显示
private struct DeepSection: View {
    @ObservedObject var controller: ClassController
    let sheet: ClassController.ActiveSheet

    var body: some View {
        if let state = controller.deepState(for: sheet) {
            switch state.status {
            case .running:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在深想…")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.top, 20)
            case .stale:
                // 老师已换题或更正了题：旧题的深想作废，不显示
                EmptyView()
            case .failed:
                if controller.canActOnDeep(sheet) {
                    HStack(spacing: 6) {
                        Text("暂时未能生成补充")
                            .foregroundStyle(.secondary)
                        Text("·").foregroundStyle(.secondary)
                        Button("重试") { controller.retryDeep() }
                            .buttonStyle(.borderless)
                            .frame(minHeight: 44)
                    }
                    .font(.subheadline)
                    .padding(.top, 10)
                }
            case .done:
                done(state)
            }
        }
    }

    @ViewBuilder
    private func done(_ state: ClassController.DeepState) -> some View {
        let r = state.result
        if !r.more.isEmpty || !r.angles.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                if !r.more.isEmpty {
                    Text("可以接着说")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AnswerPalette.label)
                    Text(r.more)
                        .font(.body)
                        .foregroundStyle(Color.primary.opacity(0.88))
                        .lineSpacing(3)
                        .textSelection(.enabled)
                }
                if !r.angles.isEmpty {
                    HStack(alignment: .center) {
                        Text("其他角度")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AnswerPalette.label)
                        Spacer(minLength: 8)
                        if controller.canActOnDeep(sheet) {
                            if state.refreshing {
                                ProgressView().controlSize(.small)
                                    .frame(minHeight: 44)
                            } else {
                                Button("换两个角度") { controller.refreshAngles() }
                                    .font(.footnote)
                                    .buttonStyle(.borderless)
                                    .frame(minHeight: 44)
                            }
                        }
                    }
                    .padding(.top, r.more.isEmpty ? 0 : 4)
                    ForEach(Array(r.angles.enumerated()), id: \.offset) { _, angle in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            if !angle.label.isEmpty {
                                Text(angle.label)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.primary.opacity(0.08), in: .rect(cornerRadius: 6))
                            }
                            Text(angle.text)
                                .font(.body)
                                .foregroundStyle(Color.primary.opacity(0.88))
                                .lineSpacing(3)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            .padding(.top, 20)
        }
    }
}

// MARK: 刚讲了啥

private struct RecapBody: View {
    let recap: ParsedRecap

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !recap.now.isEmpty {
                Text(recap.now)
                    .font(.title2.weight(.semibold))
                    .lineSpacing(4)
                    .padding(.top, 8)
            }
            ForEach(Array(recap.points.enumerated()), id: \.offset) { idx, pt in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\(idx + 1).")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Text(pt)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                }
                .font(.body)
            }
        }
    }
}
