import Foundation
import UserNotifications

/// 本地通知工具：保留 Day 1 的「5 秒后测通知」，支持按固定 identifier 覆盖更新（锁屏点名保底 + 保命句）。
enum TestNotifier {
    static func requestAuthorization() async -> Bool {
        let center = UNUserNotificationCenter.current()
        do {
            return try await center.requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            return false
        }
    }

    /// 「5 秒后发测试通知」：点完立刻锁屏，看手表有没有震、有没有显示
    static func schedule(after seconds: TimeInterval = 5) async -> String {
        let center = UNUserNotificationCenter.current()
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            if !granted { return "没有通知权限：到 设置 › 通知 › 声记·课堂 里打开" }
        } catch {
            return "请求通知权限失败：\(error.localizedDescription)"
        }
        let content = UNMutableNotificationContent()
        content.title = "声记·课堂"
        content.body = "测试通知：如果手表震了，说明能转过去"
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        let req = UNNotificationRequest(
            identifier: "test-\(UUID().uuidString)",
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
        )
        do {
            try await center.add(req)
        } catch {
            return "发通知失败：\(error.localizedDescription)"
        }
        let settings = await center.notificationSettings()
        let ts = settings.timeSensitiveSetting == .enabled ? "时效性通知：可用" : "时效性通知：不可用（会按普通通知发）"
        return "已安排，\(Int(seconds)) 秒后到。现在锁屏。\(ts)"
    }

    /// 立即发一条本地通知（随机 ID，用于致命停机、后台收音恢复失败）。
    static func notifyNow(idPrefix: String, title: String, body: String, userInfo: [AnyHashable: Any] = [:]) {
        notify(identifier: "\(idPrefix)-\(UUID().uuidString)", title: title, body: body, userInfo: userInfo)
    }

    /// 只撤销当前被取消的点名通知，保留其他通知。
    static func withdraw(identifier: String) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
    }

    /// 按固定 identifier 立即发送或覆盖同一条通知（用于锁屏 1.2s 保底后被保命句替换）。
    static func notify(identifier: String, title: String, body: String, userInfo: [AnyHashable: Any] = [:]) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        content.userInfo = userInfo
        let req = UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }
}
