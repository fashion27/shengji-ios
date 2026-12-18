import SJCore
import SwiftUI

// 演示模式：只给 CI 在模拟器里截图用。
// 启动参数带 `-SJDemoScene <名字>` 时，不连中转、不录音，用假数据直接摆出某个上课界面；
// 正常点图标打开 App 不会带这个参数，完全不受影响。

enum DemoScene: String, CaseIterable {
    /// 上课页：在讲主题 + 重连中
    case normal
    /// 上课页：被点名，参考答案已好
    case rollcall
    /// 上课页：连不上字幕服务 + 下课倒计时同时出现
    case countdown
    /// 上课页：录音停了
    case stopped
    /// 收起上课页：标签栏上方附属条在倒计时
    case accessory
    /// 相机：推迟用完后在相机里倒计时
    case camera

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
        ui.darkWhileRecording = true

        switch scene {
        case .normal:
            c.linkState = .reconnecting
            ui.showClass = true
        case .rollcall:
            c.nameHits = 1
            c.activeSheet = .init(
                kind: .answer,
                status: "参考答案",
                at: now,
                isNameCall: true,
                answer: ParsedAnswer(
                    question: "缓入缓出在速度曲线上是什么形状？",
                    keywords: ["速度曲线", "缓入缓出"],
                    answer: "两头平、中间高的钟形：开始和结束时速度接近 0，中间最快。",
                    basis: "笔记｜关键帧插值"
                )
            )
            ui.showClass = true
        case .countdown:
            c.errorText = "连不上中转：请求超时"
            ui.extendedEnd = now.addingTimeInterval(-5)
            ui.showClass = true
        case .stopped:
            c.isPaused = true
            c.audioRunning = false
            c.statusText = "收音中断"
            ui.showClass = true
        case .accessory:
            ui.extendedEnd = now.addingTimeInterval(-5)
            ui.showClass = false
        case .camera:
            // 推迟期已过：相机开着也直接在相机里倒数
            ui.extendedEnd = now.addingTimeInterval(-(ClassUI.maxHold + 5))
            ui.showClass = true
            try? await Task.sleep(for: .seconds(1.5))
            c.modal = .camera
        }
    }
}
