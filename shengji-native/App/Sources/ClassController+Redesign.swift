import SJCore
import Foundation

// 新界面用到的控制器方法。
// 最小版：只用 ClassController 现有的非 private 成员，不用改控制器。
// 编译报错如果集中在这个文件，多半是你的控制器和审核副本对不上，按用途改这里就行。

extension ClassController {

    // MARK: 课程名

    /// 正在上的课的显示名（临时课名固定“临时笔记”，其余去掉班级括号）
    var displayTitle: String {
        // 下课没存上、上课页还留着：显示那节课的名字
        let raw = (session?.title ?? endFailureSession?.title ?? settings.subject)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if isTempLessonTitle(raw) { return "临时笔记" }
        let name = displayCourseName(raw)
        return name.isEmpty ? "上课" : name
    }

    // MARK: 回放

    /// 一节课的各段录音，按顺序。录音和字幕文件放在同一个文件夹里。
    func audioURLs(for s: ClassSession) -> [URL] {
        let dir = transcriptFileURL(for: s).deletingLastPathComponent()
        return s.parts
            .filter { $0.bytes > 0 }
            .sorted { $0.idx < $1.idx }
            .map { dir.appendingPathComponent($0.file) }
    }

    // MARK: 上课状态

    /// 真正断网。重连中不算：提问走独立的 HTTPS 请求，不依赖实时字幕连接
    var isOffline: Bool {
        isRunning && linkState == .offline
    }

    var isReconnecting: Bool {
        isRunning && linkState == .reconnecting
    }

    /// 能否发起新的提问（帮我答、刚讲了啥）。查看已有答案不受它限制
    var canStartAsk: Bool {
        canAskNow && !isOffline && !isAsking
    }

    /// 中转地址或口令有问题（需要去 App 设置里改）
    var hasConfigError: Bool {
        guard !errorText.isEmpty else { return false }
        return settings.url.isEmpty || settings.pass.isEmpty
            || errorText.contains("中转") || errorText.contains("口令")
    }

    /// 收音意外中断后自动进入的暂停
    var recordingStopped: Bool {
        isPaused && statusText == "收音中断"
    }

    /// 标题下的副标题：「录音中 32:15」「已暂停 · 已录 32:15」「录音中断 · 已录 32:15」。字幕状态由界面另加
    var recordingSubtitle: String {
        if session == nil { return "已下课" }
        if recordingStopped { return "录音中断 · 已录 \(recordingClock(elapsedSeconds))" }
        if audioInterrupted { return "录音中断 · 等待恢复 · 已录 \(recordingClock(elapsedSeconds))" }
        if isPaused { return "已暂停 · 已录 \(recordingClock(elapsedSeconds))" }
        return "录音中 \(recordingClock(elapsedSeconds))"
    }

    /// 字幕连接的一句话状态（录音照常时才有）：重连中、已断开
    var captionLinkNote: String? {
        guard isRunning, !isPaused else { return nil }
        if isOffline { return "字幕已断开" }
        if isReconnecting { return "字幕重连中" }
        return nil
    }

    /// 「刚讲了啥」：暂停或录音中断时也能用，只总结已录的内容
    var canRecap: Bool {
        canStartAsk || (isPaused && session != nil && !isAsking)
    }

    /// 主按钮「看答案」是不是被点名的答案（是就用橙色）
    var answerIsRollcall: Bool {
        guard let sheet = activeSheet, !sheet.isHistory else { return false }
        return sheet.isNameCall
    }

    /// 当前这次点名的答案状态，给点名提醒条和附属条用
    var rollcallAnswerState: RollcallAnswerState {
        // 答案页开着时被点了新题、还没切过去：提醒条按新题的准备情况显示
        if let pending = pendingCallState { return pending }
        if let sheet = activeSheet, sheet.isNameCall, !sheet.isHistory {
            return sheet.rollcallState
        }
        if roundPreview?.called == true { return roundPreview?.canOpen == true ? .ready : .preparing }
        return .preparing
    }

    /// 打开本节点名的答案（有预览卡就走预览卡）。
    /// saved：还没看的点名答案；它已被「刚讲了啥」等新答案顶掉时，换回它再打开（只读已有结果，不发新请求）
    func openRollcallAnswer(saved: ActiveSheet? = nil) {
        // 等新题超时的点名：点它直接返回，不落回无关的旧答案（五审 M09）
        if expirePendingCallOnTap() {
            showToast("这次点名的新题没听清，提醒已撤掉")
            return
        }
        // 被点新题后先关了答案页：点提醒条直接按点名答新题（有备答就接管）
        if answerPendingCall() { return }
        // 新题还没听清：等着，不打开无关的旧答案（B03）
        if pendingCallWaitingQuestion {
            showToast("老师的新题还没听清，听清后自动准备回答")
            return
        }
        if roundPreview?.called == true, roundPreview?.canOpen == true {
            openRoundAnswer()
        } else if let sheet = activeSheet, sheet.isNameCall, !sheet.isHistory {
            modal = .answer
        } else if let saved, !isAsking {
            restoreRollcallSheet(saved)
            modal = .answer
        }
    }

    // MARK: 记录

    /// 这节课里被点名过的问题
    func rollcallMarks(in s: ClassSession) -> [Mark] {
        s.marks.filter { isRealMark($0) && $0.error.isEmpty && !($0.name ?? "").isEmpty }
    }

    /// 记录列表第二行：被点名时的问题；没有就用提纲最后一段的主题
    func summaryLine(for s: ClassSession) -> String {
        if let m = rollcallMarks(in: s).last, !m.question.isEmpty { return m.question }
        if let items = s.outline.flatMap({ parseOutline($0.text)?.items }), !items.isEmpty {
            return items.map(\.topic).prefix(2).joined(separator: "、")
        }
        let qa = realMarks(s.marks).filter { $0.error.isEmpty }.count
        return qa > 0 ? "\(qa) 条课堂问答" : "没有问答"
    }
}

enum RollcallAnswerState {
    case preparing
    case ready
    case failed
}

extension ClassController.ActiveSheet {
    /// 点名提醒条显示的状态：先看中断、未完成，再认明确成功。当前页和暂存的未读页共用（五审 S06）
    var rollcallState: RollcallAnswerState {
        if isStreaming { return .preparing }
        if isError || interrupted || unfinished { return .failed }
        return .ready
    }
}
