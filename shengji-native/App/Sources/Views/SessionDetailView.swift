import QuickLook
import SJCore
import SwiftUI
import UIKit

/// 课节详情页：正常档书色底色（从深档 0.3s 变来）、日期圆圈、米白纸卡（四页切换 + 顶部播放条）、··· 完整菜单。
struct SessionDetailView: View {
    /// 一条更正在课上的第几秒（按出题时刻减开课时刻）
    static func fixElapsed(_ fix: OutlineFix, in session: ClassSession) -> Int {
        let t0 = Int64((session.startedAt.timeIntervalSince1970 * 1000).rounded())
        return max(0, Int((fix.atMs - t0) / 1000))
    }

    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI
    private let initial: ClassSession
    var demoOpenFileMenu: Bool = false

    @State private var activeID: String
    @State private var detailID = UUID()
    @State private var backdropTier: BackdropTier = .deep
    @State private var paperEntered = false
    @State private var selectedTab: LessonPaperTab = .outline
    @State private var visitedTabs: Set<LessonPaperTab> = [.outline]
    @State private var hasPlayedOnce = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var player = SessionPlayer()

    @State private var photoURLs: [URL] = []
    @State private var transcriptText = ""
    @State private var previewURL: URL? = nil
    @State private var confirmDelete = false
    @State private var showRename = false
    @State private var draftName = ""
    private struct CircleCache {
        var siblings: [ClassSession] = []
        var dayCounts: [String: Int] = [:]
        var next: CourseOccurrence? = nil
    }

    @State private var cachedTermCourses: [String] = []
    @State private var lastTermCoursesKey: String = ""
    @State private var cachedCircles = CircleCache()
    @State private var lastCirclesKey: String = ""
    @State private var barHeight: CGFloat = 0
    @State private var showFileSheet = false
    @State private var uploadRequest: (mode: StudyMode, isUnfinished: Bool, lastError: String?)? = nil
    @State private var showGaps = false

    @State private var exporting = false
    @State private var exportError = ""
    @State private var sharePayload: ExportPayload? = nil
    @State private var pendingCleanup: ExportPayload? = nil

    init(controller: ClassController, ui: ClassUI, session: ClassSession, demoOpenFileMenu: Bool = false) {
        self.controller = controller
        self.ui = ui
        self.initial = session
        self.demoOpenFileMenu = demoOpenFileMenu
        _activeID = State(initialValue: session.id)
    }

    private var session: ClassSession {
        controller.historySessions.first(where: { $0.id == activeID }) ?? initial
    }

    private var isTemp: Bool {
        let t = session.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty || isTempLessonTitle(t)
    }

    private var courseDisplayTitle: String {
        isTemp ? "临时笔记" : displayCourseName(session.title)
    }

    private var bookColor: RGB {
        isTemp ? kraftBook : CourseArtStore.shared.color(for: session.title)
    }

    private var blockColor: RGB {
        BookPalette(book: bookColor).block
    }

    private var recordingNow: Bool { controller.isRunning || controller.audioRunning }
    private var preparingNow: Bool { controller.statusText == "准备中" || controller.statusText == "恢复中" }
    private var hasGaps: Bool { !StudyGapAudio.gaps(in: session).isEmpty }

    private var slots: [ScheduleSlot] { ui.effectiveSlots(controller) }
    private var effFrom: Date? { ui.effectiveScheduleStart(controller) }
    private var thisSemester: Semester { Semester(containing: session.startedAt) }

