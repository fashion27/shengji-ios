import SJCore
import SwiftUI

/// 被搜索页复用的录音行组件（外壳已迁至 CoursesView / SearchView）。
struct RecordRow: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var study: StudyHandoff
    let session: ClassSession
    var ui: ClassUI? = nil

    private var isUnfinished: Bool {
        if study.activeID == session.id { return false }
        if let ui {
            return ui.effectiveUnfinished(controller)[session.id] != nil
        }
        return study.unfinished(address: controller.settings.url)[session.id] != nil
    }

    var body: some View {
        let called = !controller.rollcallMarks(in: session).isEmpty
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(lessonName(session))
                        .lineLimit(1)
                    if called {
                        Image(systemName: "hand.raised.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                            .accessibilityLabel("被点名过")
                    }
                }
                if study.activeID == session.id {
                    StudyProgress(study: study)
                } else {
                    Text(controller.summaryLine(for: session))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 3) {
                HStack(spacing: 4) {
                    if isUnfinished {
                        Image(systemName: "icloud.and.arrow.up")
                            .font(.caption)
                            .foregroundStyle(Color.warnOnPaper)
                        Text("未传完")
                            .foregroundStyle(Color.warnOnPaper)
                    } else {
                        Text(relativeDayText(session.startedAt))
                    }
                }
                Text(durationText(recordingLength(of: session)))
            }
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

extension ClassSession: @retroactive Hashable {
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
