import SJCore
import SwiftUI

// 设计稿 6「记录」。正在上的课不在这里（附属条就是它的入口）。
// 每行两行：左边课名 + 橙色举手（被点名过）、摘要；右边日期、时长右对齐成一列；› 在整行垂直居中。
// 保留 12-16 云端交接状态：上传中显示精简进度，未传完提供「续传」按钮，已上传仅在日期旁标一个小云朵图标。

struct RecordsView: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI

    @State private var courseFilter: String?
    @State private var onlyRollcall = false
    @State private var deleteTarget: ClassSession?
    @State private var resumeTarget: (session: ClassSession, mode: StudyMode)?

    private var sessions: [ClassSession] {
        controller.historySessions.filter { s in
            if let c = courseFilter, courseKey(s.title) != courseKey(c) { return false }
            if onlyRollcall && controller.rollcallMarks(in: s).isEmpty { return false }
            return true
        }
    }

    private var courses: [String] {
        var seen = Set<String>()
        return controller.historySessions.map(\.title).filter { seen.insert(courseKey($0)).inserted && !$0.isEmpty }
    }

    var body: some View {
        NavigationStack {
            Group {
                if controller.historySessions.isEmpty {
                    ContentUnavailableView(
                        "还没有记录",
                        systemImage: "list.bullet.rectangle",
                        description: Text("下课并保存后，每节课的录音、问答和照片都在这里。")
                    )
                } else if sessions.isEmpty {
                    ContentUnavailableView("没有符合筛选的课", systemImage: "line.3.horizontal.decrease")
                } else {
                    list
                }
            }
            .navigationTitle("记录")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { filterMenu }
            }
            .navigationDestination(for: ClassSession.self) { s in
                SessionDetailView(controller: controller, ui: ui, session: s)
            }
            .confirmationDialog(
                "删除这节课？",
                isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }),
                titleVisibility: .visible,
                presenting: deleteTarget
            ) { target in
                Button("删除", role: .destructive) {
                    controller.deleteHistorySession(target)
                }
            } message: { _ in
                Text("这节课的录音、照片、字幕、补录和问答都会从本机删除，不能恢复。")
            }
            .sheet(isPresented: Binding(get: { resumeTarget != nil }, set: { if !$0 { resumeTarget = nil } })) {
                if let target = resumeTarget {
                    UploadConfirmation(
                        mode: target.mode,
                        quantity: "1 节课 · " + durationText(recordingLength(of: target.session))
                    ) {
                        guard controller.study.activeID == nil, !controller.isInClass else { return }
                        controller.shareWithStudy(target.session, mode: target.mode)
                    }
                }
            }
        }
    }

    private var list: some View {
        let cal = Calendar.current
        let now = Date()
        let thisWeek = sessions.filter { cal.isDate($0.startedAt, equalTo: now, toGranularity: .weekOfYear) }
        let earlier = sessions.filter { !cal.isDate($0.startedAt, equalTo: now, toGranularity: .weekOfYear) }
        return List {
            if !thisWeek.isEmpty {
                Section("本周") { ForEach(thisWeek) { row($0) } }
            }
            if !earlier.isEmpty {
                Section("更早") { ForEach(earlier) { row($0) } }
            }
        }
        .listStyle(.insetGrouped)
    }

    private func row(_ s: ClassSession) -> some View {
        RecordListRow(
            controller: controller,
            study: controller.study,
            session: s,
            onResume: { mode in resumeTarget = (s, mode) }
        )
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("删除", systemImage: "trash", role: .destructive) {
                deleteTarget = s
            }
            .disabled(controller.study.activeID == s.id)
        }
    }

    private var filterMenu: some View {
        Menu {
            Toggle("只看被点名", systemImage: "hand.raised", isOn: $onlyRollcall)
            Picker("课程", selection: $courseFilter) {
                Text("全部课程").tag(String?.none)
                ForEach(courses, id: \.self) { name in
                    Text(displayCourseName(name)).tag(String?.some(name))
                }
            }
        } label: {
            Label("筛选", systemImage: "line.3.horizontal.decrease")
                .symbolVariant(courseFilter != nil || onlyRollcall ? .circle.fill : .none)
        }
    }
}

private struct RecordListRow: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var study: StudyHandoff
    let session: ClassSession
    let onResume: (StudyMode) -> Void

    private var pendingReceipt: StudyHandoff.Receipt? {
        guard study.activeID != session.id,
              let r = study.receipt(session.id, address: controller.settings.url),
              r.courseID.isEmpty else { return nil }
        return r
    }

    var body: some View {
        HStack(spacing: 8) {
            NavigationLink(value: session) {
                RecordRow(controller: controller, study: study, session: session)
            }
            if let receipt = pendingReceipt {
                Button("续传") {
                    onResume(receipt.mode)
                }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .disabled(study.activeID != nil || controller.isInClass)
            }
        }
    }
}

struct RecordRow: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var study: StudyHandoff
    let session: ClassSession

    private var receipt: StudyHandoff.Receipt? {
        study.receipt(session.id, address: controller.settings.url)
    }

    var body: some View {
        let called = !controller.rollcallMarks(in: session).isEmpty
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(displayCourseName(session.title.isEmpty ? "未命名的课" : session.title))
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
                    if let receipt, !receipt.courseID.isEmpty {
                        Image(systemName: "checkmark.icloud")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .accessibilityLabel("已上传云端")
                    }
                    Text(relativeDayText(session.startedAt))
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
