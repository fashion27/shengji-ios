import SJCore
import SwiftUI

// 设计稿 3「答案」、3a「长答案」。
// 不压暗的浮起面板，约占半屏，上面还能看到老师刚问的那句；可上拉到全屏。
// 从上到下：问题原文 → 大字结论 → 能说出口的一句 → 可点的笔记出处 → Markdown 补充 → 原文依据核对（AnswerEvidence）。
// 底部严格保持第 7 版「重新回答」「听追问」两个等宽灰色胶囊按钮；「多听 1 分钟」低噪收拢在正文末尾。

struct AnswerSheet: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI
    @State private var announced: Date?

    var body: some View {
        Group {
            if let sheet = controller.activeSheet {
                NavigationStack {
                    content(sheet)
                        .toolbar(.hidden, for: .navigationBar)
                }
                .onChange(of: sheet, initial: true) { _, latest in
                    guard !latest.isError, !latest.isHistory, announced != latest.at else { return }
                    let lead = splitLead(latest.answer.answer).lead
                    guard !lead.isEmpty,
                          !latest.isStreaming || lead.last.map({ "。！？!?.".contains($0) }) == true else { return }
                    announced = latest.at
                    StudyVoice.say(lead)
                }
            } else {
                ContentUnavailableView("没有答案", systemImage: "text.bubble")
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .presentationDragIndicator(.visible)
    }

    // MARK: 答案

    private func content(_ sheet: ClassController.ActiveSheet) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if sheet.kind == .recap {
                    RecapBody(recap: sheet.recap)
                } else {
                    AnswerBody(controller: controller, ui: ui, sheet: sheet)
                }
                if sheet.isError {
                    errorBlock(sheet)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 22)
            .padding(.bottom, 20)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .top, spacing: 0) {
            header(sheet)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            actions(sheet)
        }
    }

    private func header(_ sheet: ClassController.ActiveSheet) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                if sheet.kind == .recap {
                    Text("刚讲了啥").font(.title2.bold())
                } else if !sheet.answer.question.isEmpty {
                    Text(sheet.answer.question)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                } else if sheet.isStreaming {
                    Text("正在听问题…").font(.body).foregroundStyle(.secondary)
                }
                if sheet.fromPre && !sheet.isStreaming && !sheet.isHistory {
                    Text("提前备答 · 可点下方重新回答")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 10)

            Button("关闭", systemImage: "xmark") {
                controller.modal = nil
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.large)
        }
        .padding(.leading, 22)
        .padding(.trailing, 16)
        .padding(.top, 16)
        .padding(.bottom, 6)
    }

    private func errorBlock(_ sheet: ClassController.ActiveSheet) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("没拿到答案")
                .font(.title2.weight(.semibold))
            Text(sheet.status)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button("重试") {
                    // 按失败的是哪种请求重试：回顾还是回顾，追问沿用原追问链
                    switch sheet.kind {
                    case .recap: controller.recap()
                    case .followup: controller.followup()
                    case .answer: controller.ask(more: sheet.moreCount, why: "", fresh: true)
                    }
                }
                .buttonStyle(.borderedProminent)
                Button("看老师原话") {
                    controller.modal = nil
                    ui.showClass = true
                }
                .buttonStyle(.bordered)
            }
            .buttonBorderShape(.capsule)
            .controlSize(.large)
        }
        .padding(.top, 8)
    }

    @ViewBuilder
    private func actions(_ sheet: ClassController.ActiveSheet) -> some View {
        if sheet.isStreaming {
            Button {
                controller.cancelActiveAsk()
            } label: {
                Text("取消").font(.headline).frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
        } else if !sheet.isHistory, sheet.kind != .recap, !sheet.isError {
            HStack(spacing: 10) {
                Button {
                    controller.ask(more: 0, why: "", fresh: true)
                } label: {
                    Text("重新回答").font(.headline).frame(maxWidth: .infinity, minHeight: 34)
                }
                .accessibilityHint("按老师最新的话再答一遍")
                Button {
                    controller.followup()
                } label: {
                    Text("听追问").font(.headline).frame(maxWidth: .infinity, minHeight: 34)
                }
                .disabled(!controller.canFollowup)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .tint(.primary)
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
        }
    }
}

// MARK: 答案正文

private struct AnswerBody: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI
    let sheet: ClassController.ActiveSheet

    var body: some View {
        let a = sheet.answer
        let split = splitLead(a.answer)
        VStack(alignment: .leading, spacing: 0) {
            // 大字结论：站着扫一眼就能开口
            if !a.keywords.isEmpty {
                Text(a.keywords.joined(separator: " · "))
                    .font(.largeTitle.bold())
                    .minimumScaleFactor(0.7)
                    .lineLimit(2)
                    .padding(.top, 10)
                    .accessibilityAddTraits(.isHeader)
            }

            // 能说出口的一句
            if !split.lead.isEmpty {
                Text(split.lead)
                    .font(.title2.weight(.semibold))
                    .lineSpacing(6)
                    .textSelection(.enabled)
                    .padding(.top, a.keywords.isEmpty ? 10 : 14)
            } else if sheet.isStreaming {
                ProgressView()
                    .controlSize(.large)
                    .padding(.top, 24)
                    .frame(maxWidth: .infinity)
            }

            // 笔记出处
            if let note = noteSource(sheet) {
                NavigationLink {
                    NoteView(controller: controller, ui: ui, course: note.course, focus: note.heading)
                } label: {
                    Label {
                        Text("\(note.label) ›")
                    } icon: {
                        Image(systemName: "book")
                    }
                    .font(.subheadline)
                    .frame(minHeight: 44)
                }
                .padding(.top, 6)
            }

            // 补充内容：上拉才看到
            if !split.rest.isEmpty {
                MarkdownView(text: split.rest)
                    .foregroundStyle(.secondary)
                    .padding(.top, 18)
            }

            // 12-16 原文依据核对（按第 7 版低噪排版展开）
            if !sheet.isStreaming && !a.answer.isEmpty {
                evidenceBlock(AnswerEvidence(a.basis, answer: a.answer))
                    .id(sheet.at)
                    .padding(.top, 14)
            }

            // 12-16 多听 1 分钟上下文（收拢在正文末尾，不挤占底部双等宽按钮）
            if !sheet.isStreaming && !sheet.isHistory && !sheet.isError && controller.canListenMore {
                Button {
                    controller.ask(more: sheet.moreCount + 1, why: "", fresh: true)
                } label: {
                    Label("多听 1 分钟上下文", systemImage: "clock.arrow.circlepath")
                        .font(.subheadline)
                }
                .buttonStyle(.borderless)
                .padding(.top, 10)
            }
        }
    }

    @ViewBuilder
    private func evidenceBlock(_ source: AnswerEvidence) -> some View {
        let icon = source.kind == .warn ? "exclamationmark.triangle" : "quote.opening"
        if let excerpt = source.excerpt {
            DisclosureGroup {
                Text(verbatim: excerpt)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(.top, 4)
            } label: {
                Label(source.title, systemImage: icon)
                    .font(.footnote)
                    .foregroundStyle(source.kind == .warn ? Color.orange : Color.secondary)
            }
            .tint(source.kind == .warn ? .orange : .secondary)
        } else {
            Label(source.title, systemImage: icon)
                .font(.footnote)
                .foregroundStyle(source.kind == .warn ? Color.orange : Color.secondary)
        }
    }

    private struct NoteSource {
        let course: String
        let heading: String?
        let label: String
    }

    /// 依据写的是笔记或资料时，给出能点开的出处；否则不显示
    private func noteSource(_ sheet: ClassController.ActiveSheet) -> NoteSource? {
        let a = sheet.answer
        let ev = AnswerEvidence(a.basis, answer: a.answer)
        guard basisKind(a.basis) == .doc || ev.kind == .doc else { return nil }
        // 旧课答案按它自己的课程找笔记；找不到就不给出处，免得指到别的课
        let course = sheet.isHistory ? (sheet.course ?? "") : (controller.session?.title ?? controller.settings.subject)
        guard !course.isEmpty, controller.noteSummary(for: course) != nil else { return nil }
        let rawLabel = a.basis.split(separator: "｜", maxSplits: 1).first.map(String.init) ?? a.basis
        let heading = rawLabel
            .replacingOccurrences(of: "笔记", with: "")
            .replacingOccurrences(of: "资料原句", with: "")
            .replacingOccurrences(of: "首句见资料", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return NoteSource(
            course: course,
            heading: heading.isEmpty ? nil : heading,
            label: "笔记 · \(heading.isEmpty ? displayCourseName(course) : heading)"
        )
    }
}

// MARK: 刚讲了啥

private struct RecapBody: View {
    let recap: ParsedRecap

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !recap.now.isEmpty {
                Text(recap.now)
                    .font(.title2.weight(.semibold))
                    .lineSpacing(4)
                    .padding(.top, 8)
            }
            ForEach(Array(recap.points.enumerated()), id: \.offset) { idx, pt in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\(idx + 1).")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Text(pt)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                }
                .font(.body)
            }
        }
    }
}
