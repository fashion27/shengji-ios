import SJCore
import SwiftUI

// 只属于界面的状态和偏好。录音、提问、点名这些仍然在 ClassController 里。

@MainActor
final class ClassUI: ObservableObject {
    // MARK: 上课页

    /// 上课页是否在课堂标签的导航栈里；收起后只剩标签栏上方的附属条
    @Published var showClass = false
    /// 由新录音条按住下课触发的确认弹窗
    @Published var confirmEndFromBar = false
    /// 还没看的本节点名答案（含没拿到答案）。附属条和底栏据此显示「看答案」；
    /// 存下整份，被「刚讲了啥」等新答案顶掉后仍能打开
    @Published var unseenRollcall: ClassController.ActiveSheet?
    var answerUnseen: Bool { unseenRollcall != nil }
    /// 已经看过（或已标记看过）的点名答案，按出题时间认。换回旧答案时不再算新答案
    var seenAnswerAt: Date?
    /// 「延长 10 分钟」后新的下课时间
    @Published var extendedEnd: Date?
    /// 用户已确认过的点名次数；controller.nameHits 比它大就显示点名提醒
    @Published var acknowledgedNameHits = 0
    /// App 是否在前台。由 RootTabView 跟着 scenePhase 更新，给每秒的 tick 用
    var appActive = true
    /// 下课倒计时的截止时刻；nil 表示没在倒计时
    @Published private(set) var endDeadline: Date?

    // MARK: 首页与详情页

    @Published var homePick: HomePick?
    @Published var homeHold: HomeHold?
    /// 当前首页主书的课名（不含用户滑过去的那本），供课表、看板、书架取底色
    @Published var mainBookTitle: String = "临时笔记"
    @Published var visibleLessonDetails: Set<UUID> = []
    /// 登记额外弹层（导入/详情/滑动/看板），点通知时用于先关掉再弹答案
    @Published var extraSheets: Set<String> = []
    @Published var closeSheetsToken: Int = 0
    enum AnswerGate: Equatable { case idle, waiting, open }
    @Published var answerGate: AnswerGate = .idle
    @Published var answerVisible = false
    /// 仅演示模式使用（避免写入本机磁盘、也不改动 ClassController）
    @Published var demoSlots: [ScheduleSlot]? = nil
    @Published var demoEffectiveFrom: Date? = nil
    @Published var demoDeskHasNew: Bool? = nil
    @Published var demoUnfinished: [String: Bool]? = nil

    func effectiveSlots(_ controller: ClassController) -> [ScheduleSlot] {
        demoSlots ?? controller.scheduleSlots
    }

    func effectiveScheduleStart(_ controller: ClassController) -> Date? {
        demoEffectiveFrom ?? controller.scheduleEffectiveFrom
    }

    func effectiveDeskHasNew(_ controller: ClassController) -> Bool {
        demoDeskHasNew ?? controller.deskHasNewSchedule
    }

    func effectiveUnfinished(_ controller: ClassController) -> [String: Bool] {
        demoUnfinished ?? controller.study.unfinished(address: controller.settings.url)
    }
    var leftHomeAt: Date?

    func leaveHome(now: Date = Date()) {
        if leftHomeAt == nil {
            leftHomeAt = now
        }
    }

    func enterHome(now: Date = Date()) {
        if let left = leftHomeAt, now.timeIntervalSince(left) >= 120 {
            if shouldClearHomePick(homePick, leftHomeAt: left, now: now) {
                homePick = nil
            }
            homeHold = nil
        }
        leftHomeAt = nil
    }

    func attach(_ controller: ClassController) {
        controller.onClassStarted = { [weak self] in
            guard let self else { return }
            self.homePick = nil
            self.homeHold = nil
        }
        controller.onClassEnded = { [weak self] bookID, now in
            guard let self else { return }
            self.homePick = nil
            if let bookID, !bookID.isEmpty, bookID != "temp" {
                self.homeHold = HomeHold(bookID: bookID, until: now.addingTimeInterval(600))
            } else {
                self.homeHold = nil
            }
        }
    }

    /// 本次下课时间的推迟期已过（或倒数已开始）
    private(set) var holdExpired = false
    private var notifiedEnd: Date?

    static let endNotificationID = "class-end"

    init() {}

    // MARK: 点名提醒

    func hasPendingRollcall(_ controller: ClassController) -> Bool {
        guard controller.isInClass else { return false }
        return controller.nameHits > acknowledgedNameHits
    }

    /// upTo：只确认到第几次点名（作废的那次），后来的点名提醒照常显示（五审 M09）
    func acknowledgeRollcall(_ controller: ClassController, upTo hit: Int? = nil) {
        acknowledgedNameHits = hit.map { max(acknowledgedNameHits, min($0, controller.nameHits)) } ?? controller.nameHits
    }

