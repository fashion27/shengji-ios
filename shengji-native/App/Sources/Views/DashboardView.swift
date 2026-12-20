import SJCore
import SwiftUI

/// 看板页：待处理、本周柱图、本学期已录课程条。全用本机数据，统计不放 body 现算。
struct DashboardView: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI
    let now: Date
    let onBack: () -> Void
    let onOpenCourse: (CourseRef) -> Void
    let onImportSchedule: () -> Void
    var onRowFrame: ((String, CGRect) -> Void)? = nil
    var onRowDisappear: ((String) -> Void)? = nil

    @State private var weekSecs: [Int] = Array(repeating: 0, count: 7)
    @State private var courseStats: [(course: ShelfCourse, count: Int)] = []
    @State private var currentSemester: Semester = Semester(containing: Date())
    @State private var selectedBarDay: Int? = nil
    @State private var showAllPending = false

    @State private var resumeTarget: (session: ClassSession, mode: StudyMode)? = nil
    @State private var gapTarget: ClassSession? = nil
    @State private var fileTarget: ClassSession? = nil
    @State private var dashID = UUID()
    @State private var uploadRequest: (session: ClassSession, mode: StudyMode, isUnfinished: Bool, lastError: String?)? = nil

    private var backdropBook: RGB {
        let title = ui.mainBookTitle
        return (title == "临时笔记" || isTempLessonTitle(title)) ? kraftBook : CourseArtStore.shared.color(for: title)
    }

    private var unfinishedMap: [String: Bool] {
        ui.effectiveUnfinished(controller)
    }

    @State private var cachedPendingItems: [(session: ClassSession, isUnfinished: Bool, isMix: Bool)] = []
    @State private var lastPendingKey: String = ""

    private var pendingKey: String {
        "\(controller.historyVersion)|\(controller.study.cacheSignature)|\(receiptsCacheKey(unfinished: unfinishedMap, activeID: controller.study.activeID))"
    }

    private var pendingItems: [(session: ClassSession, isUnfinished: Bool, isMix: Bool)] {
        if lastPendingKey == pendingKey { return cachedPendingItems }
        return computePendingItems()
    }

    private func computePendingItems() -> [(session: ClassSession, isUnfinished: Bool, isMix: Bool)] {
        let map = unfinishedMap
        let list = controller.historySessions.compactMap { s -> (ClassSession, Bool, Bool)? in
            guard s.ended else { return nil }
            if let isMix = map[s.id] {
                return (s, true, isMix)
            }
            let t = s.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if (t.isEmpty || isTempLessonTitle(t))
                && s.keepUnfiled != true
                && !controller.study.hasAnyUploadRecord(s.id) {
                return (s, false, false)
            }
            return nil
        }
        return list.sorted { $0.0.startedAt > $1.0.startedAt }
    }

    private func refreshPendingCache() {
        let key = pendingKey
        guard lastPendingKey != key else { return }
        cachedPendingItems = computePendingItems()
        lastPendingKey = key
    }

    private var currentTermCourseNames: [String] {
        courseStats.map { $0.course.title }
    }

    private var hasAnyData: Bool {
        !ui.effectiveSlots(controller).isEmpty || !controller.historySessions.isEmpty
    }

    var body: some View {
        ZStack {
            BookBackdropView(book: backdropBook, tier: .normal)

            VStack(spacing: 0) {
                // 顶栏
                HStack(spacing: 12) {
                    GlassIcon(systemImage: "chevron.left", label: "返回", action: onBack)
                    PageTitle(text: "看板")
                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.top, 4)

                if !hasAnyData {
                    Spacer()
                    Text("还没有录音")
                        .font(.system(size: 24, weight: .bold, design: .serif))
                        .foregroundStyle(.white.opacity(0.92))
                    Button(action: onImportSchedule) {
                        Text("导入课表")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(Color.ink)
                            .padding(.horizontal, 28)
                            .frame(height: 52)
                            .background(Color.paper, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 20)
                    Spacer()
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 0) {
                            if !pendingItems.isEmpty {
                                sectionHeader("待处理", trailing: nil)
                                pendingCard
                            }

                            let displaySec = selectedBarDay.map { weekSecs[$0] } ?? weekSecs.reduce(0, +)
                            let durText = displaySec == 0 ? "0 分钟" : durationLong(displaySec)
                            sectionHeader("本周", trailing: durText)
                            weekCard

                            if !courseStats.isEmpty {
                                sectionHeader("本学期已录", trailing: nil)
                                coursesCard
                            }
                        }
                        .padding(.bottom, controller.isInClass ? 180 : 110)
                    }
                    .scrollEdgeEffectStyle(.soft, for: .bottom)
                }
            }
        }
        .bookPageChrome()
        .task(id: statsKey) {
            refreshPendingCache()
            await recomputeStats()
        }
        .onChange(of: pendingKey) { _, _ in
            refreshPendingCache()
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
        .confirmationDialog(
            "归到课程",
            isPresented: Binding(
                get: { fileTarget != nil },
                set: { if !$0 { fileTarget = nil } }
            ),
            titleVisibility: .visible,
            presenting: fileTarget
        ) { target in
            ForEach(currentTermCourseNames, id: \.self) { course in
                Button(displayCourseName(course)) {
                    if let mode = handlePostFileLesson(controller: controller, session: target, course: course) {
                        uploadRequest = (target, mode, false, nil)
                    }
                }
            }
            Button("不归课") {
                controller.fileLesson(target, to: nil)
            }
            Button("取消", role: .cancel) {}
        }
        .sheet(isPresented: Binding(
            get: { uploadRequest != nil },
            set: { if !$0 { uploadRequest = nil } }
        )) {
            if let req = uploadRequest {
                LessonUploadConfirmSheet(
                    controller: controller,
                    session: req.session,
                    initialMode: req.mode,
                    lastError: req.lastError,
                    isUnfinished: req.isUnfinished
                )
            }
        }
        .trackExtraSheet(ui, id: "dash.resume.\(dashID)", active: resumeTarget != nil) { resumeTarget = nil }
        .trackExtraSheet(ui, id: "dash.gap.\(dashID)", active: gapTarget != nil) { gapTarget = nil }
        .trackExtraSheet(ui, id: "dash.file.\(dashID)", active: fileTarget != nil) { fileTarget = nil }
        .trackExtraSheet(ui, id: "dash.upload.\(dashID)", active: uploadRequest != nil) { uploadRequest = nil }
    }

    private var statsKey: String {
        "\(controller.historyVersion)|\(scheduleCacheKey(ui.effectiveSlots(controller), effectiveFrom: ui.effectiveScheduleStart(controller)))|\(controller.isInClass)|\(controller.session?.id ?? "")|\(controller.study.cacheSignature)|\(minuteDayKey(now))"
    }

    private func recomputeStats() async {
        // 上课中不做整库统计
        if controller.isInClass && !courseStats.isEmpty { return }
        let sessions = controller.historySessions
        let slots = ui.effectiveSlots(controller)
        let eff = ui.effectiveScheduleStart(controller)
        let rec = controller.session
        let audioOn = controller.audioRunning
        let refNow = now

        let result = await Task.detached(priority: .utility) { () -> ([Int], Semester, [(ShelfCourse, Int)]) in
            let w = weekSeconds(sessions: sessions, recording: rec, audioRunning: audioOn, now: refNow)
            let shelf = buildShelf(slots: slots, effectiveFrom: eff, sessions: sessions, now: refNow, isTemp: isTempLessonTitle)
            let curTerm = shelf.terms.first(where: { $0.semester == shelf.current })
            let items = (curTerm?.courses ?? []).map { c in
                (c, lessonCount(courseKey: c.key, sessions: c.lessons, slots: slots))
            }
            let sorted = items.enumerated().sorted { a, b in
                if a.element.1 != b.element.1 { return a.element.1 > b.element.1 }
                return a.offset < b.offset
            }.map(\.element)
            return (w, shelf.current, sorted)
        }.value

        self.weekSecs = result.0
        self.currentSemester = result.1
        self.courseStats = result.2
    }

    private func sectionHeader(_ title: String, trailing: String?) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 20, weight: .bold, design: .serif))
                .foregroundStyle(.white)
            Spacer()
            if let trailing {
                Text(trailing)
                    .font(.system(size: 20, weight: .bold, design: .serif).monospacedDigit())
                    .foregroundStyle(.white)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 9)
    }

    private var pendingCard: some View {
        let items = pendingItems
        let shown = showAllPending ? items : Array(items.prefix(3))
        let resumeDisabled = controller.isInClass || controller.statusText == "准备中" || controller.study.activeID != nil

        return VStack(spacing: 0) {
            ForEach(Array(shown.enumerated()), id: \.element.session.id) { idx, item in
                if idx > 0 {
                    Rectangle().fill(Color.white.opacity(0.16)).frame(height: 0.5).padding(.leading, 62)
                }
                let s = item.session
                let isTemp = isTempLessonTitle(s.title) || s.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let color = isTemp ? kraftBook : CourseArtStore.shared.color(for: s.title)

                HStack(spacing: 12) {
                    DefaultCover(title: "", book: color, image: isTemp ? nil : CourseArtStore.shared.cover(for: s.title), showsShadow: true)
                        .frame(width: 34, height: 51)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(lessonName(s))
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(isTemp ? "临时笔记" : displayCourseName(s.title))
                            .font(.system(size: 13))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Button {
                        if item.isUnfinished {
                            if item.isMix {
                                gapTarget = s
                            } else if let r = controller.study.receipt(s.id, address: controller.settings.url) {
                                resumeTarget = (s, r.mode)
                            }
                        } else {
                            fileTarget = s
                        }
                    } label: {
                        Text(item.isUnfinished ? "续传" : "归到课程")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.ink)
                            .padding(.horizontal, 14)
                            .frame(height: 32)
                            .background(Color.paper, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(item.isUnfinished && resumeDisabled)
                    .opacity(item.isUnfinished && resumeDisabled ? 0.5 : 1.0)
                }
                .padding(.horizontal, 16)
                .frame(height: 70)
            }

            if items.count > 3 && !showAllPending {
                Rectangle().fill(Color.white.opacity(0.16)).frame(height: 0.5)
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { showAllPending = true }
                } label: {
                    Text("全部 \(items.count) 条")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.plain)
            }
        }
        .frostCard(20)
        .padding(.horizontal, 16)
    }

    private var weekCard: some View {
        let rows = barRows(weekSecs)
        let cellH: CGFloat = rows <= 9 ? 9 : max(4, (113.0 - CGFloat(rows - 1) * 4.0) / CGFloat(rows))
        let wdLabels = ["一", "二", "三", "四", "五", "六", "日"]
        let todayIdx = (Calendar.current.component(.weekday, from: now) + 5) % 7

        return VStack(spacing: 10) {
            HStack(alignment: .bottom, spacing: 12) {
                ForEach(0..<7, id: \.self) { i in
                    let filled = barCells(weekSecs[i])
                    let isToday = i == todayIdx
                    let isSelected = selectedBarDay == i
                    Button {
                        selectedBarDay = (selectedBarDay == i) ? nil : i
                    } label: {
                        VStack(spacing: 4) {
                            ForEach((0..<rows).reversed(), id: \.self) { r in
                                let on = r < filled
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(on ? (isToday || isSelected ? Color.white : Color.white.opacity(0.55)) : Color.white.opacity(0.13))
                                    .frame(height: cellH)
                            }
                            Text(wdLabels[i])
                                .font(.system(size: 12, weight: isToday || isSelected ? .bold : .regular))
                                .foregroundStyle(.white)
                                .padding(.top, 4)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(18)
        .frostCard(20)
        .padding(.horizontal, 16)
    }

    private var coursesCard: some View {
        let maxCount = max(1, courseStats.map(\.1).max() ?? 1)
        return VStack(spacing: 0) {
            ForEach(Array(courseStats.enumerated()), id: \.element.course.id) { idx, item in
                if idx > 0 {
                    Rectangle().fill(Color.white.opacity(0.16)).frame(height: 0.5).padding(.leading, 52)
                }
                let color = CourseArtStore.shared.color(for: item.course.title)
                let frac = CGFloat(item.count) / CGFloat(maxCount)

                Button {
                    onOpenCourse(CourseRef(key: item.course.key, title: item.course.title, semester: currentSemester, isTemp: false))
                } label: {
                    HStack(spacing: 12) {
                        DefaultCover(title: "", book: color, image: CourseArtStore.shared.cover(for: item.course.title), showsShadow: true)
                            .frame(width: 24, height: 36)
                            .onGeometryChange(for: CGRect.self) { proxy in
                                proxy.frame(in: .named("CourseZoomSpace"))
                            } action: { frame in
                                onRowFrame?(item.course.key, frame)
                            }
                            .onDisappear {
                                onRowDisappear?(item.course.key)
                            }
                        Text(displayCourseName(item.course.title))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .frame(width: 86, alignment: .leading)
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.16)).frame(height: 6)
                                Capsule().fill(Color.white).frame(width: max(item.count > 0 ? 6 : 0, geo.size.width * frac), height: 6)
                            }
                            .frame(maxHeight: .infinity)
                        }
                        .frame(height: 16)
                        Text(recordedCountText(item.count))
                            .font(.system(size: 13).monospacedDigit())
                            .foregroundStyle(.white)
                            .frame(width: 44, alignment: .trailing)
                    }
                    .padding(.horizontal, 16)
                    .frame(height: 54)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frostCard(20)
        .padding(.horizontal, 16)
    }
}
