import SwiftUI

/// 本轮提问实时预览卡：保持 1.3.0 回合快照语义，视觉统一为第 7 版 Liquid Glass 卡片与系统语义色。
struct RoundCardView: View {
    let preview: ClassController.RoundPreview
    let onOpen: () -> Void
    let onReask: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if preview.called {
                    Image(systemName: "hand.raised.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                }
                Text(preview.called ? "被点名 · 本轮提问" : "本轮提问")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(preview.called ? Color.orange : Color.accentColor)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button("重新问", action: onReask)
                    .font(.subheadline.weight(.medium))
                    .buttonStyle(.borderless)
                    .disabled(!preview.canOpen)
                    .accessibilityHint("根据当前课堂内容重新生成回答")
            }

            ViewThatFits(in: .vertical) {
                answer.fixedSize(horizontal: false, vertical: true)
                ScrollView { answer }
            }
            .frame(maxHeight: 164)
            .id(preview.startedAt)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: preview.called)
    }

    private var answer: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 5) {
                if !preview.question.isEmpty {
                    Text(preview.question)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if let issue = preview.issue {
                    Text(issue)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else if preview.lead.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在生成回答…")
                        if preview.called && !reduceMotion {
                            TimelineView(.periodic(from: preview.startedAt, by: 0.1)) { time in
                                Text("\(max(0, time.date.timeIntervalSince(preview.startedAt)), specifier: "%.1f") 秒")
                                    .monospacedDigit()
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 2)
                } else {
                    Text(preview.lead)
                        .font(preview.called ? .title3.weight(.semibold) : .headline)
                        .foregroundStyle(.primary)
                        .lineSpacing(3)
                }
                HStack(spacing: 4) {
                    Spacer(minLength: 0)
                    Text("完整答案")
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.tint)
                .opacity(preview.canOpen ? 1 : 0.45)
                .padding(.top, 2)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!preview.canOpen)
        .accessibilityLabel("完整答案")
        .accessibilityValue(Text(spokenPreview))
    }

    private var spokenPreview: String {
        let question = preview.question.isEmpty ? "" : "老师问，\(preview.question)。"
        return question + (preview.issue ?? (preview.lead.isEmpty ? "正在生成回答" : "可以说，\(preview.lead)"))
    }
}