    // MARK: 下课提示

    /// 这节课按课表几点下课；延长过就用延长后的时间。不是课表里的课返回 nil。
    func classEnd(for controller: ClassController) -> Date? {
        if let extendedEnd { return extendedEnd }
        return classBlock(for: controller)?.end
    }

    /// 本节在课表里的那一段。连堂（同一门课相邻两条、间隔不超过 30 分钟）先合成一段，
    /// 大课间不倒计时，只在最后一条结束时倒计时。merged 表示这段由几条合成
    func classBlock(for controller: ClassController) -> (end: Date, merged: Bool)? {
        guard let session = controller.session else { return nil }
        return effectiveAutoEndBlock(
            title: session.title,
            startedAt: session.startedAt,
            plannedStart: session.plannedStart,
            plannedEnd: session.plannedEnd,
            noPlannedEnd: session.noPlannedEnd == true,
            today: controller.todayOccurrences
        )
    }

    /// 首页、上课页副标题用：「11:30 下课」或「11:30 连堂结束」
    func classEndLabel(for controller: ClassController) -> String? {
        if let extendedEnd { return "延长到 \(hourMinute.string(from: extendedEnd))" }
        guard let block = classBlock(for: controller) else { return nil }
        return "\(hourMinute.string(from: block.end)) \(block.merged ? "连堂结束" : "下课")"
    }

    /// 到下课时间后先倒数 60 秒，再停止并保存。
    static let endGrace: TimeInterval = 60
    /// 答案、相机、设置开着或点名未确认时，倒计时最多推迟这么久，免得一直不停
    static let maxHold: TimeInterval = 5 * 60

    /// 倒计时还剩几秒；nil 表示没在倒计时
    func endRemaining(now: Date = Date()) -> Int? {
        endDeadline.map { max(0, Int($0.timeIntervalSince(now).rounded(.up))) }
    }

    /// 延长 10 分钟，返回新的下课时间
    @discardableResult
    func extendClass(_ controller: ClassController, minutes: Int = 10) -> Date {
        let base = max(classEnd(for: controller) ?? Date(), Date())
        let end = base.addingTimeInterval(TimeInterval(minutes * 60))
        extendedEnd = end
        clearCountdown()
        return end
    }

    /// 照片保护：从按下快门到照片存进本节为止，不停录、不关相机；超过这么久仍没存完就不再等
    static let photoGuard: TimeInterval = 15
    /// 按下快门的时刻；nil 表示没有正在拍或正在存的照片
    @Published private(set) var photoBusySince: Date?

    func beginPhoto() { photoBusySince = Date() }
    func endPhoto() { if photoBusySince != nil { photoBusySince = nil } }

    /// 下课阶段，给上课页以外的地方（相机）显示用
    enum EndPhase: Equatable {
        case none
        /// 已到下课时间，还在推迟期；最晚 latest 开始倒数
        case holding(end: Date, latest: Date)
        case countdown(end: Date, remain: Int)
        /// 倒数已到，等照片存好再停录
        case waitingPhoto(end: Date)
    }

    func endPhase(_ controller: ClassController, now: Date = Date()) -> EndPhase {
        guard controller.isInClass, !controller.isPaused,
              let end = classEnd(for: controller), now >= end else { return .none }
        guard let remain = endRemaining(now: now) else {
            return .holding(end: end, latest: end.addingTimeInterval(Self.maxHold))
        }
        if remain == 0, photoBusySince != nil { return .waitingPhoto(end: end) }
        return .countdown(end: end, remain: remain)
    }

