import SJCore
import SwiftUI
import UIKit

// 导航骨架：3 个标签（课堂 / 记录 / 资料）+ 独立的搜索。
// 上课页全屏盖住标签栏，左上角 ⌄ 收起；收起后是标签栏上方的上课附属条。
// 答案、相机、设置都从这里弹出：上课页展开时挂在上课页上，收起时挂在标签页上，互不抢占。
// 完整保留 12-16 底层接口：拍照透传 cameraContext、课中防熄屏 isIdleTimerDisabled。

enum RootTab: Hashable {
    case classroom
    case schedule
    case courses
    case materials
}

struct RootTabView: View {
    @ObservedObject var controller: ClassController
    let now: Date
    let initialTab: RootTab
    let initialShelfPath: [ShelfRoute]
    let initialZoomCourse: CourseRef?
    let demoOpenFileMenu: Bool
    let initialSchedulePath: [ScheduleRoute]
    let initialScheduleMonth: Bool
    let demoImportCourses: [IcsCourse]?

    @StateObject private var ui: ClassUI

    /// ui 只给演示模式传入；正常启动自己建一个
    init(
        controller: ClassController,
        now: Date,
        ui: ClassUI? = nil,
        initialTab: RootTab = .classroom,
        initialShelfPath: [ShelfRoute] = [],
        initialZoomCourse: CourseRef? = nil,
        demoOpenFileMenu: Bool = false,
        initialSchedulePath: [ScheduleRoute] = [],
        initialScheduleMonth: Bool = false,
        demoImportCourses: [IcsCourse]? = nil
    ) {
        self.controller = controller
        self.now = now
        self.initialTab = initialTab
        self.initialShelfPath = initialShelfPath
        self.initialZoomCourse = initialZoomCourse
        self.demoOpenFileMenu = demoOpenFileMenu
        self.initialSchedulePath = initialSchedulePath
        self.initialScheduleMonth = initialScheduleMonth
        self.demoImportCourses = demoImportCourses
        _ui = StateObject(wrappedValue: ui ?? ClassUI())
        _selection = State(initialValue: initialTab)
        _shelfPath = State(initialValue: initialShelfPath)
        _schedulePath = State(initialValue: initialSchedulePath)
    }
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selection: RootTab
    @State private var shelfPath: [ShelfRoute]
    @State private var schedulePath: [ScheduleRoute]
    @State private var didAttach = false
    @State private var homeReselectToken = 0
    @StateObject private var homeZoom = CourseZoom()
    @StateObject private var scheduleZoom = CourseZoom()
    @StateObject private var shelfZoom = CourseZoom()
    @StateObject private var importState = ScheduleImportState()
    @State private var homeBookFrames: [String: CGRect] = [:]
    @State private var homeZoomBookID: String? = nil
    @State private var shelfFrontFrames: [String: CGRect] = [:]
    @State private var shelfRowFrames: [String: CGRect] = [:]
    @State private var dashboardRowFrames: [String: CGRect] = [:]
    @State private var answerOpenTask: Task<Void, Never>? = nil
    /// 上课页 30 秒没操作就调暗屏幕（省电），一碰就恢复
    @StateObject private var dimmer = ScreenDimmer()

    private var tabSelection: Binding<RootTab> {
        Binding(
            get: { selection },
            set: { next in
                if next == .classroom && selection == .classroom {
                    if homeZoom.isVisible {
                        homeZoom.close(reduceMotion: reduceMotion)
                    } else {
                        homeReselectToken += 1
                    }
                }
                selection = next
            }
        )
    }

    private func closeAllZoomsImmediately() {
        homeZoom.forceCloseImmediately()
        scheduleZoom.forceCloseImmediately()
        shelfZoom.forceCloseImmediately()
    }

    private func currentSemester() -> Semester {
        buildShelf(
            slots: ui.effectiveSlots(controller),
            effectiveFrom: ui.effectiveScheduleStart(controller),
            sessions: controller.historySessions,
            now: now,
            isTemp: isTempLessonTitle
        ).current
    }

