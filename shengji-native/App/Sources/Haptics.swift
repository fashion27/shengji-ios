import UIKit

/// 前台触感反馈：仅 App 处于前台活跃态时触发，后台与锁屏交给系统通知。
enum Haptics {
    @MainActor
    static func warning() {
        guard UIApplication.shared.applicationState == .active else { return }
        let gen = UINotificationFeedbackGenerator()
        gen.prepare()
        gen.notificationOccurred(.warning)
    }

    @MainActor
    static func light() {
        guard UIApplication.shared.applicationState == .active else { return }
        let gen = UIImpactFeedbackGenerator(style: .light)
        gen.prepare()
        gen.impactOccurred()
    }
}
