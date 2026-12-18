import Combine
import SwiftUI

/// 声记·课堂 1.1 根壳：持有 ClassController，负责定时刷新课表推荐与渲染多 Tab 根视图。
struct ContentView: View {
    @StateObject private var controller = ClassController()
    @State private var now = Date()

    var body: some View {
        RootTabView(controller: controller, now: now)
            .task {
                await controller.refreshRelayMetadata()
            }
            .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { tick in
                now = tick
                controller.refreshCourseSuggestions(forceFill: false)
            }
    }
}
