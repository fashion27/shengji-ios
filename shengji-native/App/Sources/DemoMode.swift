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
    /// F5 首页场景（2026-12-18 周五基准）
    case home
    case homeEnding
    case homeStopped
    case homeDone
    case homeTomorrow
    case homeNoSchedule
    case homeTemp
    case homeError
    /// F6 书架场景
    case shelf
    case semesters
    case shelfNew
    case search
    /// F7 课程页场景
    case course
    case courseHistory
    case courseEmpty
    /// F9 课节详情场景
    case lesson
    case lessonPlaying
    case lessonFixes
    case lessonRecording
    case lessonTemp
    /// F10 课表与看板场景
    case schedule
    case schedulePast
    case scheduleMonth
    case scheduleClash
    case scheduleNoClass
    case scheduleNone
    case dashboard
    case dashboardNew
    case scheduleImport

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
    @State private var demoNow: Date = DemoRootView.makeDate(2026, 12, 18, 14, 5)
    @State private var initialTab: RootTab = .classroom
    @State private var initialShelfPath: [ShelfRoute] = []
    @State private var initialZoomCourse: CourseRef? = nil
    @State private var initialDetailID: String? = nil
    @State private var initialDetailFileMenu = false
    @State private var initialSchedulePath: [ScheduleRoute] = []
    @State private var initialScheduleMonth = false
    @State private var demoImportCourses: [IcsCourse]? = nil

    static var demoCalendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return c
    }

    static func makeDate(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Date {
        demoCalendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    init(scene: DemoScene) {
        NSTimeZone.default = TimeZone(secondsFromGMT: 8 * 3600)!
        self.scene = scene
        switch scene {
        case .shelf:
            _initialTab = State(initialValue: .courses)
        case .semesters, .shelfNew:
            _initialTab = State(initialValue: .courses)
            _initialShelfPath = State(initialValue: [.semesters])
        case .search:
            _initialTab = State(initialValue: .courses)
            _initialShelfPath = State(initialValue: [.search])
        case .course:
            _initialTab = State(initialValue: .courses)
            _initialZoomCourse = State(initialValue: CourseRef(key: courseKey("高等数学"), title: "高等数学", semester: Semester(year: 2026, term: .autumn), isTemp: false))
        case .courseHistory:
            _initialTab = State(initialValue: .courses)
            _initialZoomCourse = State(initialValue: CourseRef(key: courseKey("世界通史"), title: "世界通史", semester: Semester(year: 2025, term: .autumn), isTemp: false))
        case .courseEmpty:
            _initialTab = State(initialValue: .courses)
            _initialZoomCourse = State(initialValue: CourseRef(key: courseKey("线性代数"), title: "线性代数", semester: Semester(year: 2026, term: .autumn), isTemp: false))
        case .lesson, .lessonPlaying, .lessonFixes, .lessonRecording:
            _initialTab = State(initialValue: .courses)
            _initialShelfPath = State(initialValue: [.lesson("lesson-demo")])
        case .lessonTemp:
            _initialTab = State(initialValue: .courses)
            _initialShelfPath = State(initialValue: [.lesson("lesson-temp")])
            _initialDetailFileMenu = State(initialValue: true)
        case .schedule, .schedulePast, .scheduleClash, .scheduleNoClass, .scheduleNone:
            _initialTab = State(initialValue: .schedule)
        case .scheduleMonth:
            _initialTab = State(initialValue: .schedule)
            _initialScheduleMonth = State(initialValue: true)
        case .dashboard, .dashboardNew:
            _initialTab = State(initialValue: .schedule)
            _initialSchedulePath = State(initialValue: [.dashboard])
        case .scheduleImport:
            _initialTab = State(initialValue: .schedule)
            _demoImportCourses = State(initialValue: [
                IcsCourse(key: courseKey("高等数学"), title: "高等数学", times: ["周三 14:00–15:35", "周五 14:00–15:35"], slots: [ScheduleSlot(weekday: 2, start: "14:00", end: "15:35", title: "高等数学", dates: ["2026-12-16", "2026-12-23"])]),
                IcsCourse(key: courseKey("线性代数"), title: "线性代数", times: ["周二 10:00–11:35"], slots: [ScheduleSlot(weekday: 1, start: "10:00", end: "11:35", title: "线性代数", dates: ["2026-12-15", "2026-12-22"])]),
                IcsCourse(key: courseKey("大学英语"), title: "大学英语", times: ["周一 08:00–09:35"], slots: [ScheduleSlot(weekday: 0, start: "08:00", end: "09:35", title: "大学英语", dates: ["2026-12-14", "2026-12-21"])]),
            ])
        default:
            break
        }
    }

    var body: some View {
        RootTabView(
            controller: controller,
            now: demoNow,
            ui: ui,
            initialTab: initialTab,
            initialShelfPath: initialShelfPath,
            initialZoomCourse: initialZoomCourse,
            demoOpenFileMenu: initialDetailFileMenu,
            initialSchedulePath: initialSchedulePath,
            initialScheduleMonth: initialScheduleMonth,
            demoImportCourses: demoImportCourses
        )
        .task { await stage() }
    }

    private static func writeDemoSilentWav(sessionId: String, fileName: String, seconds: Int = 60) -> Int {
        let store = SessionStore()
        let url = store.audioURL(sessionId: sessionId, fileName: fileName)
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let sampleRate: UInt32 = 8000
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let bytesPerSample = UInt32(bitsPerSample / 8)
        let dataSize = sampleRate * UInt32(seconds) * bytesPerSample
        let riffSize = 36 + dataSize
        var data = Data()
        data.reserveCapacity(Int(44 + dataSize))
        data.append(contentsOf: "RIFF".utf8)
        withUnsafeBytes(of: riffSize.littleEndian) { data.append(contentsOf: $0) }
        data.append(contentsOf: "WAVEfmt ".utf8)
        let fmtSize: UInt32 = 16
        withUnsafeBytes(of: fmtSize.littleEndian) { data.append(contentsOf: $0) }
        let audioFormat: UInt16 = 1
        withUnsafeBytes(of: audioFormat.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: channels.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: sampleRate.littleEndian) { data.append(contentsOf: $0) }
        let byteRate = sampleRate * UInt32(channels) * bytesPerSample
        withUnsafeBytes(of: byteRate.littleEndian) { data.append(contentsOf: $0) }
        let blockAlign = channels * (bitsPerSample / 8)
        withUnsafeBytes(of: blockAlign.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: bitsPerSample.littleEndian) { data.append(contentsOf: $0) }
        data.append(contentsOf: "data".utf8)
        withUnsafeBytes(of: dataSize.littleEndian) { data.append(contentsOf: $0) }
        data.append(Data(count: Int(dataSize)))
        try? data.write(to: url, options: .atomic)
        return data.count
    }

    private func stage() async {
        // 演示模式统一使用东八区，避免 CI 模拟器 UTC 导致时间早 8 小时
        NSTimeZone.default = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = demoNow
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
            .init(id: "demo:1", text: "这一章我们讲极限与连续性。", fin: true),
            .init(id: "demo:2", text: "用夹逼准则求数列极限时，先找左右两个边界。", fin: true),
            .init(id: "demo:3", text: "大家看一下黑板上的例题，把通项放缩出来。", fin: true),
            .init(id: "demo:4", text: "那请这位同学说一下，夹逼准则成立的前提是什么？", fin: true),
        ]
        c.nowTopic = .init(a: 40, b: 45, topic: "极限与夹逼准则", movie: false)

        let demoAnswer = ParsedAnswer(
            question: "夹逼准则成立的前提是什么？",
            keywords: [],
            answer: "从某一项起，中间数列夹在左右两个数列之间，并且左右两个数列收敛到同一个极限。",
            basis: "首句见字幕｜从某一项起，中间数列夹在左右两个数列之间。",
            alt: "两边极限相等，中间就被夹到同一个值。"
        )
        func openAnswer(_ sheet: ClassController.ActiveSheet) async {
            ui.showClass = true
            try? await Task.sleep(for: .seconds(1.5))
            c.activeSheet = sheet
            c.modal = .answer
        }

        switch scene {
        case .home, .homeEnding, .homeStopped, .homeDone, .homeTomorrow, .homeNoSchedule, .homeTemp, .homeError:
            c.session = nil
            c.isRunning = false
            c.audioRunning = false
            c.isPaused = false
            c.errorText = ""
            c.micDenied = false
            c.settings.url = "https://example.invalid"
            c.settings.pass = "demo"
            let slots: [ScheduleSlot] = [
                ScheduleSlot(weekday: 0, start: "08:00", end: "09:35", title: "大学英语"),
                ScheduleSlot(weekday: 1, start: "10:00", end: "11:35", title: "线性代数"),
                ScheduleSlot(weekday: 2, start: "14:00", end: "15:35", title: "高等数学"),
                ScheduleSlot(weekday: 3, start: "10:00", end: "11:35", title: "线性代数"),
                ScheduleSlot(weekday: 4, start: "08:00", end: "09:35", title: "普通物理学"),
                ScheduleSlot(weekday: 4, start: "14:00", end: "15:35", title: "高等数学"),
                ScheduleSlot(weekday: 4, start: "16:00", end: "17:35", title: "世界通史"),
            ]
            ui.demoSlots = scene == .homeNoSchedule ? [] : slots
            ui.demoEffectiveFrom = Self.makeDate(2026, 9, 1, 0, 0)
            c.historySessions = []
            switch scene {
            case .home:
                demoNow = Self.makeDate(2026, 12, 18, 14, 5)
            case .homeEnding:
                demoNow = Self.makeDate(2026, 12, 18, 15, 34)
                c.session = ClassSession(id: "demo-live", title: "高等数学", startedAt: Self.makeDate(2026, 12, 18, 14, 0), plannedStart: Self.makeDate(2026, 12, 18, 14, 0))
                c.isRunning = true
                c.audioRunning = true
                ui.extendedEnd = Self.makeDate(2026, 12, 18, 15, 34).addingTimeInterval(-5)
            case .homeStopped:
                demoNow = Self.makeDate(2026, 12, 18, 14, 30)
                c.session = ClassSession(id: "demo-stop", title: "高等数学", startedAt: Self.makeDate(2026, 12, 18, 14, 0), plannedStart: Self.makeDate(2026, 12, 18, 14, 0))
                c.isRunning = true
                c.isPaused = true
                c.audioRunning = false
                c.statusText = "收音中断"
            case .homeDone:
                demoNow = Self.makeDate(2026, 12, 19, 10, 0)
            case .homeTomorrow:
                demoNow = Self.makeDate(2026, 12, 17, 18, 20)
            case .homeNoSchedule:
                demoNow = Self.makeDate(2026, 12, 18, 10, 0)
            case .homeTemp:
                demoNow = Self.makeDate(2026, 12, 18, 14, 5)
                ui.homePick = HomePick(id: "temp", at: demoNow)
            case .homeError:
                demoNow = Self.makeDate(2026, 12, 18, 14, 5)
                c.errorText = "启动收音失败：无法激活音频会话"
            default:
                break
            }
            ui.showClass = false
        case .shelf, .semesters, .shelfNew, .search:
            c.session = nil
            c.isRunning = false
            c.audioRunning = false
            c.isPaused = false
            c.errorText = ""
            c.micDenied = false
            c.settings.url = "https://example.invalid"
            c.settings.pass = "demo"
            demoNow = Self.makeDate(2026, 12, 18, 14, 5)
            ui.showClass = false
            if scene == .semesters {
                UserDefaults.standard.set(2024, forKey: "sj.enroll.year")
            } else if scene == .shelfNew {
                UserDefaults.standard.removeObject(forKey: "sj.enroll.year")
            }
            let twoSlots = [
                ScheduleSlot(weekday: 0, start: "08:00", end: "09:35", title: "大学英语"),
                ScheduleSlot(weekday: 4, start: "14:00", end: "15:35", title: "高等数学"),
            ]
            let fullSlots = [
                ScheduleSlot(weekday: 0, start: "08:00", end: "09:35", title: "大学英语"),
                ScheduleSlot(weekday: 1, start: "10:00", end: "11:35", title: "线性代数"),
                ScheduleSlot(weekday: 4, start: "08:00", end: "09:35", title: "普通物理学"),
                ScheduleSlot(weekday: 4, start: "14:00", end: "15:35", title: "高等数学"),
                ScheduleSlot(weekday: 4, start: "16:00", end: "17:35", title: "世界通史"),
            ]
            let demoSessions: [ClassSession] = [
                ClassSession(id: "d-au1", title: "高等数学", startedAt: Self.makeDate(2026, 12, 18, 10, 0), parts: [SessionPart(idx: 0, startedAt: Self.makeDate(2026, 12, 18, 10, 0), endedAt: Self.makeDate(2026, 12, 18, 11, 32), file: "a.m4a", bytes: 100)], outline: SessionOutline(text: "0-40｜极限与连续｜夹逼准则\n40-90｜导数定义｜几何意义", at: Self.makeDate(2026, 12, 18, 11, 32), upto: 2), ended: true),
                ClassSession(id: "d-au2", title: "线性代数", startedAt: Self.makeDate(2026, 12, 17, 10, 0), parts: [SessionPart(idx: 0, startedAt: Self.makeDate(2026, 12, 17, 10, 0), endedAt: Self.makeDate(2026, 12, 17, 11, 30), file: "b.m4a", bytes: 100)], ended: true),
                ClassSession(id: "d-au3", title: "临时 · 12 月 16 日 19:00", startedAt: Self.makeDate(2026, 12, 16, 19, 0), parts: [SessionPart(idx: 0, startedAt: Self.makeDate(2026, 12, 16, 19, 0), endedAt: Self.makeDate(2026, 12, 16, 19, 45), file: "c.m4a", bytes: 100)], ended: true),
                ClassSession(id: "d-sp1", title: "大学英语", startedAt: Self.makeDate(2026, 5, 12, 8, 0), parts: [SessionPart(idx: 0, startedAt: Self.makeDate(2026, 5, 12, 8, 0), endedAt: Self.makeDate(2026, 5, 12, 9, 30), file: "d.m4a", bytes: 100)], ended: true),
                ClassSession(id: "d-25au", title: "世界通史", startedAt: Self.makeDate(2025, 11, 20, 14, 0), parts: [SessionPart(idx: 0, startedAt: Self.makeDate(2025, 11, 20, 14, 0), endedAt: Self.makeDate(2025, 11, 20, 15, 30), file: "e.m4a", bytes: 100)], ended: true),
            ]
            ui.demoSlots = scene == .shelfNew ? twoSlots : fullSlots
            ui.demoEffectiveFrom = Self.makeDate(2026, 9, 1, 0, 0)
            c.historySessions = scene == .shelfNew ? [] : demoSessions
        case .course, .courseHistory, .courseEmpty:
            c.session = nil
            c.isRunning = false
            c.audioRunning = false
            c.isPaused = false
            c.errorText = ""
            c.micDenied = false
            c.settings.url = "https://example.invalid"
            c.settings.pass = "demo"
            demoNow = Self.makeDate(2026, 12, 18, 14, 5)
            ui.showClass = false
            let mathSlots = [
                ScheduleSlot(weekday: 2, start: "14:00", end: "15:35", title: "高等数学"),
                ScheduleSlot(weekday: 4, start: "14:00", end: "15:35", title: "高等数学"),
                ScheduleSlot(weekday: 1, start: "10:00", end: "11:35", title: "线性代数"),
            ]
            ui.demoSlots = mathSlots
            ui.demoEffectiveFrom = Self.makeDate(2026, 9, 1, 0, 0)
            if scene == .course {
                let topicNames = [
                    "极限与夹逼准则", "连续性与间断点", "导数定义与几何意义", "求导法则",
                    "隐函数求导", "高阶导数", "微分中值定理", "洛必达法则",
                    "泰勒公式", "函数单调性与极值", "曲线凹凸与拐点", "综合习题讲解",
                ]
                var list: [ClassSession] = []
                for i in 0..<12 {
                    let dayOffset = i * 3 + (i % 2 == 0 ? 0 : 1)
                    let day = Self.demoCalendar.date(byAdding: .day, value: -dayOffset, to: Self.makeDate(2026, 12, 18, 14, 0))!
                    let end = day.addingTimeInterval(92 * 60)
                    let topic = topicNames[i % topicNames.count]
                    list.append(ClassSession(
                        id: "math-\(i)",
                        title: "高等数学",
                        startedAt: day,
                        parts: [SessionPart(idx: 0, startedAt: day, endedAt: end, file: "p.m4a", bytes: 100)],
                        outline: SessionOutline(text: "0-40｜第 \(12 - i) 讲复习｜核心定理\n40-90｜\(topic)｜典型题拆解", at: end, upto: 2),
                        ended: true,
                        plannedStart: day
                    ))
                }
                c.historySessions = list
                ui.demoUnfinished = ["math-1": false]
            } else if scene == .courseHistory {
                let d1 = Self.makeDate(2025, 11, 20, 14, 0)
                let d2 = Self.makeDate(2025, 11, 27, 14, 0)
                c.historySessions = [
                    ClassSession(id: "his-1", title: "世界通史", startedAt: d1, parts: [SessionPart(idx: 0, startedAt: d1, endedAt: d1.addingTimeInterval(90 * 60), file: "p.m4a", bytes: 100)], ended: true),
                    ClassSession(id: "his-2", title: "世界通史", startedAt: d2, parts: [SessionPart(idx: 0, startedAt: d2, endedAt: d2.addingTimeInterval(85 * 60), file: "p.m4a", bytes: 100)], ended: true),
                ]
            } else {
                c.historySessions = []
            }
        case .lesson, .lessonPlaying, .lessonFixes, .lessonRecording, .lessonTemp:
            c.session = nil
            c.isRunning = false
            c.audioRunning = false
            c.isPaused = false
            c.errorText = ""
            c.micDenied = false
            c.settings.url = "https://example.invalid"
            c.settings.pass = "demo"
            demoNow = Self.makeDate(2026, 12, 18, 14, 5)
            ui.showClass = false
            let mathSlots = [
                ScheduleSlot(weekday: 2, start: "14:00", end: "15:35", title: "高等数学"),
                ScheduleSlot(weekday: 4, start: "14:00", end: "15:35", title: "高等数学"),
                ScheduleSlot(weekday: 1, start: "10:00", end: "11:35", title: "线性代数"),
            ]
            ui.demoSlots = mathSlots
            ui.demoEffectiveFrom = Self.makeDate(2026, 9, 1, 0, 0)
            let d1 = Self.makeDate(2026, 12, 16, 14, 0)
            let d2 = Self.makeDate(2026, 12, 18, 14, 0)
            let fixes = scene == .lessonFixes ? [
                OutlineFix(key: "f1", atMs: Int64((d2.addingTimeInterval(20 * 60).timeIntervalSince1970 * 1000).rounded()), old: "连续函数一定可导", new: "连续不一定可导", sent: false),
                OutlineFix(key: "f2", atMs: Int64((d2.addingTimeInterval(35 * 60).timeIntervalSince1970 * 1000).rounded()), old: "这道题用洛必达法则", new: "", sent: true),
            ] : nil
            let playingFile: String
            let playingBytes: Int
            let markOffset: Int
            let playingDur: TimeInterval
            if scene == .lessonPlaying {
                playingFile = "a.wav"
                playingBytes = Self.writeDemoSilentWav(sessionId: "lesson-demo", fileName: playingFile, seconds: 60)
                markOffset = 35
                playingDur = 60
            } else {
                playingFile = "a.m4a"
                playingBytes = 100
                markOffset = 30 * 60
                playingDur = 92 * 60
            }
            let mainLesson = ClassSession(
                id: "lesson-demo",
                title: "高等数学",
                startedAt: d2,
                parts: [SessionPart(idx: 0, startedAt: d2, endedAt: d2.addingTimeInterval(playingDur), file: playingFile, bytes: playingBytes)],
                marks: [
                    Mark(at: d2.addingTimeInterval(TimeInterval(markOffset)), part: 0, t: markOffset, kind: "answer", question: "夹逼准则成立的前提是什么？", answer: "从某一项起被夹在左右两个同极限数列之间。", name: "张三"),
                ],
                outline: SessionOutline(
                    text: "0-18｜导论与复习｜回顾数列收敛定义\n18-52｜极限与夹逼准则｜构造左右边界；放缩常见技巧\n52-90｜例题精讲｜典型题拆解",
                    at: d2.addingTimeInterval(playingDur),
                    upto: 3,
                    partial: scene == .lessonFixes ? true : nil,
                    fixes: fixes
                ),
                ended: true,
                plannedStart: d2
            )
            let earlier = ClassSession(
                id: "lesson-old",
                title: "高等数学",
                startedAt: d1,
                parts: [SessionPart(idx: 0, startedAt: d1, endedAt: d1.addingTimeInterval(88 * 60), file: "b.m4a", bytes: 100)],
                ended: true,
                plannedStart: d1
            )
            let tempLesson = ClassSession(
                id: "lesson-temp",
                title: "临时 · 12 月 18 日 18:20",
                startedAt: Self.makeDate(2026, 12, 18, 18, 20),
                parts: [SessionPart(idx: 0, startedAt: Self.makeDate(2026, 12, 18, 18, 20), endedAt: Self.makeDate(2026, 12, 18, 19, 10), file: "c.m4a", bytes: 100)],
                ended: true
            )
            c.historySessions = [earlier, mainLesson, tempLesson]
            if scene == .lessonRecording {
                c.session = ClassSession(id: "live-demo", title: "普通物理学", startedAt: demoNow.addingTimeInterval(-15 * 60))
                c.isRunning = true
                c.audioRunning = true
                c.elapsedSeconds = 15 * 60 + 20
            }
        case .schedule, .schedulePast, .scheduleMonth, .scheduleClash, .scheduleNoClass, .scheduleNone, .dashboard, .dashboardNew, .scheduleImport:
            c.session = nil
            c.isRunning = false
            c.audioRunning = false
            c.isPaused = false
            c.errorText = ""
            c.micDenied = false
            c.settings.url = "https://example.invalid"
            c.settings.pass = "demo"
            ui.showClass = false
            let fullSlots = [
                ScheduleSlot(weekday: 0, start: "08:00", end: "09:35", title: "大学英语"),
                ScheduleSlot(weekday: 1, start: "10:00", end: "11:35", title: "线性代数"),
                ScheduleSlot(weekday: 2, start: "14:00", end: "15:35", title: "高等数学"),
                ScheduleSlot(weekday: 3, start: "10:00", end: "11:35", title: "线性代数"),
                ScheduleSlot(weekday: 4, start: "08:00", end: "09:35", title: "普通物理学"),
                ScheduleSlot(weekday: 4, start: "14:00", end: "15:35", title: "高等数学"),
                ScheduleSlot(weekday: 4, start: "16:00", end: "17:35", title: "世界通史"),
            ]
            ui.demoEffectiveFrom = Self.makeDate(2026, 12, 1, 0, 0)
            ui.mainBookTitle = "高等数学"
            switch scene {
            case .schedule, .scheduleMonth, .scheduleImport:
                demoNow = Self.makeDate(2026, 12, 18, 10, 20)
                ui.demoSlots = fullSlots
                let d1 = Self.makeDate(2026, 12, 18, 8, 1)
                c.historySessions = [
                    ClassSession(id: "sc-p1", title: "普通物理学", startedAt: d1, parts: [SessionPart(idx: 0, startedAt: d1, endedAt: Self.makeDate(2026, 12, 18, 9, 33), file: "p.m4a", bytes: 100)], ended: true, plannedStart: Self.makeDate(2026, 12, 18, 8, 0)),
                ]
            case .schedulePast:
                demoNow = Self.makeDate(2026, 12, 11, 19, 0)
                ui.demoSlots = fullSlots
                let m1 = Self.makeDate(2026, 12, 11, 14, 2)
                let t1 = Self.makeDate(2026, 12, 11, 18, 10)
                c.historySessions = [
                    ClassSession(id: "sp-m1", title: "高等数学", startedAt: m1, parts: [SessionPart(idx: 0, startedAt: m1, endedAt: Self.makeDate(2026, 12, 11, 15, 33), file: "a.m4a", bytes: 100)], ended: true, plannedStart: Self.makeDate(2026, 12, 11, 14, 0)),
                    ClassSession(id: "sp-t1", title: "临时 · 12 月 11 日 18:10", startedAt: t1, parts: [SessionPart(idx: 0, startedAt: t1, endedAt: Self.makeDate(2026, 12, 11, 18, 50), file: "b.m4a", bytes: 100)], ended: true),
                ]
            case .scheduleClash:
                demoNow = Self.makeDate(2026, 12, 18, 14, 45)
                ui.demoSlots = [
                    ScheduleSlot(weekday: 4, start: "14:00", end: "15:35", title: "高等数学"),
                    ScheduleSlot(weekday: 4, start: "14:00", end: "15:35", title: "线性代数"),
                ]
                c.session = ClassSession(id: "clash-live", title: "高等数学", startedAt: Self.makeDate(2026, 12, 18, 14, 0), plannedStart: Self.makeDate(2026, 12, 18, 14, 0))
                c.isRunning = true
                c.audioRunning = true
                c.elapsedSeconds = 45 * 60 + 12
                c.historySessions = []
            case .scheduleNoClass:
                demoNow = Self.makeDate(2026, 12, 19, 10, 0)
                ui.demoSlots = fullSlots
                ui.demoDeskHasNew = true
                c.historySessions = []
            case .scheduleNone:
                demoNow = Self.makeDate(2026, 12, 18, 10, 0)
                ui.demoSlots = []
                ui.mainBookTitle = "临时笔记"
                c.historySessions = []
            case .dashboard:
                demoNow = Self.makeDate(2026, 12, 18, 10, 20)
                ui.demoSlots = fullSlots
                let mon = Self.makeDate(2026, 12, 14, 8, 0)
                let wed = Self.makeDate(2026, 12, 16, 14, 0)
                let tmp = Self.makeDate(2026, 12, 17, 19, 0)
                c.historySessions = [
                    ClassSession(id: "db-1", title: "高等数学", startedAt: mon, parts: [SessionPart(idx: 0, startedAt: mon, endedAt: mon.addingTimeInterval(92 * 60), file: "a.m4a", bytes: 100)], ended: true, plannedStart: mon),
                    ClassSession(id: "db-2", title: "高等数学", startedAt: wed, parts: [SessionPart(idx: 0, startedAt: wed, endedAt: wed.addingTimeInterval(90 * 60), file: "b.m4a", bytes: 100)], ended: true, plannedStart: wed),
                    ClassSession(id: "db-3", title: "临时 · 12 月 17 日 19:00", startedAt: tmp, parts: [SessionPart(idx: 0, startedAt: tmp, endedAt: tmp.addingTimeInterval(45 * 60), file: "c.m4a", bytes: 100)], ended: true),
                ]
                ui.demoUnfinished = ["db-2": false]
            case .dashboardNew:
                demoNow = Self.makeDate(2026, 12, 18, 10, 20)
                ui.demoSlots = []
                ui.mainBookTitle = "临时笔记"
                c.historySessions = []
            default:
                break
            }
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
                                       question: "未听到明确提问｜老师刚在讲：夹逼准则与数列极限",
                                       answer: "可能是在问夹逼准则的适用条件。",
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
                more: "使用夹逼准则时，关键是构造出与目标数列同阶且容易求极限的上下界。",
                angles: [
                    DeepAngle(label: "不等式", text: "从某一项 N 起满足 a_n ≤ b_n ≤ c_n。"),
                    DeepAngle(label: "极限", text: "左右两个数列必须收敛到同一个有限值 L。"),
                    DeepAngle(label: "技巧", text: "常见放缩方式是把分子或分母统一换成最大项或最小项。"),
                ]
            ))
            await openAnswer(.init(kind: .answer, status: "参考答案", at: at, isNameCall: true, answer: demoAnswer))
        case .answerFix:
            let at = now.addingTimeInterval(-16)
            c.deepByAt[at] = ClassController.DeepState(status: .done, result: ParsedDeep(
                more: "",
                fix: "连续不一定可导，例如绝对值函数在原点处。",
                quote: "连续函数不一定处处可导",
                save: "更正一下，连续不一定可导。"
            ))
            await openAnswer(.init(kind: .answer, status: "参考答案", at: at, isNameCall: true, answer: ParsedAnswer(
                question: "连续函数一定可导吗？",
                answer: "一定可导，因为图像没有断开。",
                basis: "⚠ 待核对"
            )))
        case .answerNewQ:
            let at = now.addingTimeInterval(-40)
            c.deepByAt[at] = ClassController.DeepState(status: .failed)
            c.demoNewQuestion = "先不谈前提，那放缩时怎么选左右边界？"
            await openAnswer(.init(kind: .answer, status: "参考答案", at: at, isNameCall: true, answer: demoAnswer))
        case .answerCall:
            let at = now.addingTimeInterval(-30)
            c.demoNotice = .call("放缩时怎么选左右边界？")
            await openAnswer(.init(kind: .answer, status: "参考答案", at: at, isNameCall: true, answer: demoAnswer))
        case .answerRetitle, .answerRetitleLate:
            let at = now.addingTimeInterval(-20)
            c.demoNotice = .retitled(since: scene == .answerRetitle ? now.addingTimeInterval(3600) : now.addingTimeInterval(-6))
            await openAnswer(.init(kind: .answer, status: "参考答案", at: at, isNameCall: true, answer: ParsedAnswer(
                question: "连续函数一定可导吗？",
                answer: "不一定可导，比如 |x| 在 x=0 处连续但不可导。",
                basis: "⚠ 待核对"
            )))
        case .answerFixAbove:
            let at = now.addingTimeInterval(-60)
            c.deepByAt[at] = ClassController.DeepState(status: .done, result: ParsedDeep(
                more: "可导一定连续，反过来不成立。",
                fix: "连续不一定可导，例如绝对值函数在原点处。",
                quote: "连续函数不一定处处可导",
                save: "更正一下，连续不一定可导。"
            ))
            c.demoFixAbove = true
            await openAnswer(.init(kind: .answer, status: "参考答案", at: at, isNameCall: true, answer: ParsedAnswer(
                question: "连续函数一定可导吗？",
                answer: "一定可导，因为图像没有断开。",
                basis: "⚠ 待核对"
            )))
        }

        // 演示模式也预分配当前学期书色，避免哈希撞色
        var prepareTitles = (ui.demoSlots ?? []).map(\.title)
        prepareTitles.append(contentsOf: c.historySessions.map(\.title))
        CourseArtStore.shared.prepare(schedule: prepareTitles)
    }
}
