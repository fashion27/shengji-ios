import Combine
import SwiftUI

private enum FinalsTab: Hashable {
    case today, library, weak, exam
}

struct FinalsView: View {
    @ObservedObject var controller: ClassController
    @StateObject private var store = FinalsStore()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var tab = FinalsTab.today
    @State private var settings = false
    @State private var library = FinalsFilter()
    @State private var weak = FinalsFilter()
    @State private var exam = FinalsFilter()
    @State private var minutes = 30
    @State private var round: FinalsRound?
    @State private var refreshLater = false

    var body: some View {
        NavigationStack {
            TabView(selection: $tab) {
                Tab("今日计划", systemImage: "calendar", value: FinalsTab.today) {
                    FinalsToday(store: store, settings: { settings = true }, browse: browse, start: start)
                }
                Tab("题库", systemImage: "books.vertical", value: FinalsTab.library) {
                    FinalsBank(store: store, filter: $library, mistakes: false, start: start)
                }
                Tab("错题本", systemImage: "arrow.counterclockwise", value: FinalsTab.weak) {
                    FinalsBank(store: store, filter: $weak, mistakes: true, start: start)
                }
                Tab("模拟测验", systemImage: "timer", value: FinalsTab.exam) {
                    FinalsExam(store: store, filter: $exam, minutes: $minutes, start: start)
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if store.loading || !store.conflicts.isEmpty || store.pendingCount > 0 || !store.status.isEmpty {
                    syncButton
                }
            }
            .navigationTitle("期末复习")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("复习设置", systemImage: "slider.horizontal.3") { settings = true }
                }
            }
        }
        .sheet(isPresented: $settings) { FinalsSettings(store: store) }
        .fullScreenCover(item: $round, onDismiss: afterRound) { session in
            FinalsPractice(store: store, initial: session) { home in
                if home { tab = .today }
                round = nil
            }
        }
        .preferredColorScheme(.dark)
        .tint(StudyUI.accent)
        .task(id: controller.settings) { await refresh() }
        .onChange(of: scene) { _, value in
            if value == .active { Task { await refresh() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            Task { await refresh() }
        }
        .onChange(of: store.localPack) { _, _ in
            library = FinalsFilter()
            weak = FinalsFilter()
            exam = FinalsFilter()
            tab = .today
        }
        .onChange(of: store.subjects) { _, subjects in
            if !subjects.contains(library.subject) { library.subject = "" }
            if !subjects.contains(weak.subject) { weak.subject = "" }
            if !subjects.contains(exam.subject) { exam.subject = "" }
        }
    }

    private var syncButton: some View {
        Button { settings = true } label: {
            HStack(spacing: 8) {
                if store.loading {
                    ProgressView().controlSize(.small)
                    Text("正在更新复习内容…")
                } else if !store.conflicts.isEmpty {
                    Label("有 \(store.conflicts.count) 项进度需要核对", systemImage: "exclamationmark.circle")
                        .foregroundStyle(StudyUI.amber)
                } else {
                    Image(systemName: store.localPack ? "folder" : "icloud")
                    if !store.status.isEmpty { Text(store.status).lineLimit(2) }
                    if store.pendingCount > 0 { Text("\(store.pendingCount) 项待同步") }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").accessibilityHidden(true)
            }
            .font(.footnote).padding(.horizontal).frame(minHeight: 44)
            .background(StudyUI.group)
        }
        .accessibilityHint("打开复习设置，查看同步详情")
    }

    private func refresh() async {
        // Don’t replace a set of cards while the student is working through it.
        guard round == nil else { refreshLater = true; return }
        await store.refresh(automatic: true)
    }

    private func afterRound() {
        if refreshLater {
            refreshLater = false
            Task { await refresh() }
        }
    }

    private func browse(_ subject: String) {
        library = FinalsFilter(subject: subject)
        tab = .library
    }

    private func start(_ cards: [FinalsItem], _ duration: Int) {
        guard !cards.isEmpty, !store.loading, round == nil else { return }
        round = FinalsRound(cards: cards, minutes: duration)
    }
}

private struct FinalsToday: View {
    @ObservedObject var store: FinalsStore
    let settings: () -> Void
    let browse: (String) -> Void
    let start: ([FinalsItem], Int) -> Void

    var body: some View {
        List {
            if store.items.isEmpty {
                Section {
                    if store.loading {
                        ProgressView("正在准备题库…")
                    } else {
                        ContentUnavailableView("还没有练习", systemImage: "book.closed",
                            description: Text("可在复习设置里选择个人题包，或从云端载入已有的课堂资料。"))
                        Button("复习设置", action: settings).buttonStyle(StudyPrimaryButton())
                    }
                }
            } else {
                Section {
                    hero
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                    metrics
                }
                courses
                if !store.plan.isEmpty {
                    Section("本轮安排") {
                        FinalsRows(store: store, cards: store.plan, start: start)
                    }
                }
                Section {
                    Button(action: settings) {
                        Label(store.localPack ? "管理个人题包" : "选择个人题包", systemImage: "folder")
                    }
                } footer: {
                    Text("题目根据已有材料整理，重点标记仅供参考。")
                }
            }
        }
        .studyList()
        .refreshable { await store.refresh() }
    }

    private var hero: some View {
        let cards = store.plan
        let count = cards.filter { $0.kind == "practice" }.count
        let minutes = cards.reduce(0) { $0 + $1.minutes }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(Date.now.formatted(.dateTime.month().day().weekday()), systemImage: "calendar")
                Spacer()
                Button("每日 \(store.budget) 分钟", action: settings)
                    .buttonStyle(.borderless)
                    .frame(minHeight: 44)
                    .accessibilityHint("调整每日复习时长")
            }.font(.subheadline)
            if cards.isEmpty {
                Text("今天暂无安排").font(.title.bold())
                Text("可以自由选题，或增加每日复习时长。")
                    .font(.subheadline)
            } else {
                Text("约 \(minutes) 分钟").font(.largeTitle.bold()).monospacedDigit()
                Text("知识回忆 \(cards.count - count) 题　实操 \(count) 项")
                    .font(.subheadline)
            }
            Button {
                if cards.isEmpty { browse("") } else { start(cards, 0) }
            } label: {
                Label(cards.isEmpty ? "自由选题" : "开始复习",
                      systemImage: cards.isEmpty ? "books.vertical" : "play.fill")
            }
            .buttonStyle(StudyPrimaryButton())
            .disabled(store.loading)
        }
        .padding(18)
        .background(LinearGradient(colors: [Color(red: 0.08, green: 0.19, blue: 0.33), StudyUI.group],
                                   startPoint: .topLeading, endPoint: .bottomTrailing), in: StudyUI.panel)
    }

