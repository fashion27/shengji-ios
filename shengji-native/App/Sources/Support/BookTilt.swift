import Combine
import CoreMotion
import SwiftUI
import UIKit

/// 随手机倾斜驱动书封微幅视差（-1...1）。
/// 书不在屏幕上、App 不在前台、减弱动态效果、正在录音或手指拖动时必须调用 stop()。
@MainActor
final class BookTilt: ObservableObject {
    @Published private(set) var value: CGSize = .zero

    private let motionManager = CMMotionManager()
    private var isRunning = false
    private var baselinePitch: Double?
    private var baselineRoll: Double?
    private final class ObserverHolder {
        private var tokens: [NSObjectProtocol] = []

        var isEmpty: Bool { tokens.isEmpty }

        func replace(with newTokens: [NSObjectProtocol]) {
            clear()
            tokens = newTokens
        }

        func clear() {
            let center = NotificationCenter.default
            for token in tokens {
                center.removeObserver(token)
            }
            tokens.removeAll()
        }

        deinit {
            clear()
        }
    }

    private let observerHolder = ObserverHolder()

    func start() {
        guard !isRunning else { return }
        guard motionManager.isDeviceMotionAvailable else { return }
        guard UIApplication.shared.applicationState == .active else { return }
        guard !UIAccessibility.isReduceMotionEnabled else { return }

        isRunning = true
        baselinePitch = nil
        baselineRoll = nil
        installObservers()

        motionManager.deviceMotionUpdateInterval = 1.0 / 30.0
        motionManager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let motion else { return }
            Task { @MainActor [weak self] in
                self?.handle(motion)
            }
        }
    }

    func stop() {
        removeObservers()
        guard isRunning else { return }
        isRunning = false
        motionManager.stopDeviceMotionUpdates()
        baselinePitch = nil
        baselineRoll = nil
        if value != .zero {
            value = .zero
        }
    }

    private func handle(_ motion: CMDeviceMotion) {
        guard isRunning else { return }
        guard UIApplication.shared.applicationState == .active,
              !UIAccessibility.isReduceMotionEnabled else {
            stop()
            return
        }

        let pitch = motion.attitude.pitch
        let roll = motion.attitude.roll
        if baselinePitch == nil || baselineRoll == nil {
            baselinePitch = pitch
            baselineRoll = roll
            return
        }

        let maxRad = 20.0 * .pi / 180.0
        let rawX = max(-1.0, min(1.0, (roll - baselineRoll!) / maxRad))
        let rawY = max(-1.0, min(1.0, (pitch - baselinePitch!) / maxRad))

        let nextX = Double(value.width) * 0.85 + rawX * 0.15
        let nextY = Double(value.height) * 0.85 + rawY * 0.15
        if abs(nextX - Double(value.width)) >= 0.01 || abs(nextY - Double(value.height)) >= 0.01 {
            value = CGSize(width: nextX, height: nextY)
        }
    }

    private func installObservers() {
        guard observerHolder.isEmpty else { return }
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            UIApplication.willResignActiveNotification,
            UIApplication.didEnterBackgroundNotification,
            UIAccessibility.reduceMotionStatusDidChangeNotification,
        ]
        let tokens = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.stop()
                }
            }
        }
        observerHolder.replace(with: tokens)
    }

    private func removeObservers() {
        observerHolder.clear()
    }
}
