import SwiftUI
import UniformTypeIdentifiers

struct FinalsSettings: View {
    @ObservedObject var store: FinalsStore
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false
    @State private var pickerError = false
    @State private var confirmCloud = false
    @State private var changeDuration = false
    @State private var duration = 30
    @State private var conflict: String?

    var body: some View {
        NavigationStack {
            List {
                synchronization
                Section {
                    Button {
                        duration = store.budget
                        changeDuration = true
                    } label: {
                        LabeledContent("每日复习时长", value: "\(store.budget) 分钟")
                    }
                } footer: {
                    Text("按预计用时安排复习。至少分 3 天记住答案或独立完成操作，才会标为已掌握。同一天最多升一级，答错会重置等级。")
                }
                deadlines
                packs
            }
            .studyList()
            .navigationTitle("复习设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $changeDuration) { durationEditor }
            .confirmationDialog("其他设备也修改了这项进度", isPresented: Binding(
                get: { conflict != nil }, set: { if !$0 { conflict = nil } }
            ), titleVisibility: .visible, presenting: conflict) { key in
                Button("保留本机版本") { store.resolve(key, keepLocal: true) }
                Button("采用云端版本") { store.resolve(key, keepLocal: false) }
                Button("暂不处理", role: .cancel) {}
            } message: { key in
                Text("\(store.conflictLabel(key))\n选择后将用所选进度替换另一版本。")
            }
        }
        .preferredColorScheme(.dark).tint(StudyUI.accent)
    }

    private var synchronization: some View {
        Section("期末进度") {
            if !store.status.isEmpty {
                Text(store.status).font(.subheadline)
            }
            if store.pendingCount > 0 {
                Label("\(store.pendingCount) 项待同步", systemImage: "icloud.and.arrow.up")
            }
            ForEach(store.conflicts, id: \.self) { key in
                Button {
                    conflict = key
                } label: {
                    Label("核对进度 · \(store.conflictLabel(key))", systemImage: "exclamationmark.circle")
                        .foregroundStyle(StudyUI.amber)
                }
                .disabled(store.loading)
            }
            Button {
                Task { await store.refresh() }
            } label: {
                if store.loading { ProgressView("正在更新…") }
                else { Label("同步期末进度", systemImage: "arrow.triangle.2.circlepath") }
            }.disabled(store.loading)
        }
    }

    private var durationEditor: some View {
        NavigationStack {
            Picker("每日复习时长", selection: $duration) {
                ForEach(5...240, id: \.self) { n in Text("\(n) 分钟").tag(n) }
            }
            .pickerStyle(.wheel)
            .navigationTitle("每日复习时长")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { changeDuration = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        store.setBudget(duration)
                        changeDuration = false
                    }.disabled(store.loading)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var deadlines: some View {
        Section {
            if store.subjects.isEmpty { Text("载入题库后可设置考试日期。").foregroundStyle(.secondary) }
            ForEach(store.subjects, id: \.self) { subject in
                NavigationLink {
                    FinalsExamDate(store: store, subject: subject)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(subject)
                        if let date = store.exams[subject], let days = store.days(to: date) {
                            Text("\(date) · \(finalsDistance(days))")
                                .font(.footnote).foregroundStyle(StudyUI.accent)
                        } else {
                            Text("未设置").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }.disabled(store.loading)
            }
        } header: {
            Text("考试日期")
        } footer: {
            Text("未设置日期时按熟练度安排复习，临考两天优先回顾。")
        }
    }

    private var packs: some View {
        Section {
            Text("云端个人题包会自动加载，无需选文件。手动选择的题包仅本次使用，题文和作答不会上传。已配置云端时，评分、收藏、考试日期和每日复习时长随账号同步。未配置时的进度只保存在本机。")
                .font(.subheadline).foregroundStyle(.secondary)
            if store.localPack {
                Label("个人题包 · \(store.items.count) 项", systemImage: "checkmark.circle")
                Button("返回云端题库") { confirmCloud = true }
                    .confirmationDialog("切换后要重新选择个人题包。", isPresented: $confirmCloud, titleVisibility: .visible) {
                        Button("返回云端题库") { Task { await store.returnToCloud() } }
                        Button("取消", role: .cancel) {}
                    }
            }
            Button {
                picking = true
            } label: {
                Label(store.localPack ? "更换个人题包" : "选择个人题包", systemImage: "folder")
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.json]) { result in
                switch result {
                case .success(let url): Task { await store.importPack(url) }
                case .failure(let error):
                    if (error as NSError).code != NSUserCancelledError { pickerError = true }
                }
            }
            .alert("无法打开文件", isPresented: $pickerError) {
                Button("知道了", role: .cancel) {}
            } message: {
                Text("请在“文件”中选择可读取的声记个人题包（JSON）。")
            }
        } header: {
            Text("临时使用其他题包")
        } footer: {
            if store.localPack { Text("关闭复习设置即可开始练习。") }
        }
        .disabled(store.loading)
    }
}

private struct FinalsExamDate: View {
    @ObservedObject var store: FinalsStore
    let subject: String
    @State private var date = Date()
    @Environment(\.dismiss) private var dismiss

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    var body: some View {
        let start = Self.formatter.date(from: "2000-01-01") ?? .distantPast
        let end = Self.formatter.date(from: "2099-12-31") ?? .distantFuture
        List {
            Section {
                Text(subject).font(.headline)
                DatePicker("考试日期", selection: $date, in: start...end, displayedComponents: .date)
                    .datePickerStyle(.graphical)
            }
            if store.exams[subject]?.isEmpty == false {
                Button("清除考试日期", role: .destructive) { save("") }
                    .disabled(store.loading)
            }
        }
        .studyList()
        .navigationTitle("考试日期")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { save(Self.formatter.string(from: date)) }.disabled(store.loading)
            }
        }
        .onAppear { date = Self.formatter.date(from: store.exams[subject] ?? "") ?? Date() }
    }

    private func save(_ value: String) {
        store.setExam(subject, date: value)
        dismiss()
    }
}
