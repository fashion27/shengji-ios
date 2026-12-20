import SJCore
import SwiftUI
import UniformTypeIdentifiers

/// 三个导入入口共用的状态机与确认弹窗：只在手机本地解析，确认前不改色表也不写盘。
@MainActor
final class ScheduleImportState: ObservableObject {
    @Published var pickerPresented = false
    @Published var confirmCourses: [IcsCourse]? = nil
    @Published var errorMessage: String? = nil

    func openPicker() {
        pickerPresented = true
    }

    func handleFileResult(_ result: Result<URL, Error>) {
        switch result {
        case .failure:
            return
        case .success(let url):
            Task {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                let outcome = await Task.detached(priority: .userInitiated) { () -> Result<[IcsCourse], IcsError> in
                    guard let vals = try? url.resourceValues(forKeys: [.fileSizeKey]),
                          let size = vals.fileSize, size <= 2 * 1024 * 1024,
                          let data = try? Data(contentsOf: url),
                          let text = decodeIcs(data) else {
                        return .failure(.notCalendar)
                    }
                    return importIcs(text, now: Date())
                }.value

                switch outcome {
                case .success(let courses):
                    self.confirmCourses = courses
                case .failure(.notCalendar):
                    self.errorMessage = "这不是日历文件"
                case .failure(.noClasses):
                    self.errorMessage = "文件里没有课"
                case .failure(.allPast):
                    self.errorMessage = "课表已经过期"
                }
            }
        }
    }
}

struct ScheduleImportHost: ViewModifier {
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI
    @ObservedObject var state: ScheduleImportState
    let onImported: () -> Void

    private var hasExistingSchedule: Bool {
        !ui.effectiveSlots(controller).isEmpty
    }

    func body(content: Content) -> some View {
        let icsType = UTType(filenameExtension: "ics") ?? .calendarEvent
        content
            .fileImporter(
                isPresented: $state.pickerPresented,
                allowedContentTypes: [icsType, .calendarEvent],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let first = urls.first {
                        state.handleFileResult(.success(first))
                    }
                case .failure(let err):
                    state.handleFileResult(.failure(err))
                }
            }
            .sheet(isPresented: Binding(
                get: { state.confirmCourses != nil },
                set: { if !$0 { state.confirmCourses = nil } }
            )) {
                ScheduleImportConfirmSheet(
                    courses: Binding(
                        get: { state.confirmCourses ?? [] },
                        set: { state.confirmCourses = $0 }
                    ),
                    hasExistingSchedule: hasExistingSchedule,
                    onCancel: { state.confirmCourses = nil },
                    onConfirm: { finalCourses in
                        if controller.importSchedule(finalCourses) {
                            state.confirmCourses = nil
                            onImported()
                            controller.showToast("已导入 \(finalCourses.count) 门课")
                        }
                    }
                )
            }
            .alert(
                state.errorMessage ?? "",
                isPresented: Binding(
                    get: { state.errorMessage != nil },
                    set: { if !$0 { state.errorMessage = nil } }
                )
            ) {
                Button("好", role: .cancel) {}
            }
            .trackExtraSheet(ui, id: "import.picker", active: state.pickerPresented) { state.pickerPresented = false }
            .trackExtraSheet(ui, id: "import.confirm", active: state.confirmCourses != nil) { state.confirmCourses = nil }
            .trackExtraSheet(ui, id: "import.error", active: state.errorMessage != nil) { state.errorMessage = nil }
    }
}

extension View {
    func scheduleImportHost(
        controller: ClassController,
        ui: ClassUI,
        state: ScheduleImportState,
        onImported: @escaping () -> Void
    ) -> some View {
        modifier(ScheduleImportHost(controller: controller, ui: ui, state: state, onImported: onImported))
    }
}

private struct ScheduleImportConfirmSheet: View {
    @Binding var courses: [IcsCourse]
    let hasExistingSchedule: Bool
    let onCancel: () -> Void
    let onConfirm: ([IcsCourse]) -> Void

    /// 只试算颜色，不写入 CourseArtStore
    private var previewColors: [String: Int] {
        let keys = courses.map(\.key)
        return CourseArtStore.shared.previewColors(for: keys)
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶行
            HStack {
                Button("取消", action: onCancel)
                    .font(.system(size: 17))
                    .foregroundStyle(Color.ink)
                Spacer()
                Text("\(courses.count) 门课")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.ink)
                Spacer()
                Button {
                    onConfirm(courses)
                } label: {
                    Text(hasExistingSchedule ? "替换课表" : "导入")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(courses.isEmpty ? Color.ink.opacity(0.3) : Color.ink, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(courses.isEmpty)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            List {
                ForEach(courses) { course in
                    let colorIdx = previewColors[course.key] ?? 0
                    let rgb = BookColors.palette[colorIdx % BookColors.palette.count]
                    HStack(alignment: .center, spacing: 12) {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color(rgb: rgb))
                            .frame(width: 12, height: 30)
                        Text(displayCourseName(course.title))
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(Color.ink)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 2) {
                            ForEach(course.times, id: \.self) { line in
                                Text(line)
                                    .font(.system(size: 14))
                                    .foregroundStyle(Color.sub)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                    .listRowBackground(Color.white)
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button("删除", role: .destructive) {
                            courses.removeAll { $0.id == course.id }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
        }
        .background(Color.paper.ignoresSafeArea())
    }
}
