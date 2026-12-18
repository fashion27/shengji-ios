import Foundation
import Network
import SJCore

/// 直连现有中转 /live 的 WebSocket 客户端：
/// - 12 秒等 ok 超时；收到首拍 hb 后启 25 秒判死看门狗；
/// - 10 分钟无感换链（新链 ok 后 2 秒再关旧链，旧链退场不触发重连）；
/// - 致命错误立即停止并回调 onDrop(gen, fatalReason)；非致命错误按 Backoff 持续重连；
/// - NWPathMonitor 忽略首拍回调，网络恢复或换网时清零退避立即重连。
final class LiveClient {
    enum LinkState: Equatable {
        case connecting
        case live
        case reconnecting
        case offline
        case stopped
    }

    var onMessage: ((Int, LiveMessage) -> Void)?
    var onDrop: ((Int, String?) -> Void)?
    var onStateChange: ((String) -> Void)?
    var onLinkState: ((LinkState) -> Void)?
    var onEvent: ((String) -> Void)?
    var onNetChange: ((String) -> Void)?

    private final class Connection {
        let gen: Int
        let task: URLSessionWebSocketTask
        var isReady = false
        var isDead = false
        var isRetiring = false
        var sawHeartbeat = false
        var lastRecvAt = Date()
        var byeReason: String?
        var okTimeoutWork: DispatchWorkItem?

        init(gen: Int, task: URLSessionWebSocketTask) {
            self.gen = gen
            self.task = task
        }
    }

    private static let okWaitSeconds: TimeInterval = 12
    private static let hbDeadSeconds: TimeInterval = 25
    private static let rotateIntervalSeconds: TimeInterval = 600
    private static let retireOverlapSeconds: TimeInterval = 2
    private static let watchdogIntervalSeconds: TimeInterval = 5

    private let wsURL: URL
    private let hello: LiveHello

    private let queue = DispatchQueue(label: "shengji.verify.live")
    private var urlSession: URLSession?
    private var monitor: NWPathMonitor?

    private var isClosedByUser = true
    private var nextGen = 0
    private var activeConn: Connection?
    private var pendingConn: Connection?
    private var retiringConns: [Connection] = []
    private var backoff = Backoff()
    private var fatalReason: String?
    private var didEmitFatal = false

    private var retryWork: DispatchWorkItem?
    private var watchdogTimer: DispatchSourceTimer?
    private var rotateTimer: DispatchSourceTimer?

    private var hasInitialPath = false
    private var lastPathSig = ""
    private var currentNet = "unknown"
    private var isPathOffline = false
    private var lastEmittedLinkState: LinkState?

    init(url: URL, pass: String, subject: String) {
        self.wsURL = url
        self.hello = LiveHello(pass: pass, names: [], subject: subject)
    }

    func open() {
        queue.async { [weak self] in
            guard let self else { return }
            self.isClosedByUser = false
            self.fatalReason = nil
            self.didEmitFatal = false
            self.isPathOffline = false
            self.lastEmittedLinkState = nil
            self.backoff.reset()

            let cfg = URLSessionConfiguration.ephemeral
            cfg.waitsForConnectivity = false
            self.urlSession?.invalidateAndCancel()
            self.urlSession = URLSession(configuration: cfg)

            self.startTimersLocked()
            self.startPathMonitorLocked()
            self.onStateChange?("连接中")
            self.emitLinkStateLocked(.connecting)
            self.connectOneLocked()
        }
    }

    /// 没连上时直接丢帧，不触发 onSent（调用方不增加 framesSent）。
    func send(_ frame: Data, onSent: (() -> Void)? = nil) {
        queue.async { [weak self] in
            guard let self,
                  !self.isClosedByUser,
                  let conn = self.activeConn,
                  conn.isReady,
                  !conn.isDead
            else { return }

            onSent?()
            conn.task.send(.data(frame)) { _ in }
        }
    }

    func close() {
        queue.async { [weak self] in
            guard let self else { return }
            self.isClosedByUser = true
            self.cleanupAllLocked()
            self.onStateChange?("已停止")
            self.emitLinkStateLocked(.stopped)
        }
    }

    // MARK: - 内部建连与接收循环

    private func connectOneLocked() {
        guard !isClosedByUser, fatalReason == nil else { return }
        retryWork?.cancel()
        retryWork = nil
        if let pending = pendingConn, !pending.isDead {
            return
        }
        guard let session = urlSession else { return }

        nextGen += 1
        let gen = nextGen
        let task = session.webSocketTask(with: wsURL)
        let conn = Connection(gen: gen, task: task)
        pendingConn = conn

        let timeoutWork = DispatchWorkItem { [weak self, weak conn] in
            guard let self, let conn, !conn.isReady, !conn.isDead else { return }
            self.failLocked(conn, reason: "等待握手超时")
        }
        conn.okTimeoutWork = timeoutWork
        queue.asyncAfter(deadline: .now() + Self.okWaitSeconds, execute: timeoutWork)

        task.resume()

        do {
            let helloText = try hello.encodedText()
            task.send(.string(helloText)) { [weak self, weak conn] error in
                guard let self, let conn, error != nil else { return }
                self.queue.async {
                    self.failLocked(conn, reason: "发送首包失败")
                }
            }
        } catch {
            failLocked(conn, reason: "首包编码失败")
            return
        }

        receiveNext(conn)
    }

