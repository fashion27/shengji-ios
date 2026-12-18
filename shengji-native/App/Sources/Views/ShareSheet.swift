import SwiftUI
import UIKit

/// 轻量系统分享面板封装：支持在分享或取消结束后清理临时文件。
struct ShareSheet: UIViewControllerRepresentable {
    let items: [URL]
    let onDone: () -> Void

    final class Coordinator {
        var didNotify = false
        let onDone: () -> Void

        init(onDone: @escaping () -> Void) {
            self.onDone = onDone
        }

        func finish() {
            guard !didNotify else { return }
            didNotify = true
            DispatchQueue.main.async {
                self.onDone()
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onDone: onDone)
    }

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        vc.completionWithItemsHandler = { _, _, _, _ in
            context.coordinator.finish()
        }
        return vc
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
