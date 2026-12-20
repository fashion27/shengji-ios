import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

// 省电：上课页开着时不熄屏，但 30 秒没碰屏幕就把亮度调到最暗。
// 碰一下屏幕、识别到点名、出现下课倒计时，立刻恢复原亮度；离开上课页、进后台、下课时也恢复。
// 只在亮度仍是我们调暗后的值时才恢复，免得覆盖用户自己在控制中心调过的亮度。

@MainActor
final class ScreenDimmer: ObservableObject {
    static let idleSeconds: TimeInterval = 30
    static let dimLevel: CGFloat = 0

    private var original: CGFloat?
    /// 调暗的那块屏幕。切后台时场景可能已不是前台活跃，按当时的场景找不到屏幕，原亮度就丢了
    private var dimmedScreen: UIScreen?
    private var lastActivity = Date()
    private(set) var isDimmed = false

    private var screen: UIScreen? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?
            .screen
    }

    /// 有操作或需要看屏幕的事：重新计时，已调暗就恢复
    func wake() {
        lastActivity = Date()
        restore()
    }

    /// 每秒调用一次。enabled 为 false（不在上课页、后台、下课、VoiceOver）时恢复亮度
    func tick(enabled: Bool, now: Date = Date()) {
        guard enabled, !UIAccessibility.isVoiceOverRunning else {
            lastActivity = now
            restore()
            return
        }
        guard !isDimmed, now.timeIntervalSince(lastActivity) >= Self.idleSeconds, let screen else { return }
        original = screen.brightness
        dimmedScreen = screen
        isDimmed = true
        screen.brightness = Self.dimLevel
    }

    func restore() {
        guard isDimmed else { return }
        isDimmed = false
        defer { original = nil; dimmedScreen = nil }
        guard let target = dimmedScreen ?? self.screen, let original else { return }
        // 调暗期间用户自己调过亮度就不动
        if abs(target.brightness - Self.dimLevel) < 0.02 {
            target.brightness = original
        }
    }
}

/// 挂在窗口上的“任意触摸”监听：不拦截触摸，只用来把屏幕点亮
struct TouchWakeView: UIViewRepresentable {
    let onTouch: () -> Void

    func makeUIView(context: Context) -> WakeHostView {
        let view = WakeHostView()
        view.onTouch = onTouch
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: WakeHostView, context: Context) {
        uiView.onTouch = onTouch
    }

    final class WakeHostView: UIView {
        var onTouch: () -> Void = {}
        private var recognizer: AnyTouchRecognizer?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let recognizer, recognizer.view !== window {
                recognizer.view?.removeGestureRecognizer(recognizer)
                self.recognizer = nil
            }
            guard let window, recognizer == nil else { return }
            let r = AnyTouchRecognizer { [weak self] in self?.onTouch() }
            window.addGestureRecognizer(r)
            recognizer = r
        }

        override func removeFromSuperview() {
            if let recognizer { recognizer.view?.removeGestureRecognizer(recognizer) }
            recognizer = nil
            super.removeFromSuperview()
        }
    }
}

/// 一碰就回调，然后立即失败，不影响任何按钮、滚动和手势
final class AnyTouchRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private let handler: () -> Void

    init(handler: @escaping () -> Void) {
        self.handler = handler
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        handler()
        state = .failed
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}
