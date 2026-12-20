import SJCore
import SwiftUI

/// 课程页：整页深档书色，顶部立体书（可拖动微转）、课名、星期与节数，下方圆角白 12% 课节列表。
struct CoursePage: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI
    let course: CourseRef
    let now: Date
    let onBack: () -> Void
    let onOpenLesson: (ClassSession) -> Void

    // 过渡动画控制（静止时全为 1，书扭转 0）
    var bookOpacity: Double = 1
    var bookScale: Double = 1
    var titleOpacity: Double = 1
    var titleOffsetY: CGFloat = 0
    var listOpacity: Double = 1
    var listOffsetY: CGFloat = 0
    var backdropOpacity: Double = 1
    var twistAngle: Double = 0

    @State private var bookDragTheta: Double = 0
    @State private var headerTitleVisible = true
    @State private var orderRaw: String = UserDefaults.standard.string(forKey: "sj.lesson.order") ?? LessonOrder.newest.rawValue
    @State private var deleteTarget: ClassSession? = nil
    @State private var resumeTarget: (session: ClassSession, mode: StudyMode)? = nil
    @State private var gapTarget: ClassSession? = nil
    @State private var cachedShelf: Shelf? = nil
    @State private var lastShelfKey: String = ""
    @State private var cachedSortedLessons: [ClassSession] = []
    @State private var lastSortKey: String = ""

    private var order: LessonOrder {
        LessonOrder(rawValue: orderRaw) ?? .newest
    }

    private var slots: [ScheduleSlot] { ui.effectiveSlots(controller) }
    private var effFrom: Date? { ui.effectiveScheduleStart(controller) }

    private var shelfKey: String {
        "\(controller.historyVersion)|\(scheduleCacheKey(slots, effectiveFrom: effFrom))|\(minuteDayKey(now))|\(controller.session?.id ?? "")|\(controller.study.cacheSignature)"
    }

    private var sortKey: String {
        "\(shelfKey)|\(course.semester.year)-\(course.semester.term.rawValue)|\(course.key)|\(orderRaw)"
    }

    private var shelf: Shelf {
        if let cachedShelf, lastShelfKey == shelfKey {
            return cachedShelf
        }
        return buildShelf(
            slots: slots,
            effectiveFrom: effFrom,
            sessions: controller.historySessions,
            now: now,
            isTemp: isTempLessonTitle
        )
    }

    private var term: ShelfTerm? {
        shelf.terms.first(where: { $0.semester == course.semester })
    }

    private var shelfCourse: ShelfCourse? {
        guard !course.isTemp else { return nil }
        return term?.courses.first(where: { $0.key == course.key })
    }

    private var rawLessons: [ClassSession] {
        if course.isTemp {
            return term?.temp ?? []
        }
        return shelfCourse?.lessons ?? []
    }

    private var sortedLessons: [ClassSession] {
        if lastSortKey == sortKey {
            return cachedSortedLessons
        }
        return sortLessons(rawLessons, by: order) { s in
            recordingLength(of: s)
        }
    }

    private func refreshCaches() {
        let sKey = shelfKey
        if lastShelfKey != sKey || cachedShelf == nil {
            cachedShelf = buildShelf(
                slots: slots,
                effectiveFrom: effFrom,
                sessions: controller.historySessions,
                now: now,
                isTemp: isTempLessonTitle
            )
            lastShelfKey = sKey
        }
        let lKey = sortKey
        if lastSortKey != lKey {
            let termRef = cachedShelf?.terms.first(where: { $0.semester == course.semester })
            let raw = course.isTemp
                ? (termRef?.temp ?? [])
                : (termRef?.courses.first(where: { $0.key == course.key })?.lessons ?? [])
            cachedSortedLessons = sortLessons(raw, by: order) { s in
                recordingLength(of: s)
            }
            lastSortKey = lKey
        }
    }

    private var displayTitle: String {
        course.isTemp ? "临时笔记" : displayCourseName(course.title)
    }

    private var bookColor: RGB {
        course.isTemp ? kraftBook : CourseArtStore.shared.color(for: course.title)
    }

    private var coverImage: UIImage? {
        course.isTemp ? nil : CourseArtStore.shared.cover(for: course.title)
    }

    private var weekdaysText: String {
        guard !course.isTemp, let sc = shelfCourse else { return "" }
        return weekdayLine(sc.weekdays)
    }

    private var countText: String {
        if course.isTemp {
            return recordedCountText(rawLessons.count)
        }
        return recordedCountText(lessonCount(courseKey: course.key, sessions: rawLessons, slots: slots))
    }

    private var unfinishedMap: [String: Bool] {
        ui.effectiveUnfinished(controller)
    }

    var body: some View {
        let palette = BookPalette(book: bookColor)
        let b = bookBackdrop(book: bookColor, tier: .deep)

        ZStack(alignment: .top) {
            BookBackdropView(book: bookColor, tier: .deep)
                .opacity(backdropOpacity)

            List {
                // 顶部书和课名
                VStack(spacing: 0) {
                    Color.clear.frame(height: 52)

                    Book3D(
                        title: displayTitle,
                        book: bookColor,
                        image: coverImage,
                        height: 228,
                        theta: 14 + twistAngle + bookDragTheta,
                        shadow: true
                    )
                    .frame(height: 228)
                    .opacity(bookOpacity)
                    .scaleEffect(bookScale)
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 8, coordinateSpace: .global)
                            .onChanged { value in
                                // 屏幕左侧 24 留给返回手势
                                guard value.startLocation.x > 24 else { return }
                                let next = Double(value.translation.width) * 0.25
                                bookDragTheta = max(-49, min(21, next))
                            }
                            .onEnded { _ in
                                withAnimation(.spring(duration: 0.45, bounce: 0.2)) {
                                    bookDragTheta = 0
                                }
                            }
                    )

                    Text(displayTitle)
                        .font(.system(size: 31, weight: .bold, design: .serif))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .padding(.horizontal, 28)
                        .padding(.top, 20)
                        .opacity(titleOpacity)
                        .offset(y: titleOffsetY)
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            proxy.frame(in: .named("CoursePageScroll")).maxY
                        } action: { maxY in
                            headerTitleVisible = maxY > 56
                        }

                    if !weekdaysText.isEmpty {
                        Text(weekdaysText)
                            .font(.system(size: 15))
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(.top, 6)
                            .opacity(titleOpacity)
                            .offset(y: titleOffsetY)
                    }

                    HStack {
                        Text(countText)
                            .font(.system(size: 21, weight: .bold, design: .serif))
                            .foregroundStyle(.white)
                        Spacer()
                    }
                    .padding(.leading, 22)
                    .padding(.top, 22)
                    .padding(.bottom, 10)
                    .opacity(listOpacity)
                    .offset(y: listOffsetY)
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets())

                // 课节列表（无录音时不渲染列表）
                if !sortedLessons.isEmpty {
                    let list = sortedLessons
                    ForEach(Array(list.enumerated()), id: \.element.id) { idx, session in
                        let isFirst = idx == 0
                        let isLast = idx == list.count - 1
                        lessonRow(session, among: list, isFirst: isFirst, isLast: isLast)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                            .lessonSwipe(
                                controller: controller,
                                ui: ui,
                                session: session,
                                deleteTarget: $deleteTarget,
                                resumeTarget: $resumeTarget,
                                gapTarget: $gapTarget
                            )
                    }
                }

                // 底部留白
                Color.clear
                    .frame(height: controller.isInClass ? 160 : 100)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets())
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .coordinateSpace(name: "CoursePageScroll")
            .scrollEdgeEffectStyle(.soft, for: .bottom)

            // 固定顶栏
            ZStack {
                if !headerTitleVisible {
                    LinearGradient(
                        colors: [Color(rgb: b.top), Color(rgb: b.top).opacity(0)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 86)
                    .ignoresSafeArea(edges: .top)
                    .allowsHitTesting(false)
                }

                HStack {
                    GlassIcon(systemImage: "chevron.left", label: "返回", action: onBack)
                    Spacer()
                    if !headerTitleVisible {
                        Text(displayTitle)
                            .font(.system(size: 17, weight: .bold, design: .serif))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .transition(.opacity)
                    }
                    Spacer()
                    Menu {
                        Picker("排列方式", selection: Binding(
                            get: { orderRaw },
                            set: { next in
                                orderRaw = next
                                UserDefaults.standard.set(next, forKey: "sj.lesson.order")
                            }
                        )) {
                            Text("最新在前").tag(LessonOrder.newest.rawValue)
                            Text("最早在前").tag(LessonOrder.oldest.rawValue)
                            Text("时长最长").tag(LessonOrder.longest.rawValue)
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(Color.white.opacity(0.22), in: Circle())
                    }
                    .accessibilityLabel("更多")
                }
                .padding(.horizontal, 20)
                .padding(.top, 4)
                .opacity(titleOpacity)
                .offset(y: titleOffsetY)
            }
            .animation(.easeInOut(duration: 0.2), value: headerTitleVisible)

            // 隐藏宿主用于弹窗/补录页
            LessonSwipeHost(
                controller: controller,
                ui: ui,
                deleteTarget: $deleteTarget,
                resumeTarget: $resumeTarget,
                gapTarget: $gapTarget,
                onAfterDelete: {
                    if rawLessons.isEmpty && (course.isTemp || (shelfCourse?.weekdays.isEmpty ?? true)) {
                        onBack()
                    }
                }
            )
        }
        .bookPageChrome()
        .tint(Color(rgb: palette.block))
        .onAppear { refreshCaches() }
        .onChange(of: sortKey) { _, _ in refreshCaches() }
    }

    private func lessonRow(_ session: ClassSession, among: [ClassSession], isFirst: Bool, isLast: Bool) -> some View {
        let dateStr = lessonDateText(session, among: among)
        let isUploading = controller.study.activeID == session.id
        let isUnfinished = unfinishedMap[session.id] != nil
        let seconds = recordingLength(of: session)
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: isFirst ? 20 : 0,
            bottomLeadingRadius: isLast ? 20 : 0,
            bottomTrailingRadius: isLast ? 20 : 0,
            topTrailingRadius: isFirst ? 20 : 0,
            style: .continuous
        )

        return Button {
            onOpenLesson(session)
        } label: {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(lessonName(session))
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        if isUploading {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(.white)
                                Text(controller.study.progress)
                                    .font(.system(size: 13))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                            }
                        } else if isUnfinished {
                            HStack(spacing: 4) {
                                Text("\(dateStr) ·")
                                Image(systemName: "icloud.and.arrow.up")
                                    .font(.system(size: 12))
                                Text("未传完")
                            }
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                        } else {
                            Text(lessonLine(dateText: dateStr, seconds: seconds))
                                .font(.system(size: 13))
                                .foregroundStyle(.white.opacity(0.92))
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 8)

                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.60))
                }
                .padding(.horizontal, 18)
                .frame(height: 70)

                if !isLast {
                    Rectangle()
                        .fill(Color.white.opacity(0.16))
                        .frame(height: 0.5)
                        .padding(.leading, 18)
                }
            }
            .background(Color.white.opacity(0.12), in: shape)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(listOpacity)
        .offset(y: listOffsetY)
    }
}
