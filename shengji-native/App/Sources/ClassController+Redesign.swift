import SJCore
import Foundation

// 新界面用到的控制器方法。
// 最小版：只用 ClassController 现有的非 private 成员，不用改控制器。
// 编译报错如果集中在这个文件，多半是你的控制器和审核副本对不上，按用途改这里就行。

extension ClassController {

    // MARK: 课程名

    /// 正在上的课的显示名（去掉班级括号）
    var displayTitle: String {
        let raw = session?.title ?? settings.subject
        let name = displayCourseName(raw.trimmingCharacters(in: .whitespacesAndNewlines))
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

    /// 标题下的副标题：「录音中 32:15」「已暂停 · 已录 32:15」。离线、重连中的前缀由界面另加
    var recordingSubtitle: String {
        if isPaused { return "已暂停 · 已录 \(recordingClock(elapsedSeconds))" }
        return "录音中 \(recordingClock(elapsedSeconds))"
    }

    /// 当前这次点名的答案状态，给点名提醒条和附属条用
    var rollcallAnswerState: RollcallAnswerState {
        if let sheet = activeSheet, sheet.isNameCall, !sheet.isHistory {
            if sheet.isStreaming { return .preparing }
            if sheet.isError { return .failed }
            return .ready
        }
        if roundPreview?.called == true { return roundPreview?.canOpen == true ? .ready : .preparing }
        return .preparing
    }

    /// 打开本节点名的答案（有预览卡就走预览卡）。
    /// saved：还没看的点名答案；它已被「刚讲了啥」等新答案顶掉时，换回它再打开（只读已有结果，不发新请求）
    func openRollcallAnswer(saved: ActiveSheet? = nil) {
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
