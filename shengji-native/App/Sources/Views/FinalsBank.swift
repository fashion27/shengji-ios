import SwiftUI

struct FinalsFilter {
    var subject = ""
    var kind = ""
    var query = ""
    var status = "all"

    func includes(_ item: FinalsItem) -> Bool {
        (subject.isEmpty || item.subject == subject) && (kind.isEmpty || item.kind == kind)
    }

    func matches(_ item: FinalsItem, state: FinalsState, mistakes: Bool) -> Bool {
        guard includes(item) else { return false }
        if mistakes {
            guard (status == "missed" ? state.misses > 0 : state.weak) else { return false }
        } else {
            switch status {
            case "new" where state.attempts > 0: return false
            case "star" where !state.star: return false
            case "priority" where item.priority != 3: return false
            case "keys" where !item.type.contains("快捷键"): return false
            default: break
            }
        }
        let phrase = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if phrase.isEmpty { return true }
        return [item.title, item.subject, item.prompt, item.type, item.answer, item.focus]
            .contains { $0.localizedCaseInsensitiveContains(phrase) }
    }
}

private struct FinalsScope: View {
    let subjects: [String]
    @Binding var filter: FinalsFilter

    var body: some View {
        Picker("课程", selection: $filter.subject) {
            Text("全部课程").tag("")
            ForEach(subjects, id: \.self) { name in Text(name).tag(name) }
        }
        Picker("类型", selection: $filter.kind) {
            Text("全部类型").tag("")
            Text("知识回忆").tag("theory")
            Text("软件实操").tag("practice")
        }
    }
}

struct FinalsBank: View {
    @ObservedObject var store: FinalsStore
    @Binding var filter: FinalsFilter
    let mistakes: Bool
    let start: ([FinalsItem], Int) -> Void

    var body: some View {
        let list = store.items.filter { filter.matches($0, state: store.state($0), mistakes: mistakes) }
        List {
            Section(mistakes ? "错题本" : "题库") {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜考点或操作", text: $filter.query)
                        .autocorrectionDisabled().submitLabel(.search)
                    if !filter.query.isEmpty {
                        Button("清除搜索", systemImage: "xmark.circle.fill") { filter.query = "" }
                            .labelStyle(.iconOnly).buttonStyle(.borderless).frame(minWidth: 44, minHeight: 44)
                    }
                }
                FinalsScope(subjects: store.subjects, filter: $filter)
                Picker("状态", selection: $filter.status) {
                    if mistakes {
                        Text("待巩固").tag("all")
                        Text("曾经答错").tag("missed")
                    } else {
                        Text("全部状态").tag("all")
                        Text("未练习").tag("new")
                        Text("已收藏").tag("star")
                        Text("优先练习").tag("priority")
                        Text("快捷键").tag("keys")
                    }
                }
            }
            Section {
                if list.isEmpty {
                    Text(mistakes ? "没有符合条件的错题。选「没记住」「还不熟」「没做出来」或「需提示」后，可在这里回顾。" : "没有匹配的题目，试试其他筛选条件。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Button("清除筛选") { filter = FinalsFilter() }
                } else {
                    Button { start(list, 0) } label: {
                        Label("依次练习", systemImage: "play.fill")
                    }.disabled(store.loading)
                    FinalsRows(store: store, cards: list, start: start)
                }
            } header: {
                Text(list.isEmpty ? "共 0 项" : "共 \(list.count) 项 · 点一道题，从这里依次练习")
            }
        }
        .studyList().scrollDismissesKeyboard(.immediately)
        .refreshable { await store.refresh() }
    }
}

struct FinalsRows: View {
    @ObservedObject var store: FinalsStore
    let cards: [FinalsItem]
    let start: ([FinalsItem], Int) -> Void

    var body: some View {
        ForEach(cards) { item in
            let state = store.state(item)
            HStack(spacing: 8) {
                Button {
                    guard let first = cards.firstIndex(where: { $0.id == item.id }) else { return }
                    start(Array(cards[first...]), 0)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(item.kind == "practice" ? "实操 · \(item.minutes) 分钟" : "回忆 · \(item.minutes) 分钟",
                              systemImage: item.kind == "practice" ? "pencil.and.ruler" : "book")
                            .font(.footnote.weight(.medium)).foregroundStyle(StudyUI.accent)
                        Text(item.title).font(.headline).lineLimit(3)
                        Text([item.subject, item.type, item.focus].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.footnote).foregroundStyle(.secondary).lineLimit(3)
                        if state.attempts > 0 {
                            Text(progress(state)).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.vertical, 6).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityHint("从这道题开始练习")
                Button { store.toggleStar(item) } label: {
                    Image(systemName: state.star ? "star.fill" : "star")
                        .foregroundStyle(state.star ? StudyUI.amber : StudyUI.text2)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel((state.star ? "取消收藏" : "收藏") + item.title)
            }
            .disabled(store.loading)
        }
    }

    private func progress(_ state: FinalsState) -> String {
        var info = [state.mastered ? "已掌握" : (state.weak ? "待巩固" : "已练习"), "已练 \(state.attempts) 次"]
        if state.misses > 0 { info.append("答错 \(state.misses) 次") }
        if let days = store.days(to: state.due) {
            if days <= 0 { info.append("今天复习") }
            else if days == 1 { info.append("明天复习") }
            else { info.append("\(state.due) 复习") }
        }
        return info.joined(separator: " · ")
    }
}

struct FinalsExam: View {
    @ObservedObject var store: FinalsStore
    @Binding var filter: FinalsFilter
    @Binding var minutes: Int
    let start: ([FinalsItem], Int) -> Void

    var body: some View {
        let count = store.items.filter { filter.includes($0) && $0.minutes <= minutes }.count
        List {
            Section {
                FinalsScope(subjects: store.subjects, filter: $filter)
                Picker("测验时长", selection: $minutes) {
                    ForEach([10, 20, 30, 45, 60, 90], id: \.self) { n in Text("\(n) 分钟").tag(n) }
                }
            } header: {
                Text("模拟测验")
            } footer: {
                if count == 0 {
                    Text("没有符合条件的题目。试试延长测验时间或换一门课。")
                } else {
                    Text("系统从 \(count) 项练习中按时长随机抽题。切到后台仍会计时，到时自动交卷。交卷后逐题自评，结果计入期末熟练度，与本节自测分开保存。")
                }
            }
            Section {
                Button {
                    let cards = store.examItems(subject: filter.subject, kind: filter.kind, minutes: minutes)
                    start(cards, minutes)
                } label: {
                    Label("开始 \(minutes) 分钟测验", systemImage: "timer")
                }
                .buttonStyle(StudyPrimaryButton()).disabled(count == 0 || store.loading)
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            }
        }.studyList()
    }
}
