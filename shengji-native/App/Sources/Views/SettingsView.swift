import Security
import SJCore
import SwiftUI

// 设计稿 9「设置」。只有课前页右上角一个入口。右上角中性的 × 关闭，设置即时生效，没有「保存」这一步。
// 分组严格保持第 7 版 4 组（点名 / 上课 / 电脑 / 反馈问题），12-16 新增的次要开关收拢在二级页与对应分组内。

struct SettingsView: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI
    @Environment(\.dismiss) private var dismiss

    private var names: [String] { NameMatcher.parse(controller.settings.namesRaw) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        NamesView(controller: controller)
                    } label: {
                        LabeledContent("称呼", value: names.isEmpty ? "未设置" : names.joined(separator: "、"))
                    }
                    Toggle("叫到我时短震", isOn: Binding(
                        get: { controller.callHapticEnabled },
                        set: { controller.setCallHaptic($0) }
                    ))
                    Toggle("近似音匹配", isOn: Binding(
                        get: { controller.nameFuzzyEnabled },
                        set: { controller.setNameFuzzy($0) }
                    ))
                    .disabled(controller.isInClass)
                } header: {
                    Text("点名")
                } footer: {
                    Text("老师叫到这些称呼时自动弹出答案。近似音匹配仅在课前可改，且需要同一分句带叫人词。")
                }

                Section {
                    NavigationLink {
                        ScheduleListView(controller: controller)
                    } label: {
                        LabeledContent("课表", value: controller.availableCourses.isEmpty ? "未同步" : "\(controller.availableCourses.count) 门课")
                    }
                    Toggle("上课时用深色", isOn: $ui.darkWhileRecording)
                    StudyPlanButton(controller: controller, study: controller.study)
                    NavigationLink {
                        RecognitionSettingsView(controller: controller)
                    } label: {
                        LabeledContent("识别与拍屏", value: recognitionSummary)
                    }
                } header: {
                    Text("上课")
                } footer: {
                    Text("录音时整个 App 默认用深色，关掉后跟随系统。")
                }

                Section {
                    NavigationLink {
                        ConnectionView(controller: controller)
                    } label: {
                        LabeledContent("电脑", value: controller.health.ok ? "已连接" : "未连接")
                    }
                    Button {
                        Task { await controller.refreshRelayMetadata(showCompletionToast: true) }
                    } label: {
                        HStack {
                            Text("立即同步")
                            Spacer()
                            if controller.isSyncing { ProgressView() }
                        }
                    }
                    .disabled(controller.isSyncing)

                    SettingsCloudRows(controller: controller, study: controller.study)
                } header: {
                    Text("电脑与云端")
                } footer: {
                    if !controller.syncStatusText.isEmpty {
                        Text(controller.syncStatusText)
                    }
                }

                Section {
                    NavigationLink("反馈问题") {
                        DiagnosticsView(controller: controller)
                    }
                } footer: {
                    Text("版本 \(controller.appVersion)（\(controller.appBuild)）")
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭", systemImage: "xmark") { dismiss() }
                }
            }
        }
    }

    private var recognitionSummary: String {
        var parts: [String] = []
        if controller.answerPhotoEnabled { parts.append("附图") }
        if controller.textFocusEnabled { parts.append("筛选") }
        return parts.isEmpty ? "默认" : parts.joined(separator: " · ")
    }
}

// MARK: 识别与拍屏（收拢 12-16 次要开关，保持主设置页简洁）

private struct RecognitionSettingsView: View {
    @ObservedObject var controller: ClassController
    @State private var confirmAnswerPhoto = false

    var body: some View {
        Form {
            Section {
                Toggle("按题附上拍屏", isOn: Binding(
                    get: { controller.answerPhotoEnabled },
                    set: { on in
                        if on {
                            confirmAnswerPhoto = true
                        } else {
                            controller.setAnswerPhotoEnabled(false)
                        }
                    }
                ))
                .disabled(!controller.answerPhotoEnabled && !controller.canEnableAnswerPhoto)
                .alert("允许本节问答使用拍屏？", isPresented: $confirmAnswerPhoto) {
                    Button("允许本节使用") { controller.setAnswerPhotoEnabled(true) }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("提问或自动备答提到画面时，会将开启后新拍的照片压缩，经当前中转发给云端。可能增加用量。关闭后不再发送，已发内容无法撤回。")
                }
            } header: {
                Text("拍屏识图")
            } footer: {
                Text(controller.canEnableAnswerPhoto
                     ? "仅本节有效。照片 10 分钟内可用，换题需重拍。课后入库按原设置执行。"
                     : "需使用加密中转地址后才能开启。")
            }

            Section {
                Toggle("筛选课堂文本", isOn: Binding(
                    get: { controller.textFocusEnabled },
                    set: { controller.setTextFocus($0) }
                ))
                Toggle("本机识别音乐", isOn: Binding(
                    get: { controller.textFocusEnabled && controller.detectMusicEnabled },
                    set: { controller.setDetectMusic($0) }
                ))
                .disabled(!controller.textFocusEnabled)
            } header: {
                Text("课堂文本筛选")
            } footer: {
                Text("课前可改。只提示问答和提纲，原声、字幕和点名保持完整。")
            }
            .disabled(controller.isInClass)
        }
        .navigationTitle("识别与拍屏")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SettingsCloudRows: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var study: StudyHandoff

    var body: some View {
        if study.activeID != nil {
            StudyProgress(study: study)
        }
        if let url = StudySite(controller.settings.url)?.link(), !controller.settings.pass.isEmpty {
            Link(destination: url) {
                Label("打开网页版首页", systemImage: "arrow.up.right.square")
            }
            .disabled(controller.isInClass || study.activeID != nil)
        }
    }
}

// MARK: 称呼

private struct NamesView: View {
    @ObservedObject var controller: ClassController
    @State private var names: [String] = []
    @State private var adding = false
    @State private var draft = ""

