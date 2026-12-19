import SJCore
import SwiftUI

// 演示模式：只给 CI 在模拟器里截图用。
// 启动参数带 `-SJDemoScene <名字>` 时，不连中转、不录音，用假数据直接摆出某个上课界面；
// 正常点图标打开 App 不会带这个参数，完全不受影响。

enum DemoScene: String, CaseIterable {
    /// 上课页：平常（在讲主题）
    case normal
    /// 上课页：被点名，参考答案已好（横幅 + 橙色「看答案」）
    case rollcall
    /// 上课页：字幕重连中 + 下课倒计时
    case countdown
    /// 上课页：录音意外中断（拍照、刚讲了啥仍可用，蓝色继续录音）
    case stopped
    /// 收起上课页：首页卡片和附属条在倒计时（连堂）
    case accessory
    /// 收起上课页：小条里同时有倒计时和点名（C07）
    case accessoryRollcallCountdown
    /// 相机：推迟用完后在相机里倒计时
    case camera
    /// 答案页：被点名，快答 + 换个开头
    case answer
    /// 答案页：还没听清问题、正在准备回答
    case answerWait
    /// 答案页：没听清老师的问题
    case answerUnclear
    /// 答案页：开着答案页到了下课，倒计时细条在底部
    case answerEnd
    /// 答案页：字幕断开时作答
    case answerOffline
    /// 答案页：深想到了（可以接着说 + 其他角度）
    case answerDeep
    /// 答案页：深想发现快答说错，给出修正
    case answerFix
    /// 答案页：老师换了新问题
    case answerNewQ
    /// 答案页：看答案时又被确认点名，题目变了（A）
    case answerCall
    /// 答案页：老师改了题、新题还没听清（D 前 5 秒）
    case answerRetitle
    /// 答案页：改题 5 秒后还没听清，给“重答”（D）
    case answerRetitleLate
    /// 答案页：已滑过快答，修正在上方（C）
    case answerFixAbove
    /// 下课后课次没存上、录音已存好：回到首页，首页挂着“没能保存 · 重试”
    case saveFailedHome
    /// 下课后录音也没存好：上课页留着，录音条报警，不能返回
    case saveFailedAudio

    /// 启动参数里的演示场景；没有就是正常启动
    static var fromLaunch: DemoScene? {
        guard let raw = UserDefaults.standard.string(forKey: "SJDemoScene") else { return nil }
        return DemoScene(rawValue: raw)
    }
}

struct DemoRootView: View {
    let scene: DemoScene
    @StateObject private var controller = ClassController()
    @StateObject private var ui = ClassUI()

    var body: some View {
        RootTabView(controller: controller, now: Date(), ui: ui)
            .task { await stage() }
    }

