import SwiftUI
import UserNotifications

extension Notification.Name {
    static let sjOpenRollcall = Notification.Name("sj.openRollcall")
    /// 开课 / 继续上课前在主线程同步发出：所有旧课回放立即暂停，再启动收音。
    static let sjStopPlayback = Notification.Name("sj.stopPlayback")
    /// 点了「到下课时间了」通知：展开上课页
    static let sjOpenClass = Notification.Name("sj.openClass")
}

@main
struct ShengjiVerifyApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            // CI 截图用的演示模式（启动参数 -SJDemoScene）；正常启动走 ContentView
            if let scene = DemoScene.fromLaunch {
                DemoRootView(scene: scene)
            } else {
                ContentView()
            }
        }
    }
}

/// App 在前台时也把通知弹出来；点击点名通知时发 App 内广播打开答案卡。
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let kind = response.notification.request.content.userInfo["kind"] as? String
        if kind == "rollcall" {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .sjOpenRollcall, object: nil)
            }
        } else if kind == "class_end" {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .sjOpenClass, object: nil)
            }
        }
        completionHandler()
    }
}
