import SJCore
import SwiftUI

// 「资料」标签：各门课的笔记。正在上的课排第一，并在副标题低噪标注预热状态；下拉刷新即同步。

struct MaterialsView: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI

    private var currentCourse: String {
        (controller.session?.title ?? controller.settings.subject).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 有笔记的课；正在上的课排第一，其余按名字
    private var courses: [NotesSync.NoteSummary] {
        let withNotes = controller.noteSummaries.filter { $0.chars > 0 }
        let curKey = courseKey(currentCourse)
        return withNotes.sorted { a, b in
            let ac = courseKey(a.id) == curKey, bc = courseKey(b.id) == curKey
            if ac != bc { return ac }
            return a.id.localizedStandardCompare(b.id) == .orderedAscending
        }
    }

    /// 课表里有、但电脑上还没整理笔记的课
    private var withoutNotes: [String] {
        let have = Set(courses.map { courseKey($0.id) })
        var seen = Set<String>()
        return controller.availableCourses.filter {
            let k = courseKey($0)
            return !have.contains(k) && seen.insert(k).inserted
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if courses.isEmpty && withoutNotes.isEmpty {
                    ContentUnavailableView(
                        "还没有资料",
                        systemImage: "doc.text",
                        description: Text("在电脑上整理好课程笔记后，下拉同步。")
                    )
                } else {
                    List {
                        if !courses.isEmpty {
                            Section {
                                ForEach(courses) { note in
                                    NavigationLink {
                                        NoteView(controller: controller, ui: ui, course: note.id, focus: nil)
                                    } label: {
                                        row(note)
                                    }
                                }
                            }
                        }
                        if !withoutNotes.isEmpty {
                            Section {
                                ForEach(withoutNotes, id: \.self) { name in
                                    Text(displayCourseName(name))
                                        .foregroundStyle(.secondary)
                                }
                            } header: {
                                Text("还没有笔记")
                            } footer: {
                                Text("在电脑上为这些课整理笔记后会出现在上面。")
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("资料")
            .refreshable {
                await controller.refreshRelayMetadata(showCompletionToast: true)
            }
        }
    }

    private func row(_ note: NotesSync.NoteSummary) -> some View {
        let isCurrent = !currentCourse.isEmpty && courseKey(note.id) == courseKey(currentCourse)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(displayCourseName(note.id))
                if isCurrent && controller.isInClass {
                    Text("正在上")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tint)
                }
            }
            Text(rowSubtitle(note, active: isCurrent && controller.isInClass))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private func rowSubtitle(_ note: NotesSync.NoteSummary, active: Bool) -> String {
        let base = noteSubtitle(note)
        guard active else { return base }
        switch controller.prewarmState {
        case .succeeded: return base + " · 已预热"
        case .failed: return base + " · 预热失败"
        case .idle: return base
        }
    }
}

func noteSubtitle(_ note: NotesSync.NoteSummary) -> String {
    let count = note.chars.formatted(.number)
    if let at = note.syncedAt {
        return "\(count) 字 · \(relativeDayText(at))更新"
    }
    return "\(count) 字"
}