    private func receiveNext(_ conn: Connection) {
        conn.task.receive { [weak self, weak conn] result in
            guard let self, let conn else { return }
            self.queue.async {
                guard !conn.isDead, !self.isClosedByUser else { return }
                switch result {
                case .success(let message):
                    conn.lastRecvAt = Date()
                    if case .string(let text) = message {
                        self.handleTextLocked(text, on: conn)
                    }
                    if !conn.isDead && !self.isClosedByUser {
                        self.receiveNext(conn)
                    }
                case .failure:
                    let reason = conn.byeReason ?? "连接断开"
                    self.failLocked(conn, reason: reason)
                }
            }
        }
    }

    private func handleTextLocked(_ text: String, on conn: Connection) {
        let msg = LiveMessage.parse(text)
        switch msg {
        case .ok:
            conn.okTimeoutWork?.cancel()
            conn.okTimeoutWork = nil
            conn.isReady = true
            backoff.reset()

            let previous = activeConn
            activeConn = conn
            if pendingConn === conn {
                pendingConn = nil
            }

            if let old = previous, old !== conn {
                old.isRetiring = true
                retiringConns.append(old)
                onEvent?("换链完成")
                queue.asyncAfter(deadline: .now() + Self.retireOverlapSeconds) { [weak self, weak old] in
                    guard let self, let old else { return }
                    self.retireCloseLocked(old)
                }
            } else {
                onEvent?("重连成功")
            }
            onStateChange?("已连接")
            emitLinkStateLocked(.live)
            onMessage?(conn.gen, msg)

        case .hb:
            conn.sawHeartbeat = true
            onMessage?(conn.gen, msg)

        case .sentence:
            onMessage?(conn.gen, msg)

        case .err(let errMsg, _, let fatal):
            onMessage?(conn.gen, msg)
            if fatal {
                latchFatalLocked(errMsg.isEmpty ? "云端识别出错" : errMsg, gen: conn.gen)
            } else if !errMsg.isEmpty {
                onEvent?("识别报错:\(errMsg)")
            }

        case .bye(let reason, let fatal):
            conn.byeReason = reason.isEmpty ? nil : reason
            onMessage?(conn.gen, msg)
            if fatal {
                latchFatalLocked(reason.isEmpty ? "中转拒绝连接" : reason, gen: conn.gen)
            }

        case .unknown:
            break
        }
    }

    private func retireCloseLocked(_ conn: Connection) {
        if !conn.isDead {
            conn.isDead = true
            conn.okTimeoutWork?.cancel()
            conn.okTimeoutWork = nil
            conn.task.cancel(with: .normalClosure, reason: Data("rotate".utf8))
        }
        retiringConns.removeAll { $0 === conn }
    }

    private func latchFatalLocked(_ reason: String, gen: Int) {
        guard !didEmitFatal else { return }
        didEmitFatal = true
        fatalReason = reason
        cleanupAllLocked()
        onStateChange?("已停止：\(reason)")
        emitLinkStateLocked(.stopped)
        onDrop?(gen, reason)
    }

