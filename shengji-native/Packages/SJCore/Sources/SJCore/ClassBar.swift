import Foundation

public enum RecPhase: Equatable {
    case running
    case paused
    case resuming
    case interrupted(reason: String?)
    case saving
    case saveFailed(SaveFailure)
    case ended
}

public enum SaveFailure: Equatable {
    /// 课次没存上，但已确认音频文件封存成功
    case sessionOnly
    /// 音频封存失败（或不能确认封存成功）
    case audio
}

public enum CaptionLink: Equatable {
    case ok
    case reconnecting
    case down
}

public enum RollcallPrep: Equatable {
    case preparing
    case ready
    case failed
}

public enum BarPlace: Equatable {
    case classPage
    case tabBarShown
    case tabBarCollapsed
}

public struct ClassBarInput: Equatable {
    public var phase: RecPhase
    public var elapsed: Int
    public var caption: CaptionLink
    public var rollcall: RollcallPrep?
    public var rollcallDismissed: Bool
    public var hasAnswer: Bool
    public var answerUnseen: Bool
    public var endRemaining: Int?
    public var notesUnsaved: Bool
    public var place: BarPlace

    public init(
        phase: RecPhase = .running,
        elapsed: Int = 0,
        caption: CaptionLink = .ok,
        rollcall: RollcallPrep? = nil,
        rollcallDismissed: Bool = false,
        hasAnswer: Bool = false,
        answerUnseen: Bool = false,
        endRemaining: Int? = nil,
        notesUnsaved: Bool = false,
        place: BarPlace = .classPage
    ) {
        self.phase = phase
        self.elapsed = elapsed
        self.caption = caption
        self.rollcall = rollcall
        self.rollcallDismissed = rollcallDismissed
        self.hasAnswer = hasAnswer
        self.answerUnseen = answerUnseen
        self.endRemaining = endRemaining
        self.notesUnsaved = notesUnsaved
        self.place = place
    }
}

public struct ClassBarModel: Equatable {
    public enum Left: Equatable {
        case pause
        case resume
        case disabled
    }

    public enum Center: Equatable {
        case clock(String)
        case paused(String)
        case interrupted(title: String, detail: String)
        case rollcall(title: String, detail: String)
        case resuming(String)
        case saving(String)
        case saveFailed(title: String, detail: String)
        case ended(String)
    }

    public enum Ask: Equatable {
        case normal
        case dot
        case disabled(hint: String)
    }

    public var left: Left
    public var center: Center
    public var showsPhoto: Bool
    public var showsRecap: Bool
    public var ask: Ask?
    public var showsDismiss: Bool
    public var showsRetry: Bool
    public var floatingCountdown: Int?
    public var redBar: String?
    public var holdToEnd: Bool
    public var backEnabled: Bool

    public init(
        left: Left,
        center: Center,
        showsPhoto: Bool,
        showsRecap: Bool,
        ask: Ask?,
        showsDismiss: Bool,
        showsRetry: Bool,
        floatingCountdown: Int?,
        redBar: String?,
        holdToEnd: Bool,
        backEnabled: Bool
    ) {
        self.left = left
        self.center = center
        self.showsPhoto = showsPhoto
        self.showsRecap = showsRecap
        self.ask = ask
        self.showsDismiss = showsDismiss
        self.showsRetry = showsRetry
        self.floatingCountdown = floatingCountdown
        self.redBar = redBar
        self.holdToEnd = holdToEnd
        self.backEnabled = backEnabled
    }
}

/// 净上课秒数格式化：59→“00:59”，2712→“45:12”，3725→“1:02:05”（与 ClassController.elapsedText 一致）
public func barClock(_ sec: Int) -> String {
    let clamped = max(0, sec)
    let h = clamped / 3600
    let m = (clamped % 3600) / 60
    let s = clamped % 60
    if h > 0 {
        return String(format: "%d:%02d:%02d", h, m, s)
    }
    return String(format: "%02d:%02d", m, s)
}

/// 题目页的“重新回答”“听追问”能不能点
public func followupAllowed(phase: RecPhase, caption: CaptionLink) -> Bool {
    phase == .running && caption == .ok
}

/// 首页底部常驻的那一行。count：没存上的课次有几节，两节以上写出节数
public func homeSaveBanner(_ f: SaveFailure?, count: Int = 1) -> String? {
    switch f {
    case .sessionOnly:
        return count > 1 ? "\(count) 节课没能保存 · 重试" : "没能保存 · 重试"
    case .audio:
        return count > 1 ? "\(count) 节课录音没存好 · 重试" : "录音没存好 · 重试"
    case nil:
        return nil
    }
}

