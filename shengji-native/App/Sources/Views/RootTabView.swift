import SJCore
import SwiftUI
import UIKit

// 导航骨架：3 个标签（课堂 / 记录 / 资料）+ 独立的搜索。
// 上课页全屏盖住标签栏，左上角 ⌄ 收起；收起后是标签栏上方的上课附属条。
// 答案、相机、设置都从这里弹出：上课页展开时挂在上课页上，收起时挂在标签页上，互不抢占。
// 完整保留 12-16 底层接口：拍照透传 cameraContext、课中防熄屏 isIdleTimerDisabled。

enum RootTab: Hashable {
    case classroom
    case records
    case materials
    case search
}

struct RootTabView: View {
    @ObservedObject var controller: ClassController
    let now: Date

    @StateObject private var ui: ClassUI

    /// ui 只给演示模式传入；正常启动自己建一个
    init(controller: ClassController, now: Date, ui: ClassUI? = nil) {
        self.controller = controller
        self.now = now
        _ui = StateObject(wrappedValue: ui ?? ClassUI())
    }
    @Environment(\.scenePhase) private var scenePhase
    @State private var selection: RootTab = .classroom
    /// 上课页 30 秒没操作就调暗屏幕（省电），一碰就恢复
    @StateObject private var dimmer = ScreenDimmer()

    /// 录音期间整个 App 用深色（设置里可以关）
    private var scheme: ColorScheme? {
        controller.isInClass && ui.darkWhileRecording ? .dark : nil
    }

    var body: some View {
        TabView(selection: $selection) {
            Tab("课堂", systemImage: "graduationcap", value: RootTab.classroom) {
                NavigationStack {
                    PreClassView(controller: controller, ui: ui, now: now)
                }
            }
            Tab("记录", systemImage: "list.bullet.rectangle", value: RootTab.records) {
                RecordsView(controller: controller, ui: ui)
            }
            Tab("资料", systemImage: "doc.text", value: RootTab.materials) {
                MaterialsView(controller: controller, ui: ui)
            }
            Tab(value: RootTab.search, role: .search) {
                SearchView(controller: controller, ui: ui)
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory(isEnabled: controller.isInClass && !ui.showClass) {
            ClassAccessory(controller: controller, ui: ui)
        }
        .modifier(ClassModals(controller: controller, ui: ui, active: !ui.showClass))
        .fullScreenCover(isPresented: $ui.showClass) {
            InClassView(controller: controller, ui: ui)
                .modifier(ClassModals(controller: controller, ui: ui, active: true))
                .preferredColorScheme(scheme)
        }
        .preferredColorScheme(scheme)
        .overlay(alignment: .top) { toast }
        .background { TouchWakeView { dimmer.wake() } }
        // 到下课时间：前台倒数 60 秒后停止并保存；后台只发通知不停录
        .task(id: controller.isInClass) {
            while controller.isInClass, !Task.isCancelled {
                endTick()
                // 答案页、相机、设置开着时要看屏幕，不调暗
                dimmer.tick(enabled: ui.showClass && controller.isInClass && ui.appActive && controller.modal == nil)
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
        .onChange(of: ui.showClass) { _, shown in if !shown { dimmer.restore() } }
        // 相机开关、按快门、照片存好：立即检查一次，不等下一秒
        .onChange(of: controller.modal) { _, _ in endTick() }
        .onChange(of: ui.photoBusySince) { _, _ in endTick() }
        .onChange(of: controller.isInClass) { _, inClass in
            // 下课时答案页还开着：上课页先留着，免得答案页跟着被关掉
            if !inClass { ui.reset(keepClassView: controller.modal == .answer) }
        }
        // 被点名的答案出来了（含没拿到答案）：正在看就算看过；相机或设置开着时先记下，关掉后再弹出。
        // 看旧课问答后换回的本节答案按出题时间认，看过的不再算新答案
        .onChange(of: controller.activeSheet) { _, sheet in
            guard let sheet, sheet.isNameCall, !sheet.isHistory, !sheet.isStreaming,
                  sheet.at != ui.seenAnswerAt else { return }
            if controller.modal == .answer && scenePhase == .active {
                markRollcallAnswerSeen(sheet)
            } else {
                ui.unseenRollcall = sheet
            }
        }
        .onChange(of: controller.modal) { old, new in
            if new != nil { dimmer.wake() }
            // 下课后留着的答案页关掉了：收起上课页
            if new == nil, !controller.isInClass, ui.showClass { ui.showClass = false }
            if new == .answer, let sheet = controller.activeSheet, sheet.isNameCall, !sheet.isHistory {
                markRollcallAnswerSeen(sheet)
            }
            // 下课倒计时已开始或推迟已用完就不再自动弹出，免得挡住倒计时横幅
            if new == nil, old == .camera || old == .settings, ui.answerUnseen,
               ui.endDeadline == nil, !ui.holdExpired {
                ui.openRollcallAnswer(controller)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .sjOpenClass)) { _ in
            if controller.isInClass { ui.showClass = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: .sjOpenRollcall)) { _ in
            if controller.isInClass { ui.showClass = true }
            controller.presentPendingAnswer(reason: .notificationTap)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            ui.appActive = phase == .active
            if phase != .active { dimmer.restore() }
            if phase == .active {
                controller.presentPendingAnswer(reason: .foreground)
            }
        }
        .onChange(of: controller.canAskNow && scenePhase == .active, initial: true) { _, live in
            UIApplication.shared.isIdleTimerDisabled = live
        }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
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
            get: { active ? controller.modal : nil },
            set: { if active { controller.modal = $0 } }
        )
    }

    func body(content: Content) -> some View {
        content.sheet(item: modal) { modal in
            switch modal {
            case .answer:
                AnswerSheet(controller: controller, ui: ui)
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