    var body: some View {
        Form {
            Section {
                ForEach(names, id: \.self) { Text($0) }
                    .onDelete { offsets in
                        names.remove(atOffsets: offsets)
                        save()
                    }
                Button("添加称呼") {
                    draft = ""
                    adding = true
                }
            } footer: {
                Text("写上老师会怎么叫你，比如全名、「林同学」「小林」。一次可以输入多个，用顿号隔开。")
            }
        }
        .navigationTitle("称呼")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
        .onAppear { names = NameMatcher.parse(controller.settings.namesRaw) }
        .alert("添加称呼", isPresented: $adding) {
            TextField("称呼", text: $draft)
            Button("添加") {
                for n in NameMatcher.parse(draft) where !names.contains(n) { names.append(n) }
                save()
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func save() {
        controller.settings.namesRaw = names.joined(separator: "、")
        controller.saveSettings()
    }
}

// MARK: 课表

private struct ScheduleListView: View {
    @ObservedObject var controller: ClassController

    var body: some View {
        List {
            if !controller.todayOccurrences.isEmpty {
                Section("今天") {
                    ForEach(Array(controller.todayOccurrences.enumerated()), id: \.offset) { _, occ in
                        LabeledContent(displayCourseName(occ.summary),
                                       value: "\(hourMinute.string(from: occ.start))–\(hourMinute.string(from: occ.end))")
                    }
                }
            }
            Section {
                ForEach(controller.availableCourses, id: \.self) { Text(displayCourseName($0)) }
            } header: {
                Text("全部课程")
            } footer: {
                Text("课表从电脑同步。课程名末尾的班级、专业括号只在显示时去掉。")
            }
        }
        .overlay {
            if controller.availableCourses.isEmpty {
                ContentUnavailableView("还没有课表", systemImage: "calendar", description: Text("连上电脑后点「立即同步」。"))
            }
        }
        .navigationTitle("课表")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: 电脑（中转地址和口令）

private struct ConnectionView: View {
    @ObservedObject var controller: ClassController

    var body: some View {
        Form {
            Section {
                TextField("地址", text: $controller.settings.url)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .textContentType(.URL)
                SecureField("口令", text: $controller.settings.pass)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } footer: {
                if controller.isRunning {
                    Text("正在录音，下课后才能修改。")
                } else if controller.settingsSaveMessage.hasPrefix("保存失败") {
                    Text(controller.settingsSaveMessage).foregroundStyle(.red)
                } else if controller.health.ok {
                    Text(controller.health.version.isEmpty ? "已连接" : "已连接 · 电脑端 \(controller.health.version)")
                } else {
                    Text("填电脑端给出的地址和口令。")
                }
            }
            .disabled(controller.isRunning)

            Section {
                Button("连接") {
                    controller.saveSettings()
                    Task { await controller.refreshRelayMetadata(showCompletionToast: true) }
                }
                .disabled(controller.isRunning || controller.isSyncing)
            }
        }
        .navigationTitle("电脑")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: 反馈问题（诊断工具）

private struct DiagnosticsView: View {
    @ObservedObject var controller: ClassController

    @State private var expiration: Date? = Provision.expiration(at: Provision.bundledURL)
    @State private var keychainSteps: [KeychainProbe.Step] = []
    @State private var marker: (Date?, OSStatus) = (nil, errSecSuccess)
    @State private var notifyResult = ""

    var body: some View {
        Form {
            Section {
                if let url = controller.currentLogURL {
                    ShareLink(item: url) {
                        LabeledContent("发送运行日志", value: "\(controller.logLineCount) 条")
                    }
                } else {
                    Text("还没有运行日志").foregroundStyle(.secondary)
                }
            } footer: {
                Text("日志里是这节课的连接、录音和提问记录，用来排查问题。")
            }

            Section("签名与版本") {
                LabeledContent("签名", value: expiration.map { "\($0.formatted(.dateTime.month(.defaultDigits).day())) 到期" } ?? "未签名")
                LabeledContent("版本", value: "\(controller.appVersion)（\(controller.appBuild)）")
                LabeledContent("电量", value: controller.batteryReadingText)
            }

            Section("诊断工具") {
                Toggle("改用 .record（耗电对照）", isOn: $controller.settings.useRecordCategory)
                    .disabled(controller.isRunning)
                    .onChange(of: controller.settings.useRecordCategory) { _, _ in controller.saveSettings() }

                Button("检查钥匙串") {
                    keychainSteps = KeychainProbe.roundTrip()
                    marker = KeychainProbe.persistentMarker()
                }
                ForEach(keychainSteps, id: \.name) { s in
                    LabeledContent("钥匙串 · \(s.name)", value: s.ok ? "通过" : "失败 \(s.status)：\(KeychainProbe.message(s.status))")
                }
                if !keychainSteps.isEmpty {
                    LabeledContent("重开后还在", value: markerText)
                }

                Button("5 秒后发测试通知") {
                    Task { notifyResult = await TestNotifier.schedule() }
                }
                if !notifyResult.isEmpty {
                    Text(notifyResult).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("反馈问题")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var markerText: String {
        let (date, s) = marker
        if let date { return "在（首次 \(date.formatted(date: .abbreviated, time: .shortened))）" }
        if s == errSecSuccess { return "首次写入，重开后再查" }
        return "失败 \(s)：\(KeychainProbe.message(s))"
    }
}
