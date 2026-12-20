import SJCore
import SwiftUI

enum ScheduleRoute: Hashable {
    case dashboard
    case lesson(String)
}

/// 课表页：正常档书色底色（跟首页主书走）、星期条、可展开月历、一天时间轴与“电脑有新课表”提示条。
struct ScheduleView: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI
    let now: Date
    let onImportSchedule: () -> Void
    let onOpenCourse: (CourseRef) -> Void
    let onSelectTodayUpcoming: (HomePick) -> Void
    var externalPath: Binding<[ScheduleRoute]>? = nil
    var initialMonthExpanded: Bool = false
    var onDashboardRowFrame: ((String, CGRect) -> Void)? = nil
    var onDashboardRowDisappear: ((String) -> Void)? = nil

    @State private var internalPath: [ScheduleRoute] = []
    @State private var selectedDay: Date
    @State private var monthExpanded: Bool
    @State private var monthAnchor: Date
    @State private var lastLeftAt: Date? = nil
    @State private var dotsCache: [Date: [String]] = [:]
    @State private var cachedDayCards: [DayCard] = []
    @State private var lastDayCardsKey: String = ""
    @State private var lastDotsKey: String = ""
    @State private var cachedHasPending: Bool = false
    @State private var lastPendingKey: String = ""
    @State private var swipeAxis: Axis? = nil
    @State private var swipeStart: CGPoint? = nil

    init(
        controller: ClassController,
        ui: ClassUI,
        now: Date,
        onImportSchedule: @escaping () -> Void,
        onOpenCourse: @escaping (CourseRef) -> Void,
        onSelectTodayUpcoming: @escaping (HomePick) -> Void,
        externalPath: Binding<[ScheduleRoute]>? = nil,
        initialMonthExpanded: Bool = false,
        onDashboardRowFrame: ((String, CGRect) -> Void)? = nil,
        onDashboardRowDisappear: ((String) -> Void)? = nil
    ) {
        self.controller = controller
        self.ui = ui
        self.now = now
        self.onImportSchedule = onImportSchedule
        self.onOpenCourse = onOpenCourse
        self.onSelectTodayUpcoming = onSelectTodayUpcoming
        self.externalPath = externalPath
        self.initialMonthExpanded = initialMonthExpanded
        self.onDashboardRowFrame = onDashboardRowFrame
        self.onDashboardRowDisappear = onDashboardRowDisappear
        _selectedDay = State(initialValue: Calendar.current.startOfDay(for: now))
        _monthExpanded = State(initialValue: initialMonthExpanded)
        _monthAnchor = State(initialValue: now)
    }

    private var pathBinding: Binding<[ScheduleRoute]> {
        externalPath ?? $internalPath
    }

    private var slots: [ScheduleSlot] { ui.effectiveSlots(controller) }
    private var effFrom: Date? { ui.effectiveScheduleStart(controller) }

    private var backdropBook: RGB {
        let title = ui.mainBookTitle
        return (title == "临时笔记" || isTempLessonTitle(title)) ? kraftBook : CourseArtStore.shared.color(for: title)
    }

    private var dataCacheKey: String {
        "\(controller.historyVersion)|\(scheduleCacheKey(slots, effectiveFrom: effFrom))|\(minuteDayKey(now))|\(controller.session?.id ?? "")|\(controller.study.cacheSignature)|\(unfinishedCacheKey)"
    }

    private var unfinishedCacheKey: String {
        receiptsCacheKey(unfinished: ui.effectiveUnfinished(controller), activeID: controller.study.activeID)
    }

    private var selectedDayKey: String {
        "\(dataCacheKey)|\(Calendar.current.startOfDay(for: selectedDay).timeIntervalSince1970)"
    }

    private var hasPending: Bool {
        if lastPendingKey == dataCacheKey { return cachedHasPending }
        if !ui.effectiveUnfinished(controller).isEmpty { return true }
        return controller.historySessions.contains { s in
            guard s.ended else { return false }
            let t = s.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return (t.isEmpty || isTempLessonTitle(t))
                && s.keepUnfiled != true
                && !controller.study.hasAnyUploadRecord(s.id)
        }
    }

    private var currentDayCards: [DayCard] {
        if lastDayCardsKey == selectedDayKey { return cachedDayCards }
        return dayCards(
            day: selectedDay,
            slots: slots,
            effectiveFrom: effFrom,
            sessions: controller.historySessions,
            recording: controller.session,
            now: now,
            isTemp: isTempLessonTitle
        )
    }

    private func refreshCaches() {
        let baseKey = dataCacheKey
        if lastDotsKey != baseKey {
            dotsCache.removeAll()
            lastDotsKey = baseKey
        }
        if lastPendingKey != baseKey {
            let unfinished = ui.effectiveUnfinished(controller)
            if !unfinished.isEmpty {
                cachedHasPending = true
            } else {
                cachedHasPending = controller.historySessions.contains { s in
                    guard s.ended else { return false }
                    let t = s.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    return (t.isEmpty || isTempLessonTitle(t))
                        && s.keepUnfiled != true
                        && !controller.study.hasAnyUploadRecord(s.id)
                }
            }
            lastPendingKey = baseKey
        }
        let dayKey = selectedDayKey
        if lastDayCardsKey != dayKey {
            cachedDayCards = dayCards(
                day: selectedDay,
                slots: slots,
                effectiveFrom: effFrom,
                sessions: controller.historySessions,
                recording: controller.session,
                now: now,
                isTemp: isTempLessonTitle
            )
            lastDayCardsKey = dayKey
        }
        let cal = Calendar.current
        for d in weekDays {
            let key = cal.startOfDay(for: d)
            if dotsCache[key] == nil {
                let cards = dayCards(
                    day: key,
                    slots: slots,
                    effectiveFrom: effFrom,
                    sessions: controller.historySessions,
                    recording: controller.session,
                    now: now,
                    isTemp: isTempLessonTitle
                )
                dotsCache[key] = dayDots(cards, day: key, now: now)
            }
        }
    }

    private var isSelectedToday: Bool {
        Calendar.current.isDate(selectedDay, inSameDayAs: now)
    }

    private var weekDays: [Date] {
        let cal = Calendar.current
        let wd = cal.component(.weekday, from: selectedDay)
        let fromMon = (wd + 5) % 7
        guard let monday = cal.date(byAdding: .day, value: -fromMon, to: cal.startOfDay(for: selectedDay)) else {
            return [selectedDay]
        }
        return (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: monday) }
    }

    private var monthTitle: String {
        let cal = Calendar.current
        let c = cal.dateComponents([.year, .month], from: monthExpanded ? monthAnchor : selectedDay)
        let thisYear = cal.component(.year, from: now)
        let y = c.year ?? thisYear
        let m = c.month ?? 1
        return y == thisYear ? "\(m) 月" : "\(y) 年 \(m) 月"
    }

    var body: some View {
        NavigationStack(path: pathBinding) {
            ZStack {
                BookBackdropView(book: backdropBook, tier: .normal)

                VStack(spacing: 0) {
                    // 顶栏
                    HStack {
                        PageTitle(text: "课表")
                        Spacer()
                        HStack(spacing: 10) {
                            GlassIcon(systemImage: "chart.bar.fill", label: "看板", badge: hasPending, badgeBook: backdropBook) {
                                pathBinding.wrappedValue.append(.dashboard)
                            }
                            GlassIcon(systemImage: "plus", label: "导入课表", action: onImportSchedule)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 4)

                    // 月份行
                    HStack {
                        Button {
                            withAnimation(.easeInOut(duration: 0.3)) {
                                monthAnchor = selectedDay
                                monthExpanded.toggle()
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Text(monthTitle)
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(.white)
                                Image(systemName: monthExpanded ? "chevron.up" : "chevron.down")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white.opacity(0.9))
                            }
                        }
                        .buttonStyle(.plain)

                        Spacer()

                        if monthExpanded {
                            HStack(spacing: 12) {
                                Button {
                                    monthAnchor = Calendar.current.date(byAdding: .month, value: -1, to: monthAnchor) ?? monthAnchor
                                } label: {
                                    Image(systemName: "chevron.left")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .frame(width: 30, height: 30)
                                }
                                Button {
                                    monthAnchor = Calendar.current.date(byAdding: .month, value: 1, to: monthAnchor) ?? monthAnchor
                                } label: {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .frame(width: 30, height: 30)
                                }
                            }
                            .buttonStyle(.plain)
                        } else if !isSelectedToday {
                            Button {
                                withAnimation(.easeInOut(duration: 0.25)) {
                                    selectedDay = Calendar.current.startOfDay(for: now)
                                }
                            } label: {
                                Text("今天")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 12)
                                    .frame(height: 30)
                                    .background(Color.white.opacity(0.22), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 22)
                    .frame(height: 30)
                    .padding(.top, 8)

                    // 星期条或展开的月历
                    if monthExpanded {
                        monthCalendar
                            .padding(.top, 8)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    } else {
                        weekStrip
                            .padding(.top, 6)
                    }

                    // 电脑有新课表提示条
                    if ui.effectiveDeskHasNew(controller) {
                        deskNewBanner
                            .padding(.horizontal, 16)
                            .padding(.top, 8)
                    }

                    // 时间轴或空状态
                    let cards = currentDayCards
                    if cards.isEmpty {
                        emptyState
                    } else {
                        DayTimeline(
                            controller: controller,
                            ui: ui,
                            day: selectedDay,
                            cards: cards,
                            now: now,
                            onOpenLesson: { s in
                                pathBinding.wrappedValue.append(.lesson(s.id))
                            },
                            onTapUpcomingToday: { card in
                                let ms = Int64((card.start.timeIntervalSince1970 * 1000).rounded())
                                let id = "\(courseKey(card.title))|\(ms)"
                                onSelectTodayUpcoming(HomePick(id: id, at: Date()))
                            }
                        )
                        .gesture(daySwipeGesture)
                    }
                }
            }
            .bookPageChrome()
            .navigationDestination(for: ScheduleRoute.self) { route in
                switch route {
                case .dashboard:
                    DashboardView(
                        controller: controller,
                        ui: ui,
                        now: now,
                        onBack: {
                            if !pathBinding.wrappedValue.isEmpty {
                                pathBinding.wrappedValue.removeLast()
                            }
                        },
                        onOpenCourse: onOpenCourse,
                        onImportSchedule: onImportSchedule,
                        onRowFrame: onDashboardRowFrame,
                        onRowDisappear: onDashboardRowDisappear
                    )
                case .lesson(let id):
                    if let s = controller.historySessions.first(where: { $0.id == id }) {
                        SessionDetailView(controller: controller, ui: ui, session: s)
                    } else {
                        ContentUnavailableView("找不到这节课", systemImage: "doc.questionmark")
                    }
                }
            }
        }
        .onAppear {
            if DemoScene.fromLaunch == nil {
                if let left = lastLeftAt, Date().timeIntervalSince(left) >= 600 {
                    selectedDay = Calendar.current.startOfDay(for: now)
                }
                lastLeftAt = nil
            } else {
                selectedDay = Calendar.current.startOfDay(for: now)
                monthAnchor = now
            }
            refreshCaches()
        }
        .onDisappear {
            lastLeftAt = Date()
        }
        .onChange(of: selectedDayKey) { _, _ in refreshCaches() }
        .onChange(of: dataCacheKey) { _, _ in refreshCaches() }
    }

    private var weekStrip: some View {
        let wdNames = ["", "日", "一", "二", "三", "四", "五", "六"]
        let cal = Calendar.current
        return HStack(spacing: 0) {
            ForEach(weekDays, id: \.self) { d in
                let isSel = cal.isDate(d, inSameDayAs: selectedDay)
                let wd = cal.component(.weekday, from: d)
                let dayNum = cal.component(.day, from: d)
                let dots = dotsForDay(d)

                Button {
                    selectedDay = cal.startOfDay(for: d)
                } label: {
                    VStack(spacing: 6) {
                        Text((1...7).contains(wd) ? wdNames[wd] : "")
                            .font(.system(size: 13))
                            .foregroundStyle(isSel ? Color.ink : .white)
                        Text("\(dayNum)")
                            .font(.system(size: 18, weight: .bold).monospacedDigit())
                            .foregroundStyle(isSel ? Color.ink : .white)
                        HStack(spacing: 3) {
                            ForEach(Array(dots.enumerated()), id: \.offset) { _, courseTitle in
                                Circle()
                                    .fill(isSel ? Color(rgb: CourseArtStore.shared.color(for: courseTitle)) : .white.opacity(0.80))
                                    .frame(width: 6, height: 6)
                            }
                        }
                        .frame(height: 6)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 72)
                    .background(isSel ? Color.paper : Color.clear, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .gesture(
            DragGesture(minimumDistance: 20)
                .onEnded { value in
                    guard abs(value.translation.width) > abs(value.translation.height) * 1.2 else { return }
                    let shift = value.translation.width < 0 ? 7 : -7
                    if let next = cal.date(byAdding: .day, value: shift, to: selectedDay) {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            selectedDay = next
                        }
                    }
                }
        )
    }

    private var monthCalendar: some View {
        let cal = Calendar.current
        let comps = cal.dateComponents([.year, .month], from: monthAnchor)
        let firstOfMonth = cal.date(from: DateComponents(year: comps.year, month: comps.month, day: 1)) ?? monthAnchor
        let range = cal.range(of: .day, in: .month, for: firstOfMonth) ?? 1..<31
        let firstWD = (cal.component(.weekday, from: firstOfMonth) + 5) % 7 // 周一=0
        let totalCells = firstWD + range.count
        let rows = (totalCells + 6) / 7
        let wdHeaders = ["一", "二", "三", "四", "五", "六", "日"]

        return VStack(spacing: 4) {
            HStack(spacing: 0) {
                ForEach(wdHeaders, id: \.self) { label in
                    Text(label)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.90))
                        .frame(maxWidth: .infinity)
                }
            }
            ForEach(0..<rows, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { col in
                        let idx = row * 7 + col - firstWD + 1
                        if (1...range.count).contains(idx),
                           let d = cal.date(byAdding: .day, value: idx - 1, to: firstOfMonth) {
                            let isSel = cal.isDate(d, inSameDayAs: selectedDay)
                            Button {
                                withAnimation(.easeInOut(duration: 0.25)) {
                                    selectedDay = cal.startOfDay(for: d)
                                    monthExpanded = false
                                }
                            } label: {
                                Text("\(idx)")
                                    .font(.system(size: 16, weight: isSel ? .bold : .regular).monospacedDigit())
                                    .foregroundStyle(isSel ? Color.ink : .white)
                                    .frame(width: 36, height: 36)
                                    .background(isSel ? Color.paper : Color.clear, in: Circle())
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 46)
                            }
                            .buttonStyle(.plain)
                        } else {
                            Color.clear.frame(maxWidth: .infinity).frame(height: 46)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 14)
    }

    private var deskNewBanner: some View {
        HStack(spacing: 10) {
            Text("电脑有新课表")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
            Spacer()
            Button {
                controller.useDeskSchedule()
            } label: {
                Text("换成它")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.ink)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.paper, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .gesture(
            DragGesture(minimumDistance: 20)
                .onEnded { value in
                    if value.translation.width < -50 {
                        controller.dismissDeskSchedule()
                    }
                }
        )
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Spacer()
            if slots.isEmpty {
                Text("没有课表")
                    .font(.system(size: 24, weight: .bold, design: .serif))
                    .foregroundStyle(.white.opacity(0.90))
                Button(action: onImportSchedule) {
                    Text("导入课表")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.ink)
                        .padding(.horizontal, 28)
                        .frame(height: 52)
                        .background(Color.paper, in: Capsule())
                }
                .buttonStyle(.plain)
            } else {
                Text("没有课")
                    .font(.system(size: 24, weight: .bold, design: .serif))
                    .foregroundStyle(.white.opacity(0.90))
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .gesture(daySwipeGesture)
    }

    private var daySwipeGesture: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                if swipeStart != value.startLocation {
                    swipeStart = value.startLocation
                    swipeAxis = nil
                }
                guard swipeAxis == nil else { return }
                let dx = abs(value.translation.width)
                let dy = abs(value.translation.height)
                if max(dx, dy) >= 12 {
                    swipeAxis = dx > dy * 1.2 ? .horizontal : .vertical
                }
            }
            .onEnded { value in
                guard swipeStart == value.startLocation else { return }
                let axis = swipeAxis
                swipeAxis = nil
                swipeStart = nil
                guard axis == .horizontal, abs(value.translation.width) > 40 else { return }
                let shift = value.translation.width < 0 ? 1 : -1
                if let next = Calendar.current.date(byAdding: .day, value: shift, to: selectedDay) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        selectedDay = next
                    }
                }
            }
    }

    private func dotsForDay(_ d: Date) -> [String] {
        let key = Calendar.current.startOfDay(for: d)
        if let cached = dotsCache[key] { return cached }
        let cards = dayCards(
            day: key,
            slots: slots,
            effectiveFrom: effFrom,
            sessions: controller.historySessions,
            recording: controller.session,
            now: now,
            isTemp: isTempLessonTitle
        )
        return dayDots(cards, day: key, now: now)
    }
}