    /// 每秒调用一次（RootTabView 里的循环）；相机开关、快门、照片存好时也立即调用。
    /// - active: App 在前台
    /// - covered: 答案、设置开着，挡住了倒计时横幅
    /// - cameraOpen: 相机开着（相机里有自己的倒计时横幅，不用关）
    /// - rollcallPending: 有没确认的点名
    /// 到下课时间后，这些情况最多推迟到「下课时间 + maxHold」，反复开关不会重新计时；
    /// 倒数一旦开始就不再推迟，开关相机也不重给 60 秒
    func tick(_ controller: ClassController, active: Bool, covered: Bool, cameraOpen: Bool,
              rollcallPending: Bool, now: Date = Date()) {
        guard controller.isInClass, !controller.isPaused,
              let end = classEnd(for: controller), now >= end else {
            setDeadline(nil)
            holdExpired = false
            return
        }
        guard active else {
            // 后台、锁屏：不停录音，只提醒一次；回到前台后重新给完整的 60 秒
            setDeadline(nil)
            if notifiedEnd != end {
                notifiedEnd = end
                TestNotifier.notify(
                    identifier: Self.endNotificationID,
                    title: "到下课时间了",
                    body: "《\(controller.displayTitle)》仍在录音，打开声记可延长或停止",
                    userInfo: ["kind": "class_end"]
                )
            }
            return
        }
        if endDeadline == nil, !holdExpired {
            let held = covered || cameraOpen || rollcallPending
            if held, now < end.addingTimeInterval(Self.maxHold) { return }
            holdExpired = true
        }
        // 开始倒数前必须让人看得到：设置开着就先关掉，露出倒计时横幅。
        // 答案页不关（倒计时细条在答案页底部），相机不关（横幅在相机里）
        if endDeadline == nil, controller.modal == .settings {
            controller.modal = nil
        }
        let deadline = endDeadline ?? now.addingTimeInterval(Self.endGrace)
        setDeadline(deadline)
        guard now >= deadline else { return }
        // 正在拍或正在存照片：等存好再停录，最多等 photoGuard
        var photoTimedOut = false
        if let since = photoBusySince {
            if now.timeIntervalSince(since) < Self.photoGuard { return }
            photoTimedOut = true
        }
        controller.endClass()
        // 没存上时上课页也留着，让保存失败的提示看得到
        let keepAnswer = controller.modal == .answer || controller.endFailure != nil
        if photoTimedOut {
            controller.showToast("照片没能及时保存，录音已停止")
        } else if cameraOpen {
            let saved = controller.toastMessage
            let fallback = controller.endFailure == nil ? "已到下课时间，录音已停止并保存" : "已到下课时间，录音已停止，课次没能保存"
            controller.showToast(saved.isEmpty ? fallback : "已到下课时间，录音已停止。\(saved)")
        }
        reset(keepClassView: keepAnswer)
    }

    /// 只在值变化时赋值：每秒的 tick 不应让整个界面每秒重绘
    private func setDeadline(_ value: Date?) {
        if endDeadline != value { endDeadline = value }
    }

    private func clearCountdown() {
        setDeadline(nil)
        holdExpired = false
        notifiedEnd = nil
        TestNotifier.withdraw(identifier: Self.endNotificationID)
    }

    /// 打开本节点名的答案；已被新答案顶掉时换回没看的那份
    func openRollcallAnswer(_ controller: ClassController) {
        controller.openRollcallAnswer(saved: unseenRollcall)
    }

    /// 点名答案的状态：没看的那份被顶掉时，按存下的那份算
    func rollcallState(_ controller: ClassController) -> RollcallAnswerState {
        // 有待切换的点名新题时按新题显示，不让上一份没看的点名抢先
        if controller.pendingCallState == nil, let saved = unseenRollcall,
           !(controller.activeSheet?.isNameCall == true && controller.activeSheet?.isHistory == false) {
            return saved.rollcallState
        }
        return controller.rollcallAnswerState
    }

    /// keepClassView：下课时答案页还开着，先不关上课页（答案页挂在它上面），关掉答案后再收起
    func reset(keepClassView: Bool = false) {
        if !keepClassView { showClass = false }
        unseenRollcall = nil
        seenAnswerAt = nil
        extendedEnd = nil
        acknowledgedNameHits = 0
        photoBusySince = nil
        clearCountdown()
    }
}

/// 统一登记/注销额外弹层并响应 closeSheetsToken。
struct ExtraSheetTracker: ViewModifier {
    @ObservedObject var ui: ClassUI
    let id: String
    let active: Bool
    let onClose: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: active, initial: true) { _, isActive in
                if isActive {
                    ui.extraSheets.insert(id)
                } else {
                    ui.extraSheets.remove(id)
                }
            }
            .onChange(of: ui.closeSheetsToken) { _, _ in
                if active {
                    onClose()
                }
            }
            .onDisappear {
                ui.extraSheets.remove(id)
            }
    }
}

extension View {
    func trackExtraSheet(_ ui: ClassUI, id: String, active: Bool, onClose: @escaping () -> Void) -> some View {
        modifier(ExtraSheetTracker(ui: ui, id: id, active: active, onClose: onClose))
    }
}

/// 归课成功后详情页与看板共用的处理逻辑（甲 5 / 甲 6）。
/// 返回需要弹出的确认上传方式；返回 nil 表示仅提示、不弹窗（用户点了确认才上传）。
@MainActor
func handlePostFileLesson(
    controller: ClassController,
    session: ClassSession,
    course: String?
) -> StudyMode? {
    guard controller.fileLesson(session, to: course) else { return nil }
    guard let course else { return nil }
    let name = displayCourseName(course)
    let mode = controller.study.selection(for: controller.settings.url)
    if mode == .local {
        controller.showToast("已归到\(name)")
        return nil
    }
    if controller.isInClass || controller.statusText == "准备中" || controller.study.activeID != nil {
        controller.showToast("已归到\(name)，稍后再上传")
        return nil
    }
    if mode.paid && session.parts.isEmpty {
        controller.showToast("已归到\(name)")
        return nil
    }
    return mode
}
