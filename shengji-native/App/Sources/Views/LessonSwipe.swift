import SJCore
import SwiftUI

/// 课程页与搜索页共用的行滑动：右滑续传（仅未传完，确认后才传），左滑删除（不用 .destructive 防止先抽走行）。
struct LessonSwipeHost: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI
    @Binding var deleteTarget: ClassSession?
    @Binding var resumeTarget: (session: ClassSession, mode: StudyMode)?
    @Binding var gapTarget: ClassSession?
    @State private var hostID = UUID()

    var onAfterDelete: (() -> Void)? = nil

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .confirmationDialog(
                "永久删除这节课？",
                isPresented: Binding(
                    get: { deleteTarget != nil },
                    set: { if !$0 { deleteTarget = nil } }
                ),
                titleVisibility: .visible,
                presenting: deleteTarget
            ) { target in
                Button("删除", role: .destructive) {
                    if controller.deleteHistorySession(target) {
                        onAfterDelete?()
                    }
                }
                Button("取消", role: .cancel) {}
            }
            .sheet(isPresented: Binding(
                get: { resumeTarget != nil },
                set: { if !$0 { resumeTarget = nil } }
            )) {
                if let target = resumeTarget {
                    LessonUploadConfirmSheet(
                        controller: controller,
                        session: target.session,
                        initialMode: target.mode,
                        lastError: controller.study.issue(target.session.id, address: controller.settings.url),
                        isUnfinished: true
                    )
                }
            }
            .sheet(isPresented: Binding(
                get: { gapTarget != nil },
                set: { if !$0 { gapTarget = nil } }
            )) {
                if let target = gapTarget {
                    NavigationStack {
                        StudyGapView(controller: controller, study: controller.study, session: target)
                    }
                }
            }
            .trackExtraSheet(ui, id: "swipe.delete.\(hostID)", active: deleteTarget != nil) { deleteTarget = nil }
            .trackExtraSheet(ui, id: "swipe.resume.\(hostID)", active: resumeTarget != nil) { resumeTarget = nil }
            .trackExtraSheet(ui, id: "swipe.gap.\(hostID)", active: gapTarget != nil) { gapTarget = nil }
    }
}

struct LessonSwipeModifier: ViewModifier {
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI
    let session: ClassSession
    @Binding var deleteTarget: ClassSession?
    @Binding var resumeTarget: (session: ClassSession, mode: StudyMode)?
    @Binding var gapTarget: ClassSession?
    @State private var hostID = UUID()

    private var unfinishedMap: [String: Bool] {
        ui.effectiveUnfinished(controller)
    }

    private var isUnfinished: Bool {
        unfinishedMap[session.id] != nil
    }

    private var isMixUnfinished: Bool {
        unfinishedMap[session.id] == true
    }

    private var resumeDisabled: Bool {
        controller.isInClass || controller.statusText == "准备中" || controller.study.activeID != nil
    }

    private var deleteDisabled: Bool {
        controller.study.activeID == session.id
    }

    func body(content: Content) -> some View {
        content
            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                if isUnfinished {
                    Button {
                        if isMixUnfinished {
                            gapTarget = session
                        } else if let r = controller.study.receipt(session.id, address: controller.settings.url) {
                            resumeTarget = (session, r.mode)
                        }
                    } label: {
                        Label("续传", systemImage: "arrow.clockwise")
                    }
                    .tint(Color.ink)
                    .disabled(resumeDisabled)
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button {
                    deleteTarget = session
                } label: {
                    Label("删除", systemImage: "trash")
                }
                .tint(Color.danger)
                .disabled(deleteDisabled)
            }
    }
}

extension View {
    func lessonSwipe(
        controller: ClassController,
        ui: ClassUI,
        session: ClassSession,
        deleteTarget: Binding<ClassSession?>,
        resumeTarget: Binding<(session: ClassSession, mode: StudyMode)?>,
        gapTarget: Binding<ClassSession?>
    ) -> some View {
        modifier(LessonSwipeModifier(
            controller: controller,
            ui: ui,
            session: session,
            deleteTarget: deleteTarget,
            resumeTarget: resumeTarget,
            gapTarget: gapTarget
        ))
    }
}