private func computeAsk(_ i: ClassBarInput) -> ClassBarModel.Ask {
    let isInterrupted: Bool
    if case .interrupted = i.phase {
        isInterrupted = true
    } else {
        isInterrupted = false
    }
    let isPaused = i.phase == .paused
    let captionDown = i.caption != .ok
    if isInterrupted || isPaused || captionDown {
        if i.hasAnswer {
            return .dot
        }
        if isInterrupted {
            return .disabled(hint: "录音中断，暂时不能提问。")
        }
        if isPaused {
            return .disabled(hint: "已暂停，暂时不能提问。")
        }
        return .disabled(hint: "字幕未连接，暂时不能提问。")
    }
    return i.answerUnseen ? .dot : .normal
}

/// 录音条状态归纳（纯函数）
public func classBar(_ i: ClassBarInput) -> ClassBarModel {
    let clock = barClock(i.elapsed)
    let expanded = i.place != .tabBarCollapsed
    let redBar = i.notesUnsaved ? "笔记未保存，请检查本机空间" : nil

    if case let .saveFailed(failure) = i.phase {
        let center: ClassBarModel.Center
        switch failure {
        case .sessionOnly:
            center = .saveFailed(title: "课次没存上", detail: "录音已存好")
        case .audio:
            center = .saveFailed(title: "录音没存好", detail: "请检查本机空间后重试")
        }
        return ClassBarModel(
            left: .disabled,
            center: center,
            showsPhoto: false,
            showsRecap: false,
            ask: nil,
            showsDismiss: false,
            showsRetry: true,
            floatingCountdown: nil,
            redBar: nil,
            holdToEnd: false,
            backEnabled: failure == .sessionOnly
        )
    }

    if i.phase == .saving {
        return ClassBarModel(
            left: .disabled,
            center: .saving("正在保存…"),
            showsPhoto: false,
            showsRecap: false,
            ask: nil,
            showsDismiss: false,
            showsRetry: false,
            floatingCountdown: nil,
            redBar: nil,
            holdToEnd: false,
            backEnabled: false
        )
    }

    if i.phase == .ended {
        return ClassBarModel(
            left: .disabled,
            center: .ended("已下课"),
            showsPhoto: false,
            showsRecap: false,
            ask: nil,
            showsDismiss: false,
            showsRetry: false,
            floatingCountdown: nil,
            redBar: nil,
            holdToEnd: false,
            backEnabled: true
        )
    }

    if case let .interrupted(reason) = i.phase {
        let detail: String
        if let reason, !reason.isEmpty {
            detail = "已录 \(clock) · \(reason)"
        } else {
            detail = "已录 \(clock)"
        }
        return ClassBarModel(
            left: .resume,
            center: .interrupted(title: "录音中断", detail: detail),
            showsPhoto: expanded,
            showsRecap: expanded,
            ask: computeAsk(i),
            showsDismiss: false,
            showsRetry: false,
            floatingCountdown: i.endRemaining,
            redBar: redBar,
            holdToEnd: true,
            backEnabled: true
        )
    }

    if i.phase == .resuming {
        return ClassBarModel(
            left: .disabled,
            center: .resuming("正在恢复录音…"),
            showsPhoto: expanded,
            showsRecap: expanded,
            ask: nil,
            showsDismiss: false,
            showsRetry: false,
            floatingCountdown: i.endRemaining,
            redBar: redBar,
            holdToEnd: false,
            backEnabled: true
        )
    }

    if let prep = i.rollcall, !i.rollcallDismissed {
        let detail: String
        switch prep {
        case .preparing:
            detail = "正在准备参考答案…"
        case .ready:
            detail = "查看题目与参考答案"
        case .failed:
            detail = "未拿到答案 · 点此查看"
        }
        return ClassBarModel(
            left: i.phase == .paused ? .resume : .pause,
            center: .rollcall(title: "可能被点名", detail: detail),
            showsPhoto: false,
            showsRecap: false,
            ask: computeAsk(i),
            showsDismiss: true,
            showsRetry: false,
            floatingCountdown: i.endRemaining,
            redBar: redBar,
            holdToEnd: true,
            backEnabled: true
        )
    }

    if i.phase == .paused {
        return ClassBarModel(
            left: .resume,
            center: .paused("已暂停"),
            showsPhoto: expanded,
            showsRecap: expanded,
            ask: computeAsk(i),
            showsDismiss: false,
            showsRetry: false,
            floatingCountdown: i.endRemaining,
            redBar: redBar,
            holdToEnd: true,
            backEnabled: true
        )
    }

    return ClassBarModel(
        left: .pause,
        center: .clock(clock),
        showsPhoto: expanded,
        showsRecap: expanded,
        ask: computeAsk(i),
        showsDismiss: false,
        showsRetry: false,
        floatingCountdown: i.endRemaining,
        redBar: redBar,
        holdToEnd: true,
        backEnabled: true
    )
}
