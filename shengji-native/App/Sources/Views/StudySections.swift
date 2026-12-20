import SJCore
import SwiftUI

extension StudyMode {
    var controlTitle: String {
        switch self {
        case .local: return "仅存本机"
        case .archive: return "保存记录"
        case .asr: return "精转"
        case .full: return "精转并整理"
        }
    }
}

/// 下课后自动上传偏好行：统一为第 7 版原生设置行样式，启用自动上传前必须经过显式二次确认。
struct StudyPlanButton: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var study: StudyHandoff
    @State private var choosing = false
    @State private var requested: StudyMode?

    private var address: String { controller.settings.url }
    private var selected: StudyMode { study.selection(for: address) }

    var body: some View {
        Button {
            requested = nil
            choosing = true
        } label: {
            // 和其他设置行一样在右边带 “›”（这一行弹出选择页，不是 NavigationLink，箭头要自己画）
            LabeledContent("下课后处理") {
                HStack(spacing: 6) {
                    Text(selected.controlTitle)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color(uiColor: .tertiaryLabel))
                        .accessibilityHidden(true)
                }
            }
        }
        .tint(.primary)
        .disabled(controller.isInClass)
        .accessibilityLabel("下课后处理方式，\(selected.title)")
        .accessibilityHint("更改以后每节课的处理方式")
        .sheet(isPresented: $choosing) {
            if let mode = requested {
                UploadConfirmation(mode: mode, quantity: "每次 1 节课", automatic: true) {
                    guard !controller.isInClass else { return }
                    study.select(mode, address: address)
                }
            } else {
                NavigationStack {
                    List {
                        Section {
                            ForEach(StudyMode.allCases) { mode in
                                Button {
                                    if mode == .local {
                                        study.select(.local, address: address)
                                        choosing = false
                                    } else if mode == selected {
                                        choosing = false
                                    } else {
                                        requested = mode
                                    }
                                } label: {
                                    HStack(spacing: 12) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            // 按钮里的 .primary 会解析成强调色（蓝），选项文字用固定的系统文字颜色
                                            Text(mode.title)
                                                .foregroundStyle(Color.primary)
                                            Text(mode.detail)
                                                .font(.footnote)
                                                .foregroundStyle(Color.secondary)
                                        }
                                        Spacer(minLength: 8)
                                        if mode == selected {
                                            Image(systemName: "checkmark")
                                                .font(.body.weight(.semibold))
                                                .foregroundStyle(.tint)
                                        }
                                    }
                                    .padding(.vertical, 2)
                                }
                                .disabled(mode != .local && (StudySite(address) == nil || controller.settings.pass.isEmpty))
                                .accessibilityAddTraits(mode == selected ? .isSelected : [])
                            }
                        } header: {
                            Text("下课后自动处理")
                        } footer: {
                            Text("选择自动上传后，每节课「下课并保存」都会按所选方式交接给云端工作台。")
                        }
                    }
                    .listStyle(.insetGrouped)
                    .navigationTitle("下课后处理")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("关闭", systemImage: "xmark") { choosing = false }
                        }
                    }
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
        }
    }
}

