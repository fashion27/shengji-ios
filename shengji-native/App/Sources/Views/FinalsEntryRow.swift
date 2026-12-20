import SwiftUI

/// 课外期末复习入口：统一采用第 7 版系统自适应行样式，点击后全屏打开原有期末复习流程。
struct FinalsEntryRow: View {
    @ObservedObject var controller: ClassController
    @State private var showing = false

    var body: some View {
        Button {
            showing = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "rectangle.stack.badge.checkmark")
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .frame(width: 28, alignment: .center)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("期末复习")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                    Text("今日计划、错题与模拟测验")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 2)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(controller.isInClass)
        .accessibilityHint("打开期末复习，可选择个人题包")
        .fullScreenCover(isPresented: $showing) {
            FinalsView(controller: controller)
                .preferredColorScheme(.dark)
                .tint(StudyUI.accent)
                .interactiveDismissDisabled()
        }
    }
}
