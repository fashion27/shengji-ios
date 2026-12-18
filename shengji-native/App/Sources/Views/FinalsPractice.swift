import Combine
import SwiftUI

/// A frozen selection. Changes to filters, progress or the order of the plan
/// never change the questions in a running session.
struct FinalsRound: Identifiable {
    let id = UUID()
    let cards: [FinalsItem]
    let deadline: Date?

    init(cards: [FinalsItem], minutes: Int) {
        self.cards = cards
        deadline = minutes > 0 ? Date().addingTimeInterval(Double(minutes) * 60) : nil
    }
}

struct FinalsPractice: View {
    @ObservedObject var store: FinalsStore
    let leave: (Bool) -> Void
    @State private var round: FinalsRound
    @State private var cursor = 0
    @State private var drafts: [String: String] = [:]
    @State private var grades: [String: String] = [:]
    @State private var submitted = false
    @State private var timedOut = false
    @State private var now = Date()
    @State private var confirmExit = false
    @State private var confirmSubmit = false
    @State private var saveError = false
    @Environment(\.scenePhase) private var phase

    init(store: FinalsStore, initial: FinalsRound, leave: @escaping (Bool) -> Void) {
        self.store = store
        _round = State(initialValue: initial)
        self.leave = leave
    }

    private var taking: Bool { round.deadline != nil && !submitted }
    private var finished: Bool { cursor >= round.cards.count }
    private var lastQuestion: Bool { cursor + 1 == round.cards.count }
    private var answered: Int {
        drafts.values.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
    }
    private var title: String {
        if finished { return round.deadline == nil ? "本轮完成" : "测验自评完成" }
        if taking { return "模拟测验" }
        return submitted ? "对照自评" : "本轮复习"
    }

