import SJCore
import SwiftUI

// 设计稿 1「课前」。
// 一屏一个主操作：开始录音（红色，红色只表示录音）。正常时安静：一切正常就不写状态，出问题才说话。
// 保留 12-16 期末复习入口（独立低噪分组）与上传中实时进度提示；下课后自动上传和云端工作台收拢在设置中。

struct PreClassView: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI
    let now: Date

    @State private var expiration: Date? = Provision.expiration(at: Provision.bundledURL)
    @State private var showCustomCourse = false
    @State private var draftCourse = ""
    @State private var starting = false

    private var subject: String {
        controller.settings.subject.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 和当前课名对上的课表时段
    private var occurrence: CourseOccurrence? {
        if let sug = controller.suggestedOccurrence,
           subject.isEmpty || courseKey(sug.summary) == courseKey(subject) {
            return sug
        }
        guard !subject.isEmpty else { return nil }
        return controller.todayOccurrences.first { courseKey($0.summary) == courseKey(subject) }
    }

    private var expiry: ExpiryStatus { ExpiryStatus.of(expiration: expiration, now: now) }

    var body: some View {
        List {
            if let bannerText = homeSaveBanner(controller.saveFailure, count: controller.unsavedSessions.count) {
                Section {
                    HStack(spacing: 12) {
                        Text(bannerText)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.red)
                        Spacer(minLength: 8)
                        Button {
                            controller.retrySave()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 34, height: 34)
                                .background(Color.red, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("重试保存")
                    }
                }
            }

            Section {
                if controller.isInClass {
                    inClassCard
                } else {
                    nowCard
                }
            }

            if let problem {
                Section { problemRow(problem) }
            }

            PreClassUploadBanner(study: controller.study)

            let others = otherClassesToday
            if !others.isEmpty {
                Section("今天其他课") {
                    ForEach(Array(others.enumerated()), id: \.offset) { _, occ in
                        todayRow(occ)
                    }
                }
            }

            if let last = controller.historySessions.first {
                Section("上节课 · \(relativeDayText(last.startedAt, now: now))") {
                    NavigationLink {
                        SessionDetailView(controller: controller, ui: ui, session: last)
                    } label: {
                        lastClassRow(last)
                    }
                }
            }

            // 期末复习入口先收起（2026-12）：课堂首页只放上课相关内容。
            // FinalsEntryRow 与期末复习代码、网页端和已有进度都保留，需要时把这一节加回来即可。
        }
        .listStyle(.insetGrouped)
        .navigationTitle("课堂")
        .navigationSubtitle(now.formatted(.dateTime.month(.defaultDigits).day().weekday(.wide).locale(Locale(identifier: "zh_CN"))))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("设置", systemImage: "gearshape") {
                    controller.modal = .settings
                }
            }
        }
        .navigationDestination(isPresented: $ui.showClass) {
            InClassView(controller: controller, ui: ui)
        }
        .alert("其他课程", isPresented: $showCustomCourse) {
            TextField("课程名", text: $draftCourse)
            Button("好") { controller.selectCourse(draftCourse) }
            Button("取消", role: .cancel) {}
        }
    }

    // MARK: 正在上

    private var nowCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let occ = occurrence {
                Text(occurrenceCaption(occ))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            courseMenu

            if let line = startHint {
                Text(line)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Button {
                starting = true
                Task {
                    await controller.startClass()
                    starting = false
                    if controller.isInClass { ui.showClass = true }
                }
            } label: {
                Label(starting ? "准备中…" : "开始录音", systemImage: "mic")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .tint(.red)
            .disabled(subject.isEmpty || starting)
            .padding(.top, 10)
        }
        .padding(.vertical, 6)
    }

    /// 课名，旁边的上下箭头用来换课
    private var courseMenu: some View {
        Menu {
            if !controller.todayOccurrences.isEmpty {
                Section("今天") {
                    ForEach(Array(controller.todayOccurrences.enumerated()), id: \.offset) { _, occ in
                        Button {
                            controller.selectCourse(occ.summary)
                        } label: {
                            Text(displayCourseName(occ.summary))
                            Text("\(hourMinute.string(from: occ.start))–\(hourMinute.string(from: occ.end))")
                        }
                    }
                }
            }
            let todayKeys = Set(controller.todayOccurrences.map { courseKey($0.summary) })
            let recent = controller.availableCourses.filter { !todayKeys.contains(courseKey($0)) }
            if !recent.isEmpty {
                Section("其他课") {
                    ForEach(recent, id: \.self) { name in
                        Button(displayCourseName(name)) { controller.selectCourse(name) }
                    }
                }
            }
            Button("其他课程…") {
                draftCourse = ""
                showCustomCourse = true
            }
        } label: {
            HStack(spacing: 5) {
                Text(subject.isEmpty ? "选一门课" : displayCourseName(subject))
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(subject.isEmpty ? .secondary : .primary)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .frame(minHeight: 44, alignment: .leading)
        }
        .accessibilityLabel(subject.isEmpty ? "选一门课" : "\(displayCourseName(subject))，更换课程")
    }

    private func occurrenceCaption(_ occ: CourseOccurrence) -> String {
        let span = "\(hourMinute.string(from: occ.start))–\(hourMinute.string(from: occ.end))"
        return (occ.start <= now && now < occ.end) ? "正在上 · \(span)" : "下一节 · \(span)"
    }

    /// 「已开课 12 分钟，还没开始录音」——明确写出还没录
    private var startHint: String? {
        guard let occ = occurrence else { return nil }
        if occ.start <= now && now < occ.end {
            let mins = max(1, Int(now.timeIntervalSince(occ.start) / 60))
            return "已开课 \(mins) 分钟，还没开始录音"
        }
        let mins = Int(occ.start.timeIntervalSince(now) / 60)
        if mins > 0 && mins <= 180 { return "\(mins) 分钟后上课" }
        return nil
    }

    // MARK: 正在录（收起了上课页，或上次没下课）

    /// 首页大卡片：录音状态、课名；到下课时间时显示倒计时和延长；录音中断时红字、细红框、蓝色「继续录音」
    private var inClassCard: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let remain = ui.endRemaining(now: ctx.date)
            let stopped = controller.recordingStopped
            VStack(alignment: .leading, spacing: 4) {
                Label {
                    Text(controller.recordingSubtitle).monospacedDigit()
                } icon: {
                    Image(systemName: "waveform")
                        .foregroundStyle(controller.isPaused ? Color.secondary : Color.red)
                }
                .font(.footnote.weight(stopped ? .semibold : .regular))
                .foregroundStyle(stopped ? Color.red : Color.primary.opacity(0.7))

                Text(controller.displayTitle)
                    .font(.title2.weight(.semibold))
                    .lineLimit(1)
                    .frame(minHeight: 44, alignment: .leading)

                if let remain {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(remain == 0 && ui.photoBusySince != nil ? "正在保存照片" : "\(remain) 秒后停止并保存")
                                .font(.headline.monospacedDigit())
                            if let label = ui.classEndLabel(for: controller) {
                                Text(label)
                                    .font(.footnote)
                                    .foregroundStyle(Color.primary.opacity(0.7))
                            }
                        }
                        Spacer(minLength: 8)
                        Button("延长 10 分钟") {
                            let newEnd = ui.extendClass(controller)
                            controller.showToast("已延长到 \(hourMinute.string(from: newEnd))")
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .fontWeight(.semibold)
                    }
                    .padding(12)
                    .background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 14))
                    .padding(.top, 4)
                }

                HStack(spacing: 10) {
                    if controller.isPaused {
                        Button {
                            Task { await controller.resumeClass() }
                        } label: {
                            Text("继续录音")
                                .font(.headline)
                                .frame(maxWidth: .infinity, minHeight: 34)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(controller.statusText == "恢复中")
                    }
                    Button {
                        ui.showClass = true
                    } label: {
                        Text("回到上课页")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 34)
                    }
                    .buttonStyle(.bordered)
                }
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .padding(.top, 10)
            }
            .padding(.vertical, 6)
        }
        .listRowBackground(
            RoundedRectangle(cornerRadius: 26)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
                .overlay {
                    if controller.recordingStopped {
                        RoundedRectangle(cornerRadius: 26).strokeBorder(Color.red.opacity(0.5), lineWidth: 1)
                    }
                }
        )
    }

    // MARK: 出问题才出现的一行

    private struct Problem {
        let text: String
        var action: String? = nil
        var perform: () -> Void = {}
    }

    private var problem: Problem? {
        if !controller.errorText.isEmpty {
            return Problem(text: controller.errorText, action: controller.micDenied ? "去设置" : nil) {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
        }
        if expiry.showsRedBanner {
            return Problem(text: expiryText + "，连上电脑所在的 Wi-Fi 后会自动续签")
        }
        if controller.settings.url.isEmpty || controller.settings.pass.isEmpty {
            return Problem(text: "还没设置中转服务器，字幕和答案用不了", action: "去设置") {
                controller.modal = .settings
            }
        }
        return nil
    }

    private func problemRow(_ p: Problem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(p.text)
                .font(.subheadline)
                .foregroundStyle(.red)
            Spacer(minLength: 8)
            if let action = p.action {
                Button(action, action: p.perform)
                    .font(.subheadline.weight(.semibold))
            }
        }
    }

    private var expiryText: String {
        switch expiry {
        case .expired:
            return "签名已过期"
        case .soon(let secondsLeft):
            let hours = Int(secondsLeft / 3600)
            if hours >= 24 { return "签名还剩 \(max(1, Int((secondsLeft / 86_400).rounded(.up)))) 天" }
            if hours >= 1 { return "签名还剩 \(hours) 小时" }
            return "签名还剩 \(max(1, Int(secondsLeft / 60))) 分钟"
        default:
            return expiry.text
        }
    }

    // MARK: 今天其他课

    private var otherClassesToday: [CourseOccurrence] {
        controller.todayOccurrences.filter { occ in
            guard let cur = occurrence else { return true }
            return !(occ.start == cur.start && courseKey(occ.summary) == courseKey(cur.summary))
        }
    }

    /// 今天这门课已经录过的那一节
    private func recorded(_ occ: CourseOccurrence) -> ClassSession? {
        controller.historySessions.first {
            Calendar.current.isDate($0.startedAt, inSameDayAs: occ.start)
                && courseKey($0.title) == courseKey(occ.summary)
        }
    }

    @ViewBuilder
    private func todayRow(_ occ: CourseOccurrence) -> some View {
        let row = HStack(spacing: 12) {
            Text(hourMinute.string(from: occ.start))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 48, alignment: .leading)
            Text(displayCourseName(occ.summary))
                .lineLimit(1)
            Spacer(minLength: 8)
            if let s = recorded(occ) {
                Text("已录 \(durationText(recordingLength(of: s)))")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        if let s = recorded(occ) {
            NavigationLink {
                SessionDetailView(controller: controller, ui: ui, session: s)
            } label: { row }
        } else {
            Button {
                controller.selectCourse(occ.summary)
            } label: { row.contentShape(.rect) }
            .tint(.primary)
        }
    }

    // MARK: 上节课

    private func lastClassRow(_ s: ClassSession) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(displayCourseName(s.title.isEmpty ? "未命名的课" : s.title))
            if let q = controller.rollcallMarks(in: s).last?.question, !q.isEmpty {
                Label {
                    Text(q).lineLimit(1)
                } icon: {
                    Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .accessibilityLabel("被点名：\(q)")
            } else {
                Text(controller.summaryLine(for: s))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }
}

/// 仅在后台正在交接上传课次时安静呈现进度，不上传时不占任何空间。
private struct PreClassUploadBanner: View {
    @ObservedObject var study: StudyHandoff

    var body: some View {
        if study.activeID != nil {
            Section {
                StudyProgress(study: study)
            }
        }
    }
}