    private var metrics: some View {
        let today = FinalsStore.today()
        let states = store.items.map { store.state($0) }
        return HStack(alignment: .top, spacing: 8) {
            metric("今日已练", states.filter { $0.day == today }.count)
            metric("待巩固", states.filter { $0.weak }.count)
            metric("已掌握", states.filter { $0.mastered }.count)
        }.padding(.vertical, 4)
    }

    private func metric(_ title: String, _ value: Int) -> some View {
        VStack(spacing: 4) {
            Text("\(value)").font(.title2.bold()).monospacedDigit()
            Text(title).font(.footnote).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) \(value) 项")
    }

    private var courses: some View {
        let groups = Dictionary(grouping: store.items, by: \.subject)
        return Section("我的课程 · \(store.subjects.count) 门") {
            ForEach(store.subjects, id: \.self) { name in
                let cards = groups[name] ?? []
                let states = cards.map { store.state($0) }
                let count = states.filter { $0.mastered }.count
                Button { browse(name) } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(name).font(.headline)
                            if let date = store.exams[name], let days = store.days(to: date) {
                                Text(finalsDistance(days)).font(.footnote).foregroundStyle(StudyUI.accent)
                            }
                            ProgressView(value: Double(count), total: Double(max(1, cards.count)))
                                .accessibilityHidden(true)
                            Text("已掌握 \(count)/\(cards.count) · \(states.filter { $0.weak }.count) 项待巩固")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityHint("查看本课程的题目")
            }
        }
    }
}

func finalsDistance(_ days: Int) -> String {
    if days == 0 { return "今天考试" }
    if days < 0 { return "考试已过" }
    return "距考试 \(days) 天"
}