    var body: some View {
        NavigationStack {
            Group {
                if finished { report }
                else { question(round.cards[cursor]) }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(finished ? "完成" : "退出本轮") {
                        if finished { leave(false) }
                        else { confirmExit = true }
                    }
                }
                if taking && !lastQuestion {
                    ToolbarItem(placement: .primaryAction) {
                        Button("提前交卷") { confirmSubmit = true }
                    }
                }
            }
            .alert("退出本轮？", isPresented: $confirmExit) {
                Button("继续练习", role: .cancel) {}
                Button("退出并清除草稿", role: .destructive) { leave(false) }
            } message: {
                Text("已自评的进度会保留。未自评的作答和勾选记录将清空。")
            }
            .alert("交卷并开始自评？", isPresented: $confirmSubmit) {
                Button("继续作答", role: .cancel) {}
                Button("交卷") { submit(expired: false) }
            } message: {
                Text("已填写 \(answered)/\(round.cards.count) 项。交卷后不能修改作答，逐题自评后才会计入期末熟练度。")
            }
            .alert("本题未保存", isPresented: $saveError) {
                Button("返回本题", role: .cancel) {}
            } message: {
                Text(store.status.isEmpty ? "作答仍在，请稍后重试。" : store.status)
            }
        }
        .interactiveDismissDisabled()
        .preferredColorScheme(.dark)
        .tint(StudyUI.accent)
        .onChange(of: phase) { _, value in
            if value == .active { tick() }
        }
        .task(id: taking) {
            while taking && !Task.isCancelled {
                tick()
                if !taking { return }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    private func question(_ item: FinalsItem) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("第 \(cursor + 1) 题，共 \(round.cards.count) 题")
                Spacer()
                if taking, let deadline = round.deadline {
                    let seconds = max(0, Int(ceil(deadline.timeIntervalSince(now))))
                    Label(StudyUI.clock(seconds), systemImage: "timer")
                        .foregroundStyle(seconds <= 60 ? StudyUI.amber : StudyUI.accent)
                        .accessibilityLabel("剩余 \(seconds / 60) 分 \(seconds % 60) 秒")
                } else {
                    Text("约 \(item.minutes) 分钟").foregroundStyle(.secondary)
                }
            }
            .font(.subheadline.monospacedDigit()).padding(.horizontal)
            ProgressView(value: Double(cursor), total: Double(round.cards.count))
                .accessibilityHidden(true).padding(.top, 10)
            FinalsQuestion(
                store: store, item: item, taking: taking, reviewing: submitted,
                timedOut: timedOut && cursor == 0, lastQuestion: lastQuestion,
                draft: Binding(
                    get: { drafts[item.id] ?? "" },
                    set: { text in
                        guard !submitted, grades[item.id] == nil else { return }
                        if let deadline = round.deadline, Date() >= deadline { return }
                        drafts[item.id] = text
                    }
                ),
                grade: { code, unchecked in grade(item, code, unchecked) }
            )
            .id("\(round.id)-\(item.id)-\(submitted)")
        }
        .safeAreaInset(edge: .bottom) {
            if taking {
                HStack(spacing: 12) {
                    Button("上一题") { move(-1) }
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .disabled(cursor == 0)
                    Button(lastQuestion ? "交卷并自评" : "下一题") {
                        if lastQuestion { confirmSubmit = true }
                        else { move(1) }
                    }.buttonStyle(StudyPrimaryButton())
                }
                .padding(.horizontal).padding(.vertical, 8).background(.bar)
            }
        }
    }

    private func tick() {
        guard taking, let deadline = round.deadline else { return }
        now = Date()
        if now >= deadline { submit(expired: true) }
    }

    private func submit(expired: Bool) {
        guard taking else { return }
        confirmSubmit = false
        submitted = true
        timedOut = expired
        cursor = 0
        StudyVoice.say(expired ? "时间到，已交卷。请从第一题开始自评。" : "已交卷，请从第一题开始自评。")
    }

    private func move(_ offset: Int) {
        tick()
        guard taking, round.cards.indices.contains(cursor + offset) else { return }
        cursor += offset
        StudyVoice.say("第 \(cursor + 1) 题")
    }

    private func grade(_ item: FinalsItem, _ result: String, _ unchecked: [String]) {
        guard !taking, !finished, round.cards[cursor].id == item.id, grades[item.id] == nil else { return }
        var note = drafts[item.id] ?? ""
        if result != "good", !unchecked.isEmpty {
            note += "\n未勾选的检查项\n" + unchecked.joined(separator: "\n")
        }
        guard store.grade(item, result: result, answer: note) else {
            saveError = true
            return
        }
        grades[item.id] = result
        drafts[item.id] = nil
        cursor += 1
        StudyVoice.say(finished ? title : "已保存，进入第 \(cursor + 1) 题")
    }

    private var report: some View {
        let review = round.cards.filter { grades[$0.id] != "good" }
        let total = round.cards.count
        let dates = round.cards.map { store.state($0).due }.filter { !$0.isEmpty }
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Label(title, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(StudyUI.accent).font(.headline)
                Text("独立完成 \(total - review.count) / \(total) 项")
                    .font(.title.bold()).accessibilityAddTraits(.isHeader)
                Text("\(review.count) 项需要巩固")
                if let date = dates.min() {
                    Label("下次复习 \(date)", systemImage: "calendar")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if store.pendingCount > 0 {
                    Text("已保存在本机，\(store.pendingCount) 项待同步。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if !review.isEmpty {
                    Button {
                        round = FinalsRound(cards: review, minutes: 0)
                        cursor = 0
                        grades.removeAll()
                        drafts.removeAll()
                        submitted = false
                        timedOut = false
                    } label: {
                        Label("重练这 \(review.count) 项", systemImage: "arrow.counterclockwise")
                    }.buttonStyle(StudyPrimaryButton())
                }
                Button("回到今日计划") { leave(true) }
                    .frame(maxWidth: .infinity, minHeight: 44)
                ForEach(review) { item in
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.title).font(.headline)
                        Text(item.subject).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(20)
        }
    }
}

private struct FinalsQuestion: View {
    @ObservedObject var store: FinalsStore
    let item: FinalsItem
    let taking: Bool
    let reviewing: Bool
    let timedOut: Bool
    let lastQuestion: Bool
    @Binding var draft: String
    let grade: (String, [String]) -> Void
    @State private var revealed = false
    @State private var hints = 0
    @State private var checked: Set<Int> = []
    @FocusState private var writing: Bool
    @AccessibilityFocusState private var solutionFocused: Bool

    private var practical: Bool { item.kind == "practice" }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if timedOut {
                        Label("时间到，已自动交卷。请逐题自评。", systemImage: "timer")
                            .foregroundStyle(StudyUI.amber)
                    }
                    task
                    if !taking {
                        if reviewing || revealed {
                            solution.id("solution")
                            selfAssessment
                        } else {
                            if practical && !item.steps.isEmpty { hintPanel }
                            Button(practical ? "查看步骤和检查项" : "查看答案") {
                                writing = false
                                revealed = true
                            }.buttonStyle(StudyPrimaryButton())
                        }
                    }
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: revealed) { _, open in
                if open {
                    proxy.scrollTo("solution", anchor: .top)
                    solutionFocused = true
                }
            }
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("收起键盘") { writing = false }
                }
            }
        }
    }

    private var task: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(item.subject, systemImage: practical ? "pencil.and.ruler" : "book")
                .font(.subheadline.bold()).foregroundStyle(StudyUI.accent)
            Text([item.type, item.title == item.prompt ? "" : item.title, item.focus]
                .filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.subheadline).foregroundStyle(.secondary)
            Text(item.prompt).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if reviewing {
                Text("我的作答").font(.headline)
                Text(draft.isEmpty ? "未填写，可对照实际操作结果。" : draft).textSelection(.enabled)
            } else {
                TextField(practical ? "写下操作顺序或判断，再动手…" : "试着用自己的话作答…",
                          text: $draft, axis: .vertical)
                    .accessibilityLabel("本题作答")
                    .lineLimit(4...12)
                    .focused($writing)
                    .padding(12)
                    .background(StudyUI.raised, in: StudyUI.button)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16).background(StudyUI.group, in: StudyUI.panel)
    }

    private var hintPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(0..<hints, id: \.self) { index in
                Text("\(index + 1). \(item.steps[index])")
            }
            if hints < item.steps.count {
                Button {
                    writing = false
                    guard item.steps.indices.contains(hints) else { return }
                    StudyVoice.say(item.steps[hints])
                    hints += 1
                } label: {
                    Label(hints == 0 ? "提示一步" : "下一步提示", systemImage: "lightbulb")
                        .frame(minHeight: 44)
                }
            }
        }
    }

    private var solution: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(practical ? "复现步骤" : "参考答案")
                .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                .accessibilityFocused($solutionFocused)
            ForEach(item.steps.indices, id: \.self) { index in
                Text("\(index + 1). \(item.steps[index])").textSelection(.enabled)
            }
            if !item.answer.isEmpty && item.answer != item.steps.joined(separator: "\n") {
                Text(item.answer).textSelection(.enabled)
            }
            if !item.tips.isEmpty {
                Label(item.tips.joined(separator: "\n"), systemImage: "lightbulb")
                    .font(.subheadline).foregroundStyle(StudyUI.accent)
            }
            let previous = store.mistake(item)
            if !previous.isEmpty {
                Text("上次卡住的地方").font(.headline)
                Text(previous).font(.subheadline).textSelection(.enabled)
            }
            if !item.checks.isEmpty {
                Text("逐项检查").font(.headline)
                ForEach(item.checks.indices, id: \.self) { index in
                    Toggle(item.checks[index], isOn: Binding(
                        get: { checked.contains(index) },
                        set: { value in
                            if value { checked.insert(index) } else { checked.remove(index) }
                        }
                    )).frame(minHeight: 44)
                }
            }
            source
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16).background(StudyUI.group, in: StudyUI.panel)
    }

    private var source: some View {
        DisclosureGroup("课堂出处") {
            VStack(alignment: .leading, spacing: 12) {
                Text(item.source.label).font(.subheadline.bold())
                if let seconds = item.source.seconds, seconds >= 0, seconds < Double(Int.max) {
                    Label(StudyUI.clock(Int(seconds)), systemImage: "waveform").monospacedDigit()
                }
                if !item.source.quote.isEmpty {
                    Text(item.source.quote).textSelection(.enabled)
                }
                Text("课堂转写和历史回答仅供参考，请结合原课核对。")
                    .font(.footnote).foregroundStyle(.secondary)
                if let url = store.courseURL(item) {
                    Link(destination: url) {
                        Label("在网页版打开原课", systemImage: "arrow.up.right.square")
                            .frame(minHeight: 44)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 10)
        }
        .frame(minHeight: 44)
    }

    private var selfAssessment: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("本次表现如何？").font(.headline)
            Text(lastQuestion ? "选择后保存自评并查看本轮结果。" : "选择后保存自评并进入下一题。")
                .font(.footnote).foregroundStyle(.secondary)
            rating(practical ? "没做出来" : "没记住", "again", "arrow.counterclockwise", StudyUI.amber)
            rating(practical ? "需提示" : "还不熟", "hard", "circle.lefthalf.filled", StudyUI.text)
            rating(practical ? "独立完成" : "记住了", "good", "checkmark.circle", StudyUI.accent)
        }
    }

    private func rating(_ label: String, _ value: String, _ symbol: String, _ color: Color) -> some View {
        Button {
            let unchecked = item.checks.indices.filter { !checked.contains($0) }.map { item.checks[$0] }
            grade(value, unchecked)
        } label: {
            Label(label, systemImage: symbol).font(.body.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 50)
                .foregroundStyle(color)
                .background(color.opacity(0.12), in: StudyUI.button).contentShape(StudyUI.button)
        }
    }
}
