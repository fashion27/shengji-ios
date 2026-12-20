import Foundation
import Network

/// 设备网络是否可达。和字幕连接的生命周期分开：暂停、下课关掉字幕连接后，仍然知道最后一次可靠的断网判断，
/// 课末补记每批新发前都再查一次（五审 S04）。还没收到第一次回调时按“未知、不算断网”处理
final class NetReach: @unchecked Sendable {
    static let shared = NetReach()

    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var known = false
    private var down = false

    var offline: Bool {
        lock.lock()
        defer { lock.unlock() }
        return known && down
    }

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.lock.lock()
            self.known = true
            self.down = path.status != .satisfied
            self.lock.unlock()
        }
        monitor.start(queue: DispatchQueue(label: "shengji.netreach", qos: .utility))
    }
}