    private func circleDayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }

    private var circlesKey: String {
        "\(controller.historyVersion)|\(activeID)|\(scheduleCacheKey(slots, effectiveFrom: effFrom))|\(circleDayKey(Date()))|\(TimeZone.current.identifier)"
    }

    private func computeCircleCache() -> CircleCache {
        let targetKey = courseKey(session.title)
        let list = controller.historySessions.filter { s in
            guard s.ended, Semester(containing: s.startedAt) == thisSemester else { return false }
            if isTemp {
                let t = s.title.trimmingCharacters(in: .whitespacesAndNewlines)
                return t.isEmpty || isTempLessonTitle(t)
            }
            return courseKey(s.title) == targetKey
        }.sorted { a, b in
            if a.startedAt != b.startedAt { return a.startedAt < b.startedAt }
            return a.id < b.id
        }

        let cal = Calendar.current
        var counts: [String: Int] = [:]
        for s in list {
            counts[circleDayKey(s.startedAt, calendar: cal), default: 0] += 1
        }

        var nextOcc: CourseOccurrence? = nil
        if !isTemp {
            let today = Date()
            for offset in 1...30 {
                guard let day = cal.date(byAdding: .day, value: offset, to: today) else { continue }
                let blocks = mergeBackToBack(slotsToday(slots, now: day, calendar: cal))
                if let hit = blocks.first(where: { courseKey($0.summary) == targetKey }) {
                    nextOcc = hit
                    break
                }
            }
        }
        return CircleCache(siblings: list, dayCounts: counts, next: nextOcc)
    }

    private var circleData: CircleCache {
        if lastCirclesKey == circlesKey { return cachedCircles }
        return computeCircleCache()
    }

    private func refreshCirclesCache() {
        let key = circlesKey
        guard lastCirclesKey != key else { return }
        cachedCircles = computeCircleCache()
        lastCirclesKey = key
    }

    private var termCoursesKey: String {
        "\(controller.historyVersion)|\(scheduleCacheKey(slots, effectiveFrom: effFrom))|\(minuteDayKey(Date()))"
    }

    private var currentTermCourseNames: [String] {
        if lastTermCoursesKey == termCoursesKey { return cachedTermCourses }
        let shelf = buildShelf(slots: slots, effectiveFrom: effFrom, sessions: controller.historySessions, now: Date(), isTemp: isTempLessonTitle)
        return shelf.terms.first(where: { $0.semester == shelf.current })?.courses.map(\.title) ?? []
    }

    private func refreshTermCoursesCache() {
        let key = termCoursesKey
        guard lastTermCoursesKey != key else { return }
        let shelf = buildShelf(slots: slots, effectiveFrom: effFrom, sessions: controller.historySessions, now: Date(), isTemp: isTempLessonTitle)
        cachedTermCourses = shelf.terms.first(where: { $0.semester == shelf.current })?.courses.map(\.title) ?? []
        lastTermCoursesKey = key
    }

    private var markers: [PlayerMarker] {
        session.marks.compactMap { m in
            if m.kind == "photo" {
                return PlayerMarker(id: m.id, seconds: recordingOffset(of: m, in: session, skipping: player.skippedFiles), kind: .photo)
            }
            if isRealMark(m), m.error.isEmpty, !(m.name ?? "").isEmpty {
                return PlayerMarker(id: m.id, seconds: recordingOffset(of: m, in: session, skipping: player.skippedFiles), kind: .rollcall)
            }
            return nil
        }
    }

    private var paperBottomInset: CGFloat {
        controller.isInClass ? 8 : 26
    }

    var body: some View {
        ZStack(alignment: .top) {
            BookBackdropView(book: bookColor, tier: backdropTier)
                .ignoresSafeArea()

            GeometryReader { geo in
                VStack(alignment: .leading, spacing: 0) {
                    // 顶栏 ‹ 和 ···
                    HStack {
                        GlassIcon(systemImage: "chevron.left", label: "返回") {
                            dismiss()
                        }
                        Spacer()
                        moreMenu
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 4)

                    // 课名
                    Text(courseDisplayTitle)
                        .font(.system(size: 31, weight: .bold, design: .serif))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .padding(.leading, 24)
                        .padding(.trailing, 20)
                        .padding(.top, 10)

                    // 日期圆圈（72，间距 9，左 20，上距 13）
                    dateCircles
                        .padding(.top, 13)

                    Spacer(minLength: 14)

                    // 米白纸卡：录音时距录音条顶 8pt（由 safeAreaInset 推高），平时距屏幕底 26pt
                    let bottomPad = controller.isInClass
                        ? (barHeight > 0 ? 8 : 102)
                        : max(8, paperBottomInset - geo.safeAreaInsets.bottom)
                    paperCard
                        .environment(\.colorScheme, .light)
                        .padding(.horizontal, 16)
                        .padding(.bottom, bottomPad)
                        .offset(y: reduceMotion ? 0 : (paperEntered ? 0 : 28))
                        .opacity(paperEntered ? 1.0 : 0.72)
                }
            }
            // 演示模式 lessonTemp：在右上角 ··· 下方模拟真实菜单位置
            if demoOpenFileMenu {
                VStack(alignment: .leading, spacing: 0) {
                    Text("归到课程")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.sub)
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                        .padding(.bottom, 6)
                    ForEach(currentTermCourseNames, id: \.self) { name in
                        Divider()
                        Text(displayCourseName(name))
                            .font(.system(size: 16))
                            .foregroundStyle(Color.ink)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                    }
                    Divider()
                    Text("不归课")
                        .font(.system(size: 16))
                        .foregroundStyle(Color.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)
                }
                .frame(width: 220)
                .background(Color.paper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .shadow(color: .black.opacity(0.22), radius: 18, x: 0, y: 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(.top, 54)
                .padding(.trailing, 20)
                .allowsHitTesting(false)
            }
        }
        .bookPageChrome()
        .toolbar(.hidden, for: .tabBar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if controller.isInClass {
                ClassBarView(
                    controller: controller,
                    ui: ui,
                    place: .classPage,
                    onCenterTap: { ui.showClass = true },
                    onRetrySave: { controller.retrySave() }
                )
                .shadow(color: .black.opacity(0.32), radius: 10, x: 0, y: 8)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                    barHeight = h
                }
            }
        }
        .onAppear {
            refreshTermCoursesCache()
            refreshCirclesCache()
            ui.visibleLessonDetails.insert(detailID)
            if DemoScene.fromLaunch == .lessonPlaying {
                hasPlayedOnce = true
            }
            if reduceMotion {
                backdropTier = .normal
                withAnimation(.easeInOut(duration: 0.2)) { paperEntered = true }
            } else {
                withAnimation(.easeInOut(duration: 0.3)) { backdropTier = .normal }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.9)) {
                        paperEntered = true
                    }
                }
            }
        }
        .task(id: activeID) {
            visitedTabs = [selectedTab]
            reloadSessionAssets()
            if DemoScene.fromLaunch == .lessonPlaying {
                hasPlayedOnce = true
                player.seek(to: 25)
            }
        }
        .onChange(of: selectedTab) { _, tab in
            visitedTabs.insert(tab)
        }
        .onChange(of: termCoursesKey) { _, _ in
            refreshTermCoursesCache()
        }
        .onChange(of: circlesKey) { _, _ in
            refreshCirclesCache()
        }
        .onChange(of: [recordingNow, controller.settings.useRecordCategory, preparingNow], initial: true) { _, state in
            player.setRecording(state[0], recordOnly: state[1], preparing: state[2])
        }
        .onDisappear {
            ui.visibleLessonDetails.remove(detailID)
            if !showGaps {
                player.pause()
            }
        }
        .navigationDestination(isPresented: $showGaps) {
            StudyGapView(controller: controller, study: controller.study, session: session)
                .onDisappear { player.pause() }
        }
        .quickLookPreview($previewURL, in: photoURLs)
        .sheet(item: $sharePayload, onDismiss: {
            pendingCleanup?.cleanup()
            pendingCleanup = nil
        }) { payload in
            ShareSheet(items: payload.items) {
                payload.cleanup()
                if pendingCleanup?.id == payload.id { pendingCleanup = nil }
                if sharePayload?.id == payload.id { sharePayload = nil }
            }
        }
        .sheet(isPresented: Binding(
            get: { uploadRequest != nil },
            set: { if !$0 { uploadRequest = nil } }
        )) {
            if let req = uploadRequest {
                LessonUploadConfirmSheet(
                    controller: controller,
                    session: session,
                    initialMode: req.mode,
                    lastError: req.lastError,
                    isUnfinished: req.isUnfinished
                )
            }
        }
        .alert("改名", isPresented: $showRename) {
            TextField("留空恢复默认名", text: $draftName)
            Button("保存") {
                controller.renameLesson(session, to: draftName)
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("归到课程", isPresented: $showFileSheet, titleVisibility: .visible) {
            ForEach(currentTermCourseNames, id: \.self) { course in
                Button(displayCourseName(course)) {
                    handleFile(to: course)
                }
            }
            Button("不归课") {
                handleFile(to: nil)
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("永久删除这节课？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if controller.deleteHistorySession(session) {
                    player.unload()
                    dismiss()
                }
            }
            Button("取消", role: .cancel) {}
        }
        .trackExtraSheet(ui, id: "detail.upload.\(detailID)", active: uploadRequest != nil) { uploadRequest = nil }
        .trackExtraSheet(ui, id: "detail.rename.\(detailID)", active: showRename) { showRename = false }
        .trackExtraSheet(ui, id: "detail.file.\(detailID)", active: showFileSheet) { showFileSheet = false }
        .trackExtraSheet(ui, id: "detail.delete.\(detailID)", active: confirmDelete) { confirmDelete = false }
        .trackExtraSheet(ui, id: "detail.preview.\(detailID)", active: previewURL != nil) { previewURL = nil }
        .trackExtraSheet(ui, id: "detail.share.\(detailID)", active: sharePayload != nil) { sharePayload = nil }
    }

    // MARK: - 日期圆圈

    private var dateCircles: some View {
        let data = circleData
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 9) {
                    ForEach(data.siblings) { s in
                        let selected = s.id == activeID
                        Button {
                            guard s.id != activeID else { return }
                            player.pause()
                            selectedTab = .outline
                            hasPlayedOnce = false
                            activeID = s.id
                        } label: {
                            circleLabel(date: s.startedAt, selected: selected, sameDayCount: data.dayCounts[circleDayKey(s.startedAt)] ?? 0, faded: false)
                        }
                        .buttonStyle(.plain)
                        .id(s.id)
                    }
                    if let next = data.next {
                        circleLabel(date: next.start, selected: false, sameDayCount: 0, faded: true)
                    }
                }
                .padding(.horizontal, 20)
            }
            .onAppear {
                proxy.scrollTo(activeID, anchor: .center)
            }
        }
    }

    private func circleLabel(date: Date, selected: Bool, sameDayCount: Int, faded: Bool) -> some View {
        let cal = Calendar.current
        let c = cal.dateComponents([.month, .day, .hour, .minute, .weekday], from: date)
        let wdNames = ["", "周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        let thirdLine = sameDayCount >= 2
            ? String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
            : ((1...7).contains(c.weekday ?? 0) ? wdNames[c.weekday!] : "")
        let accent = Color(rgb: blockColor)

        return VStack(spacing: 0) {
            Text("\(c.month ?? 1) 月")
                .font(.system(size: 12))
                .foregroundStyle(selected ? accent : .white)
            Text("\(c.day ?? 1)")
                .font(.system(size: 22, weight: .bold).monospacedDigit())
                .foregroundStyle(selected ? Color.ink : .white)
            Text(thirdLine)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(selected ? accent : .white)
        }
        .frame(width: 72, height: 72)
        .background(selected ? Color.paper : Color.black.opacity(0.28), in: Circle())
        .opacity(faded ? 0.35 : 1.0)
    }

    // MARK: - 纸卡

    private var paperCard: some View {
        let shadowColor = Color(rgb: blockColor.scaled(0.35)).opacity(0.30)
        return VStack(spacing: 0) {
            LessonPlayerBar(
                player: player,
                session: session,
                blockColor: blockColor,
                markers: markers,
                hasPlayedOnce: $hasPlayedOnce,
                onReload: {
                    player.reload(sessionId: session.id, urls: controller.audioURLs(for: session))
                }
            )

            ZStack(alignment: .bottom) {
                ZStack {
                    if visitedTabs.contains(.outline) {
                        LessonOutlinePage(session: session, player: player, blockColor: blockColor) { sec in
                            if player.canPlay { hasPlayedOnce = true }
                            player.seek(to: Double(sec))
                            if player.canPlay && !player.isPlaying { player.togglePlay() }
                        }
                        .id("\(activeID)-outline")
                        .opacity(selectedTab == .outline ? 1 : 0)
                        .allowsHitTesting(selectedTab == .outline)
                        .accessibilityHidden(selectedTab != .outline)
                    }
                    if visitedTabs.contains(.transcript) {
                        LessonTranscriptPage(text: transcriptText)
                            .id("\(activeID)-transcript")
                            .opacity(selectedTab == .transcript ? 1 : 0)
                            .allowsHitTesting(selectedTab == .transcript)
                            .accessibilityHidden(selectedTab != .transcript)
                    }
                    if visitedTabs.contains(.qa) {
                        LessonQAPage(controller: controller, player: player, session: session, blockColor: blockColor) { sec in
                            if player.canPlay { hasPlayedOnce = true }
                            player.seek(to: Double(sec))
                            if player.canPlay && !player.isPlaying { player.togglePlay() }
                        }
                        .id("\(activeID)-qa")
                        .opacity(selectedTab == .qa ? 1 : 0)
                        .allowsHitTesting(selectedTab == .qa)
                        .accessibilityHidden(selectedTab != .qa)
                    }
                    if visitedTabs.contains(.photos) {
                        LessonPhotosPage(session: session, player: player, photoURLs: photoURLs) { url in
                            previewURL = url
                        }
                        .id("\(activeID)-photos")
                        .opacity(selectedTab == .photos ? 1 : 0)
                        .allowsHitTesting(selectedTab == .photos)
                        .accessibilityHidden(selectedTab != .photos)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // 底部淡出遮罩，避免文字硬截在切换条后
                LinearGradient(
                    colors: [Color(rgb: RGB(r: 0xF4, g: 0xF1, b: 0xEA)).opacity(0), Color(rgb: RGB(r: 0xF4, g: 0xF1, b: 0xEA))],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 82)
                .allowsHitTesting(false)

                LessonPaperSwitcher(selected: $selectedTab, blockColor: blockColor)
            }
        }
        .background(
            LinearGradient(
                colors: [Color.paper, Color(rgb: RGB(r: 0xF4, g: 0xF1, b: 0xEA))],
                startPoint: .top,
                endPoint: .bottom
            ),
            in: RoundedRectangle(cornerRadius: 28, style: .continuous)
        )
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .shadow(color: shadowColor, radius: 14, x: 0, y: 10)
    }

    // MARK: - ··· 菜单（1 改名 / 2 归到课程 / 3 暂停段补录 / 4 上传 / 5 导出 / 6 删除）

    private var moreMenu: some View {
        let address = controller.settings.url
        let receipt = controller.study.receipt(session.id, address: address)
        let site = StudySite(address)
        let blocked = controller.isInClass || controller.study.activeID != nil || controller.statusText == "准备中"
        let canFile = isTemp && !controller.study.hasAnyUploadRecord(session.id)
        let unfinishedMap = ui.effectiveUnfinished(controller)

        return Menu {
            // 1. 改名
            Button("改名", systemImage: "pencil") {
                draftName = session.displayName ?? lessonName(session)
                showRename = true
            }

            // 2. 归到课程
            if canFile {
                Menu("归到课程", systemImage: "folder") {
                    ForEach(currentTermCourseNames, id: \.self) { course in
                        Button(displayCourseName(course)) {
                            handleFile(to: course)
                        }
                    }
                    Button("不归课") {
                        handleFile(to: nil)
                    }
                }
            }

            // 3. 暂停段补录
            if hasGaps {
                Button("暂停段补录", systemImage: "waveform.badge.plus") {
                    player.pause()
                    showGaps = true
                }
                .disabled(controller.isInClass || controller.audioRunning || controller.statusText == "准备中")
            }

            // 4. 上传
            if controller.study.activeID == session.id {
                StudyUploadProgressLabel(study: controller.study)
            } else if let receipt, !receipt.courseID.isEmpty, let url = site?.link(receipt.courseID) {
                if let isMix = unfinishedMap[session.id], !controller.settings.pass.isEmpty {
                    resumeUploadButton(isMix: isMix, receipt: receipt, address: address, blocked: blocked)
                }
                Link(destination: url) {
                    Label("在网页打开", systemImage: "arrow.up.right.square")
                }
            } else if site == nil || controller.settings.pass.isEmpty {
                Button("没设置中转", systemImage: "icloud.slash") {
                    controller.modal = .settings
                }
            } else if let isMix = unfinishedMap[session.id] {
                resumeUploadButton(isMix: isMix, receipt: receipt, address: address, blocked: blocked)
            } else {
                Menu("上传云端", systemImage: "icloud.and.arrow.up") {
                    ForEach(StudyMode.allCases.filter { $0 != .local }) { mode in
                        Button(mode.title) {
                            uploadRequest = (mode, false, nil)
                        }
                        .disabled(mode.paid && session.parts.isEmpty)
                    }
                }
                .disabled(blocked)
            }

            // 5. 导出
            Menu("导出", systemImage: "square.and.arrow.up") {
                Button("资料包") { runExport(raw: false) }
                    .disabled(exporting)
                Button("录音和标记") { runExport(raw: true) }
                    .disabled(exporting)
                if !transcriptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ShareLink(item: controller.transcriptFileURL(for: session)) {
                        Text("字幕")
                    }
                }
            }

            // 6. 删除
            Button("删除", systemImage: "trash", role: .destructive) {
                confirmDelete = true
            }
            .disabled(controller.study.activeID == session.id)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Color.white.opacity(0.22), in: Circle())
        }
        .accessibilityLabel("更多")
    }

    private func resumeUploadButton(isMix: Bool, receipt: StudyHandoff.Receipt?, address: String, blocked: Bool) -> some View {
        Button("续传", systemImage: "arrow.clockwise") {
            if isMix {
                player.pause()
                showGaps = true
            } else {
                let mode = receipt?.mode ?? controller.study.selection(for: address)
                uploadRequest = (mode == .local ? .archive : mode, true, controller.study.issue(session.id, address: address))
            }
        }
        .disabled(blocked)
    }

    private func handleFile(to course: String?) {
        if let mode = handlePostFileLesson(controller: controller, session: session, course: course) {
            uploadRequest = (mode, false, nil)
        }
    }

    private func reloadSessionAssets() {
        photoURLs = controller.photoURLs(for: session)
        transcriptText = controller.hasTranscript(for: session) ? controller.transcriptText(for: session) : ""
        player.load(sessionId: session.id, urls: controller.audioURLs(for: session))
    }

    private func runExport(raw: Bool) {
        exportError = ""
        exporting = true
        Task {
            do {
                let payload = raw
                    ? try await controller.buildRawExport(for: session)
                    : try await controller.buildArchivePackage(for: session)
                pendingCleanup = payload
                sharePayload = payload
            } catch {
                exportError = "导出失败：\(error.localizedDescription)"
                controller.showToast(exportError)
            }
            exporting = false
        }
    }
}

/// 详情菜单里的上传进度文字：单独观察 study，避免每秒 progress 变化拖着整个 Controller 重绘（B04）
private struct StudyUploadProgressLabel: View {
    @ObservedObject var study: StudyHandoff

    var body: some View {
        Text(study.progress)
    }
}