struct StudyPlanSection: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var study: StudyHandoff
    var showsPlan = true
    private var address: String { controller.settings.url }

    var body: some View {
        Section {
            if showsPlan {
                StudyPlanButton(controller: controller, study: study)
            }
            if study.activeID != nil {
                StudyProgress(study: study)
            }
            if let url = StudySite(address)?.link(), !controller.settings.pass.isEmpty {
                Link(destination: url) {
                    Label("打开网页版首页", systemImage: "arrow.up.right.square")
                }
                .disabled(controller.isInClass || study.activeID != nil)
            } else {
                Label("请先在设置中配置电脑与云端", systemImage: "icloud.slash")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct StudyProgress: View {
    @ObservedObject var study: StudyHandoff

    var body: some View {
        HStack(spacing: 8) {
            if let fraction = study.fraction {
                ZStack {
                    Circle().stroke(Color.secondary.opacity(0.25), lineWidth: 2.5)
                    Circle().trim(from: 0, to: CGFloat(min(1, max(0, fraction))))
                        .stroke(Color.accentColor, lineWidth: 2.5)
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
            } else {
                ProgressView().controlSize(.small)
            }
            Text(study.progress)
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("上传时请保持前台")
    }
}

/// 详情页 ··· 菜单唤起的上传确认壳：顶部可选显示上次失败原因，未传完时提供“换一种方式”。
struct LessonUploadConfirmSheet: View {
    @ObservedObject var controller: ClassController
    let session: ClassSession
    let initialMode: StudyMode
    let lastError: String?
    let isUnfinished: Bool

    @State private var selectedMode: StudyMode
    @State private var choosingMode = false
    @Environment(\.dismiss) private var dismiss

    init(
        controller: ClassController,
        session: ClassSession,
        initialMode: StudyMode,
        lastError: String? = nil,
        isUnfinished: Bool = false
    ) {
        self.controller = controller
        self.session = session
        self.initialMode = initialMode
        self.lastError = lastError
        self.isUnfinished = isUnfinished
        _selectedMode = State(initialValue: initialMode)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let lastError, !lastError.isEmpty {
                Text(lastError)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.danger)
                    .padding(.horizontal, 24)
                    .padding(.top, 16)
            }
            if isUnfinished && !choosingMode {
                Button("换一种方式") {
                    choosingMode = true
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 24)
                .padding(.top, 8)
            }

            if choosingMode {
                List {
                    ForEach(StudyMode.allCases.filter { $0 != .local }) { mode in
                        Button {
                            selectedMode = mode
                            choosingMode = false
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(mode.title).foregroundStyle(Color.primary)
                                Text(mode.detail).font(.footnote).foregroundStyle(Color.secondary)
                            }
                        }
                        .disabled(mode.paid && session.parts.isEmpty)
                    }
                }
            } else {
                UploadConfirmation(
                    mode: selectedMode,
                    quantity: "1 节课 · " + durationText(recordingLength(of: session))
                ) {
                    if controller.isInClass {
                        controller.showToast("正在上课，下课后再上传")
                        return
                    }
                    if controller.statusText == "准备中" {
                        controller.showToast("正在准备录音，稍后再上传")
                        return
                    }
                    if controller.study.activeID != nil {
                        controller.showToast("正在上传另一节课，完成后再试")
                        return
                    }
                    guard let latest = controller.historySessions.first(where: { $0.id == session.id }) else {
                        controller.showToast("找不到这节课")
                        return
                    }
                    controller.shareWithStudy(latest, mode: selectedMode)
                }
            }
        }
    }
}

/// 课程详情页底部的云端交接区块：统一第 7 版系统样式，保留全部上传、续传与网页端跳转能力。
struct StudyArchiveSection: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var study: StudyHandoff
    let session: ClassSession
    @State private var requested: StudyMode?

    private var address: String { controller.settings.url }
    private var receipt: StudyHandoff.Receipt? { study.receipt(session.id, address: address) }
    private var site: StudySite? { StudySite(address) }
    private var blocked: Bool { controller.isInClass || study.activeID != nil || controller.statusText == "准备中" }

    var body: some View {
        Section("云端交接") {
            if study.activeID == session.id {
                StudyProgress(study: study)
            } else if let receipt, !receipt.courseID.isEmpty {
                Label("已上传 · \(receipt.mode.controlTitle)", systemImage: "checkmark.icloud")
                    .foregroundStyle(.secondary)
            } else if site == nil || controller.settings.pass.isEmpty {
                Button("先连接电脑与云端") { controller.modal = .settings }
            } else {
                if let issue = study.issue(session.id, address: address) {
                    Label(issue, systemImage: "exclamationmark.circle")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
                if let receipt {
                    Button {
                        requested = receipt.mode
                    } label: {
                        Label("续传（\(receipt.mode.controlTitle)）", systemImage: "arrow.clockwise")
                    }
                    .disabled(blocked)
                }
                Menu {
                    ForEach(StudyMode.allCases.filter { $0 != .local }) { mode in
                        Button(mode.title) { requested = mode }
                            .disabled(mode.paid && session.parts.isEmpty)
                    }
                } label: {
                    Label(receipt == nil ? "上传到云端工作台" : "换一种方式上传", systemImage: "icloud.and.arrow.up")
                }
                .disabled(blocked)
            }

            if let url = site?.link(receipt?.courseID ?? "") {
                Link(destination: url) {
                    Label((receipt?.courseID ?? "").isEmpty ? "打开网页版首页" : "在网页版打开本节",
                          systemImage: "arrow.up.right.square")
                }
                .disabled(blocked)
            }
        }
        .sheet(item: $requested) { mode in
            UploadConfirmation(mode: mode, quantity: "1 节课 · " + durationText(recordingLength(of: session))) {
                guard !blocked else { return }
                controller.shareWithStudy(session, mode: mode)
            }
        }
    }
}