    var body: some View {
        tabsWithEvents
            .onReceive(NotificationCenter.default.publisher(for: .sjOpenClass)) { _ in
                closeAllZoomsImmediately()
                ui.closeSheetsToken += 1
                if controller.isInClass {
                    selection = .classroom
                    ui.showClass = true
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .sjOpenRollcall)) { _ in
                closeAllZoomsImmediately()
                ui.closeSheetsToken += 1
                if controller.isInClass {
                    selection = .classroom
                    ui.showClass = true
                }
                controller.presentPendingAnswer(reason: .notificationTap)
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                ui.appActive = phase == .active
                if phase != .active {
                    dimmer.restore()
                    cancelAnswerOpenFallback()
                }
                if phase == .active {
                    checkRollcallAnswerSeen()
                    controller.presentPendingAnswer(reason: .foreground)
                    if controller.modal == .answer, ui.answerGate == .open, !ui.answerVisible {
                        scheduleAnswerOpenFallback()
                    }
                }
            }
            .onChange(of: controller.canAskNow && scenePhase == .active, initial: true) { _, live in
                UIApplication.shared.isIdleTimerDisabled = live
            }
            .onAppear {
                handleAppear()
            }
            .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    private func prepareCurrentTermColors() {
        let built = buildShelf(
            slots: ui.effectiveSlots(controller),
            effectiveFrom: ui.effectiveScheduleStart(controller),
            sessions: controller.historySessions,
            now: now,
            isTemp: isTempLessonTitle
        )
        var titles = ui.effectiveSlots(controller).map(\.title)
        if let cur = built.terms.first(where: { $0.semester == built.current }) {
            titles.append(contentsOf: cur.courses.map(\.title))
        }
        CourseArtStore.shared.prepare(schedule: titles)
    }

    private func handleAppear() {
        if !didAttach {
            didAttach = true
            ui.attach(controller)
        }
        prepareCurrentTermColors()
        if let initialZoomCourse, shelfZoom.phase == .idle {
            shelfZoom.target = initialZoomCourse
            shelfZoom.progress = 1
            shelfZoom.phase = .open
        }
        if let demoImportCourses, importState.confirmCourses == nil {
            importState.confirmCourses = demoImportCourses
        }
    }

    private var tabs: some View {
        TabView(selection: tabSelection) {
            Tab("课堂", systemImage: "graduationcap", value: RootTab.classroom) {
                classroomTab
            }
            Tab("课表", systemImage: "calendar", value: RootTab.schedule) {
                scheduleTab
            }
            Tab("课程", systemImage: "books.vertical", value: RootTab.courses) {
                coursesTab
            }
            Tab("资料", systemImage: "doc.text", value: RootTab.materials) {
                MaterialsView(controller: controller, ui: ui)
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory(isEnabled: controller.isInClass && !(ui.showClass && selection == .classroom) && ui.visibleLessonDetails.isEmpty) {
            ClassAccessory(controller: controller, ui: ui)
        }
        .modifier(ClassModals(controller: controller, ui: ui, active: true))
        .scheduleImportHost(controller: controller, ui: ui, state: importState) {
            scheduleZoom.forceCloseImmediately()
            if !ui.showClass {
                selection = .schedule
            }
        }
        .overlay(alignment: .top) { toast }
        .background { TouchWakeView { dimmer.wake() } }
    }

    private var tabsWithEvents: some View {
        tabs
            // 到下课时间：前台倒数 60 秒后停止并保存；后台只发通知不停录
            .task(id: controller.isInClass) {
                while controller.isInClass, !Task.isCancelled {
                    endTick()
                    // 答案页、相机、设置开着时要看屏幕，不调暗
                    dimmer.tick(enabled: ui.showClass && selection == .classroom && controller.isInClass && ui.appActive && controller.modal == nil)
                    try? await Task.sleep(for: .seconds(1))
                }
                dimmer.restore()
            }
            // 点名、下课倒计时、弹出答案：立刻恢复亮度
            .onChange(of: controller.nameHits) { _, _ in dimmer.wake() }
            // 空键点名等新题超时作废：撤掉对应的点名提醒
            .onChange(of: controller.expiredCalls) { _, _ in ui.acknowledgeRollcall(controller, upTo: controller.expiredCallHit) }
            .onChange(of: ui.unseenRollcall?.at, initial: true) { _, at in controller.unseenAnswerAt = at }
            .onChange(of: ui.endDeadline) { _, deadline in if deadline != nil { dimmer.wake() } }
            .onChange(of: ui.showClass) { _, shown in
                if shown {
                    closeAllZoomsImmediately()
                    selection = .classroom
                } else {
                    dimmer.restore()
                }
            }
            // 相机开关、按快门、照片存好：立即检查一次，不等下一秒
            .onChange(of: controller.modal) { _, _ in endTick() }
            .onChange(of: ui.photoBusySince) { _, _ in endTick() }
            .onChange(of: controller.isInClass) { oldInClass, inClass in
                if !oldInClass && inClass {
                    closeAllZoomsImmediately()
                }
                // 下课时答案页还开着、或者没存上：上课页先留着，免得答案页或保存失败的提示跟着被关掉
                if !inClass {
                    let endFailure = controller.endFailure
                    ui.reset(keepClassView: controller.modal == .answer || endFailure != nil)
                    if endFailure == .audio {
                        ui.showClass = true
                    }
                }
            }
            .onChange(of: ui.answerVisible) { _, visible in
                if visible {
                    cancelAnswerOpenFallback()
                    checkRollcallAnswerSeen(ignoreSeenAnswerAt: true)
                }
            }
            // 被点名的答案出来了（含没拿到答案）：正在看就算看过；相机或设置开着时先记下，关掉后再弹出。
            // 看旧课问答后换回的本节答案按出题时间认，看过的不再算新答案
            .onChange(of: controller.activeSheet) { _, sheet in
                guard let sheet, sheet.isNameCall, !sheet.isHistory, !sheet.isStreaming,
                      sheet.at != ui.seenAnswerAt else { return }
                if ui.answerVisible && scenePhase == .active && controller.modal == .answer {
                    markRollcallAnswerSeen(sheet)
                } else {
                    ui.unseenRollcall = sheet
                }
            }
            .onChange(of: controller.modal) { old, new in
                if new != nil { dimmer.wake() }
                // 下课后留着的答案页关掉了：收起上课页
                if new == nil, !controller.isInClass, controller.endFailure != .audio, ui.showClass { ui.showClass = false }
                if new == .answer {
                    if ui.extraSheets.isEmpty {
                        ui.answerGate = .open
                        scheduleAnswerOpenFallback()
                    } else {
                        cancelAnswerOpenFallback()
                        ui.answerGate = .waiting
                        ui.closeSheetsToken += 1
                        Task { @MainActor in
                            let deadline = Date().addingTimeInterval(0.6)
                            while !ui.extraSheets.isEmpty, Date() < deadline {
                                if controller.modal != .answer || ui.answerGate != .waiting { return }
                                try? await Task.sleep(for: .milliseconds(50))
                            }
                            if controller.modal != .answer || ui.answerGate != .waiting { return }
                            try? await Task.sleep(for: .milliseconds(400))
                            guard controller.modal == .answer, ui.answerGate == .waiting else { return }
                            ui.answerGate = .open
                            scheduleAnswerOpenFallback()
                        }
                    }
                } else {
                    cancelAnswerOpenFallback()
                    ui.answerGate = .idle
                }
                // 下课倒计时已开始或推迟已用完就不再自动弹出，免得挡住倒计时横幅
                if new == nil, old == .camera || old == .settings, ui.answerUnseen,
                   ui.endDeadline == nil, !ui.holdExpired {
                    ui.openRollcallAnswer(controller)
                }
            }
    }

    private var classroomTab: some View {
        ZStack {
            NavigationStack {
                PreClassView(
                    controller: controller,
                    ui: ui,
                    now: now,
                    reselectToken: homeReselectToken,
                    onOpenCourse: { book in
                        let sem = currentSemester()
                        let isTemp = book.kind == .temp
                        let ref = CourseRef(
                            key: isTemp ? "temp" : courseKey(book.title),
                            title: isTemp ? "临时笔记" : book.title,
                            semester: sem,
                            isTemp: isTemp
                        )
                        homeZoomBookID = book.id
                        homeZoom.open(ref, from: homeBookFrames[book.id], fromShelfFront: false, fromHome: true, reduceMotion: reduceMotion)
                    },
                    onImportSchedule: { importState.openPicker() },
                    hiddenBookID: homeZoom.isVisible ? homeZoomBookID : nil,
                    onBookFrame: { book, rect in
                        homeBookFrames[book.id] = rect
                    }
                )
            }
            CourseZoomOverlay(controller: controller, ui: ui, zoom: homeZoom, now: now)
        }
        .coordinateSpace(name: "CourseZoomSpace")
    }

    private var scheduleTab: some View {
        ZStack {
            ScheduleView(
                controller: controller,
                ui: ui,
                now: now,
                onImportSchedule: { importState.openPicker() },
                onOpenCourse: { ref in
                    scheduleZoom.open(ref, from: dashboardRowFrames[ref.key], fromShelfFront: false, fromHome: false, reduceMotion: reduceMotion)
                },
                onSelectTodayUpcoming: { pick in
                    homeZoom.forceCloseImmediately()
                    ui.homePick = pick
                    selection = .classroom
                },
                externalPath: $schedulePath,
                initialMonthExpanded: initialScheduleMonth,
                onDashboardRowFrame: { key, rect in
                    dashboardRowFrames[key] = rect
                },
                onDashboardRowDisappear: { key in
                    dashboardRowFrames.removeValue(forKey: key)
                }
            )
            CourseZoomOverlay(controller: controller, ui: ui, zoom: scheduleZoom, now: now)
        }
        .coordinateSpace(name: "CourseZoomSpace")
    }

    private var coursesTab: some View {
        ZStack {
            CoursesView(
                controller: controller,
                ui: ui,
                now: now,
                onOpenCourse: { course, sem, fromFront in
                    let ref = CourseRef(key: course.key, title: course.title, semester: sem, isTemp: false)
                    let src = fromFront ? shelfFrontFrames[course.key] : shelfRowFrames[course.key]
                    shelfZoom.open(ref, from: src, fromShelfFront: fromFront && src != nil, fromHome: false, reduceMotion: reduceMotion)
                },
                onOpenTemp: { sem in
                    let ref = CourseRef(key: "temp", title: "临时笔记", semester: sem, isTemp: true)
                    shelfZoom.open(ref, from: shelfRowFrames["temp"], fromShelfFront: false, fromHome: false, reduceMotion: reduceMotion)
                },
                onImportSchedule: { importState.openPicker() },
                hiddenCourseKey: shelfZoom.hiddenCourseKey,
                zoomDimProgress: shelfZoom.fromShelfFront ? shelfZoom.progress : 0,
                onFrontFrame: { course, rect in
                    shelfFrontFrames[course.key] = rect
                },
                onRowFrame: { key, rect in
                    shelfRowFrames[key] = rect
                },
                onRowDisappear: { key in
                    shelfRowFrames.removeValue(forKey: key)
                },
                externalPath: $shelfPath,
                demoOpenFileMenu: demoOpenFileMenu
            )
            CourseZoomOverlay(controller: controller, ui: ui, zoom: shelfZoom, now: now)
        }
        .coordinateSpace(name: "CourseZoomSpace")
    }

    /// 下课倒计时检查：每秒一次，相机开关、按快门、照片存好时也立即调用
    private func endTick() {
        guard controller.isInClass else { return }
        ui.tick(
            controller,
            active: ui.appActive,
            covered: controller.modal == .answer || controller.modal == .settings,
            cameraOpen: controller.modal == .camera,
            rollcallPending: ui.hasPendingRollcall(controller)
        )
    }

    /// 满足全部条件时才记本节点名答案已看过（A03；打开答案页本身就算确认，回到前台保留 seenAnswerAt 过滤）
    private func checkRollcallAnswerSeen(ignoreSeenAnswerAt: Bool = false) {
        guard ui.answerVisible, scenePhase == .active, controller.modal == .answer,
              let sheet = controller.activeSheet,
              sheet.isNameCall, !sheet.isHistory,
              ignoreSeenAnswerAt || sheet.at != ui.seenAnswerAt else { return }
        markRollcallAnswerSeen(sheet)
    }

    private func cancelAnswerOpenFallback() {
        answerOpenTask?.cancel()
        answerOpenTask = nil
    }

    /// .open 后 3 秒仍一直处于前台、modal == .answer 且答案页没显示出来：撤回弹窗请求、保留未读提醒
    private func scheduleAnswerOpenFallback() {
        cancelAnswerOpenFallback()
        guard ui.appActive, controller.modal == .answer, ui.answerGate == .open, !ui.answerVisible else { return }
        answerOpenTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled,
                  ui.appActive,
                  controller.modal == .answer,
                  ui.answerGate == .open,
                  !ui.answerVisible else { return }
            if let sheet = controller.activeSheet, sheet.isNameCall, !sheet.isHistory, sheet.at != ui.seenAnswerAt {
                ui.unseenRollcall = sheet
            }
            controller.modal = nil
        }
    }

    /// 打开过本节点名的答案：答案算看过，点名提醒一并确认
    private func markRollcallAnswerSeen(_ sheet: ClassController.ActiveSheet) {
        ui.unseenRollcall = nil
        if !sheet.isStreaming { ui.seenAnswerAt = sheet.at }
        ui.acknowledgeRollcall(controller)
    }

    @ViewBuilder
    private var toast: some View {
        if !controller.toastMessage.isEmpty {
            Text(controller.toastMessage)
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .glassEffect(.regular, in: .capsule)
                .padding(.top, 8)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }
}

/// 答案、相机、设置三个弹层。active 为 false 时不弹，避免上课页和标签页同时挂同一个 sheet。
struct ClassModals: ViewModifier {
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI
    let active: Bool

    private var modal: Binding<ClassController.Modal?> {
        Binding(
            get: {
                guard active, let m = controller.modal else { return nil }
                if m == .answer {
                    if ui.answerGate == .open || (ui.answerGate == .idle && ui.extraSheets.isEmpty) {
                        return .answer
                    }
                    return nil
                }
                return m
            },
            set: { if active { controller.modal = $0 } }
        )
    }

    func body(content: Content) -> some View {
        content.sheet(item: modal) { modal in
            switch modal {
            case .answer:
                AnswerSheet(controller: controller, ui: ui)
                    .onAppear { ui.answerVisible = true }
                    .onDisappear { ui.answerVisible = false }
            case .settings:
                SettingsView(controller: controller, ui: ui)
            case .camera:
                let capture = controller.cameraContext
                CameraSheetView(controller: controller, ui: ui) { jpeg, lensName, focusTimedOut in
                    Task {
                        // 照片存进本节就解除保护；之后写系统相册不再挡着下课
                        await controller.savePhoto(
                            jpeg,
                            lensName: lensName,
                            focusTimedOut: focusTimedOut,
                            capture: capture,
                            onStored: { ui.endPhoto() }
                        )
                    }
                }
            }
        }
    }
}