    private func stage() async {
        let now = Date()
        let c = controller
        c.session = ClassSession(
            id: ClassSession.makeSessionId(now: now),
            title: "高等数学",
            startedAt: now.addingTimeInterval(-45 * 60)
        )
        c.isRunning = true
        c.audioRunning = true
        c.isPaused = false
        c.linkState = .live
        c.statusText = "收音中"
        c.elapsedSeconds = 45 * 60 + 12
        c.captions = [
            .init(id: "demo:1", text: "这一章我们讲关键帧插值。", fin: true),
            .init(id: "demo:2", text: "线性插值是匀速变化，贝塞尔插值可以做出缓入缓出。", fin: true),
            .init(id: "demo:3", text: "大家打开图表编辑器，看一下速度曲线。", fin: true),
            .init(id: "demo:4", text: "那请这位同学说一下，缓入缓出在曲线上是什么形状？", fin: true),
        ]
        c.nowTopic = .init(a: 40, b: 45, topic: "关键帧插值与速度曲线", movie: false)

        let demoAnswer = ParsedAnswer(
            question: "缓入缓出在速度曲线上是什么形状？",
            keywords: [],
            answer: "两头平、中间高的钟形。开始和结束时速度接近 0，中间最快。所以动作起步和停下都更柔和。",
            basis: "首句见字幕｜两头平、中间高的钟形。",
            alt: "就像一座小山包。"
        )
        func openAnswer(_ sheet: ClassController.ActiveSheet) async {
            ui.showClass = true
            try? await Task.sleep(for: .seconds(1.5))
            c.activeSheet = sheet
            c.modal = .answer
        }

        switch scene {
        case .normal:
            ui.showClass = true
        case .saveFailedHome, .saveFailedAudio:
            // 直接摆出下课后保存失败的样子：不调用 endClass，不写本机存储
            let ended = c.session
            c.session = nil
            c.isRunning = false
            c.audioRunning = false
            if let ended { c.demoSaveFailure(ended, scene == .saveFailedHome ? .sessionOnly : .audio) }
            ui.showClass = scene == .saveFailedAudio
        case .rollcall:
            c.nameHits = 1
            c.activeSheet = .init(
                kind: .answer,
                status: "参考答案",
                at: now,
                isNameCall: true,
                answer: demoAnswer
            )
            ui.showClass = true
        case .countdown:
            c.linkState = .reconnecting
            ui.extendedEnd = now.addingTimeInterval(-5)
            ui.showClass = true
        case .stopped:
            c.isPaused = true
            c.audioRunning = false
            c.statusText = "收音中断"
            ui.showClass = true
        case .accessory:
            // 连堂：课表两条中间隔 20 分钟大课间，合成一节，后一条刚结束
            let end = now.addingTimeInterval(-5)
            c.todayOccurrences = [
                CourseOccurrence(summary: "高等数学", start: end.addingTimeInterval(-110 * 60),
                                 end: end.addingTimeInterval(-65 * 60)),
                CourseOccurrence(summary: "高等数学", start: end.addingTimeInterval(-45 * 60), end: end),
            ]
            ui.showClass = false
        case .accessoryRollcallCountdown:
            // 推迟期已过且有未确认点名：小条里同时显示点名入口与倒计时（右边是 +10，没有 ×）
            ui.extendedEnd = now.addingTimeInterval(-(ClassUI.maxHold + 5))
            c.nameHits = 1
            c.activeSheet = .init(
                kind: .answer,
                status: "参考答案",
                at: now,
                isNameCall: true,
                answer: demoAnswer
            )
            ui.showClass = false
        case .camera:
            // 推迟期已过：相机开着也直接在相机里倒数
            ui.extendedEnd = now.addingTimeInterval(-(ClassUI.maxHold + 5))
            ui.showClass = true
            try? await Task.sleep(for: .seconds(1.5))
            c.modal = .camera
        case .answer:
            let at = now.addingTimeInterval(-14)
            c.deepByAt[at] = ClassController.DeepState(status: .running)
            await openAnswer(.init(kind: .answer, status: "参考答案", at: at, isNameCall: true, answer: demoAnswer))
        case .answerWait:
            c.isAsking = true
            await openAnswer(.init(kind: .answer, status: "正在回答", isStreaming: true, at: now,
                                   isNameCall: true, answer: ParsedAnswer()))
        case .answerUnclear:
            await openAnswer(.init(kind: .answer, status: "参考答案", at: now, isNameCall: true,
                                   answer: ParsedAnswer(
                                       question: "未听到明确提问｜老师刚在讲：贝塞尔插值和速度曲线",
                                       answer: "可能是在问速度曲线。",
                                       basis: "⚠ 待核对"
                                   )))
        case .answerEnd:
            // 推迟期已过：答案页开着也开始倒数，答案页不关
            ui.extendedEnd = now.addingTimeInterval(-(ClassUI.maxHold + 5))
            await openAnswer(.init(kind: .answer, status: "参考答案", at: now, isNameCall: true, answer: demoAnswer))
        case .answerOffline:
            c.linkState = .offline
            await openAnswer(.init(kind: .answer, status: "参考答案", at: now, answer: demoAnswer))
        case .answerDeep:
            let at = now.addingTimeInterval(-20)
            c.deepByAt[at] = ClassController.DeepState(status: .done, result: ParsedDeep(
                more: "速度曲线越陡，动作越快；两头平说明起步和停下都在慢慢变速，所以看起来不生硬。",
                angles: [
                    DeepAngle(label: "曲线", text: "线性插值是一条水平线，速度从头到尾一样。"),
                    DeepAngle(label: "观感", text: "缓入缓出更像真实物体，有惯性。"),
                    DeepAngle(label: "操作", text: "在图表编辑器里拖动手柄就能调出这个形状。"),
                ]
            ))
            await openAnswer(.init(kind: .answer, status: "参考答案", at: at, isNameCall: true, answer: demoAnswer))
        case .answerFix:
            let at = now.addingTimeInterval(-16)
            c.deepByAt[at] = ClassController.DeepState(status: .done, result: ParsedDeep(
                more: "",
                fix: "关键帧插值默认是贝塞尔插值。",
                quote: "这个软件默认用的是贝塞尔插值",
                save: "更正一下，默认是贝塞尔插值。"
            ))
            await openAnswer(.init(kind: .answer, status: "参考答案", at: at, isNameCall: true, answer: ParsedAnswer(
                question: "这个软件默认用的是哪种插值？",
                answer: "默认是线性插值。速度从头到尾不变。",
                basis: "⚠ 待核对"
            )))
        case .answerNewQ:
            let at = now.addingTimeInterval(-40)
            c.deepByAt[at] = ClassController.DeepState(status: .failed)
            c.demoNewQuestion = "先不谈形状，那速度曲线上的手柄是干什么的？"
            await openAnswer(.init(kind: .answer, status: "参考答案", at: at, isNameCall: true, answer: demoAnswer))
        case .answerCall:
            let at = now.addingTimeInterval(-30)
            c.demoNotice = .call("那速度曲线上的手柄是干什么的？")
            await openAnswer(.init(kind: .answer, status: "参考答案", at: at, isNameCall: true, answer: demoAnswer))
        case .answerRetitle, .answerRetitleLate:
            let at = now.addingTimeInterval(-20)
            c.demoNotice = .retitled(since: scene == .answerRetitle ? now.addingTimeInterval(3600) : now.addingTimeInterval(-6))
            await openAnswer(.init(kind: .answer, status: "参考答案", at: at, isNameCall: true, answer: ParsedAnswer(
                question: "这个软件默认用的是哪种插值？",
                answer: "默认是贝塞尔插值。可以拉手柄调快慢。",
                basis: "⚠ 待核对"
            )))
        case .answerFixAbove:
            let at = now.addingTimeInterval(-60)
            c.deepByAt[at] = ClassController.DeepState(status: .done, result: ParsedDeep(
                more: "贝塞尔可以拉手柄调快慢，线性只能匀速。",
                fix: "关键帧插值默认是贝塞尔插值。",
                quote: "这个软件默认用的是贝塞尔插值",
                save: "更正一下，默认是贝塞尔插值。"
            ))
            c.demoFixAbove = true
            await openAnswer(.init(kind: .answer, status: "参考答案", at: at, isNameCall: true, answer: ParsedAnswer(
                question: "这个软件默认用的是哪种插值？",
                answer: "默认是线性插值。速度从头到尾不变。",
                basis: "⚠ 待核对"
            )))
        }
    }
}