    private func failLocked(_ conn: Connection, reason: String) {
        guard !conn.isDead else { return }
        conn.isDead = true
        conn.okTimeoutWork?.cancel()
        conn.okTimeoutWork = nil
        conn.task.cancel(with: .goingAway, reason: nil)

        if pendingConn === conn {
            pendingConn = nil
        }
        let wasActive = (activeConn === conn)
        if wasActive {
            activeConn = nil
        }
        retiringConns.removeAll { $0 === conn }

        if isClosedByUser || conn.isRetiring || didEmitFatal {
            return
        }
        if !wasActive, let cur = activeConn, cur.isReady, !cur.isDead {
            // 换链期间新连接失败，旧连接仍在正常工作：记日志即可，不打断当前字幕
            onEvent?("换链未成功:\(reason)")
            return
        }

        let decision = decide(fatalReason: fatalReason, backoff: &backoff)
        switch decision {
        case .stop(let fatal):
            latchFatalLocked(fatal, gen: conn.gen)
        case .retry(let delay):
            onStateChange?("重连中(\(Int(delay))秒后)")
            emitLinkStateLocked(isPathOffline ? .offline : .reconnecting)
            onEvent?("断线:\(reason)")
            onDrop?(conn.gen, nil)
            retryWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, !self.isClosedByUser, self.fatalReason == nil else { return }
                self.onStateChange?("重连中")
                self.emitLinkStateLocked(self.isPathOffline ? .offline : .reconnecting)
                self.connectOneLocked()
            }
            retryWork = work
            queue.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    // MARK: - 定时器与网络监听

    private func startTimersLocked() {
        watchdogTimer?.cancel()
        let wd = DispatchSource.makeTimerSource(queue: queue)
        wd.schedule(deadline: .now() + Self.watchdogIntervalSeconds, repeating: Self.watchdogIntervalSeconds)
        wd.setEventHandler { [weak self] in
            guard let self, !self.isClosedByUser else { return }
            if let c = self.activeConn,
               !c.isDead,
               c.sawHeartbeat,
               Date().timeIntervalSince(c.lastRecvAt) > Self.hbDeadSeconds
            {
                self.failLocked(c, reason: "心跳超时")
            }
        }
        wd.resume()
        watchdogTimer = wd

        rotateTimer?.cancel()
        let rot = DispatchSource.makeTimerSource(queue: queue)
        rot.schedule(deadline: .now() + Self.rotateIntervalSeconds, repeating: Self.rotateIntervalSeconds)
        rot.setEventHandler { [weak self] in
            guard let self, !self.isClosedByUser, self.fatalReason == nil else { return }
            if let c = self.activeConn, c.isReady, !c.isDead, self.pendingConn == nil {
                self.onEvent?("定时换链")
                self.connectOneLocked()
            }
        }
        rot.resume()
        rotateTimer = rot
    }

    private func startPathMonitorLocked() {
        monitor?.cancel()
        hasInitialPath = false
        lastPathSig = ""

        let pathMonitor = NWPathMonitor()
        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let netLabel = Self.describe(path)
            let ifaceList = path.availableInterfaces.map(\.name).joined(separator: ",")
            let sig = "\(path.status)-\(netLabel)-\(ifaceList)"

            let prevNet = self.currentNet
            self.currentNet = netLabel
            self.onNetChange?(netLabel)

            let nowOffline = (path.status != .satisfied)
            self.isPathOffline = nowOffline
            if nowOffline, !self.isClosedByUser, self.fatalReason == nil {
                self.emitLinkStateLocked(.offline)
            }

            // 忽略启动后的首拍回调，防止与 open() 撞车双开连接
            if !self.hasInitialPath {
                self.hasInitialPath = true
                self.lastPathSig = sig
                return
            }
            guard sig != self.lastPathSig else { return }
            self.lastPathSig = sig

            guard !self.isClosedByUser, self.fatalReason == nil, path.status == .satisfied else { return }

            if self.activeConn == nil && self.pendingConn == nil {
                self.backoff.reset()
                self.retryWork?.cancel()
                self.retryWork = nil
                self.onEvent?("网络恢复(\(netLabel))")
                self.onStateChange?("网络恢复，重连中")
                self.emitLinkStateLocked(.reconnecting)
                self.connectOneLocked()
            } else if self.activeConn == nil {
                self.emitLinkStateLocked(.reconnecting)
            } else if prevNet != netLabel, self.pendingConn == nil {
                // 活跃连接遇到网络类型切换（如 Wi-Fi ↔ 蜂窝），清零退避主动换链
                self.backoff.reset()
                self.onEvent?("换网(\(netLabel))")
                self.connectOneLocked()
            } else if let cur = self.activeConn, cur.isReady, !cur.isDead {
                self.emitLinkStateLocked(.live)
            }
        }
        pathMonitor.start(queue: queue)
        monitor = pathMonitor
    }

    private func emitLinkStateLocked(_ state: LinkState) {
        guard lastEmittedLinkState != state else { return }
        lastEmittedLinkState = state
        onLinkState?(state)
    }

    private static func describe(_ path: NWPath) -> String {
        guard path.status == .satisfied else { return "offline" }
        if path.usesInterfaceType(.wifi) { return "wifi" }
        if path.usesInterfaceType(.cellular) { return "cellular" }
        if path.usesInterfaceType(.wiredEthernet) { return "wired" }
        return "other"
    }

    private func cleanupAllLocked() {
        retryWork?.cancel()
        retryWork = nil
        watchdogTimer?.cancel()
        watchdogTimer = nil
        rotateTimer?.cancel()
        rotateTimer = nil
        monitor?.cancel()
        monitor = nil

        let all = [activeConn, pendingConn].compactMap { $0 } + retiringConns
        activeConn = nil
        pendingConn = nil
        retiringConns.removeAll()
        for c in all {
            c.isDead = true
            c.okTimeoutWork?.cancel()
            c.okTimeoutWork = nil
            c.task.cancel(with: .normalClosure, reason: nil)
        }
        // 给正常关闭帧留出发送时间。兜底只取消旧会话，不影响刚恢复的连接。
        let retiring = urlSession
        urlSession = nil
        retiring?.finishTasksAndInvalidate()
        if let retiring {
            queue.asyncAfter(deadline: .now() + 1.5) { retiring.invalidateAndCancel() }
        }
    }
}
