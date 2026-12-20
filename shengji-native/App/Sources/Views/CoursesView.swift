import SJCore
import SwiftUI

enum ShelfRoute: Hashable {
    case semesters
    case search
    case lesson(String)
}

/// 课程书架页：按学期展示书摞与课程列表，右上角搜索，左上角切学期。
struct CoursesView: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI
    let now: Date
    var onOpenCourse: ((ShelfCourse, Semester, Bool) -> Void)? = nil
    var onOpenTemp: ((Semester) -> Void)? = nil
    var onImportSchedule: (() -> Void)? = nil
    var hiddenCourseKey: String? = nil
    var zoomDimProgress: Double = 0
    var onFrontFrame: ((ShelfCourse, CGRect) -> Void)? = nil
    var onRowFrame: ((String, CGRect) -> Void)? = nil
    var onRowDisappear: ((String) -> Void)? = nil
    var externalPath: Binding<[ShelfRoute]>? = nil
    var demoOpenFileMenu: Bool = false

    @State private var internalPath: [ShelfRoute] = []
    @State private var selectedSemester: Semester? = nil
    @State private var frontKeyByTerm: [Semester: String] = [:]
    @State private var cachedShelf: Shelf? = nil
    @State private var lastShelfKey: String = ""
    @State private var enrollYear: Int? = {
        let v = UserDefaults.standard.integer(forKey: "sj.enroll.year")
        return v > 0 ? v : nil
    }()

    private var pathBinding: Binding<[ShelfRoute]> {
        externalPath ?? $internalPath
    }

    private var slots: [ScheduleSlot] { ui.effectiveSlots(controller) }
    private var effFrom: Date? { ui.effectiveScheduleStart(controller) }

    private var shelfKey: String {
        "\(controller.historyVersion)|\(scheduleCacheKey(slots, effectiveFrom: effFrom))|\(minuteDayKey(now))|\(controller.session?.id ?? "")|\(controller.study.cacheSignature)"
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

    private func refreshShelfCache() {
        let key = shelfKey
        guard lastShelfKey != key || cachedShelf == nil else { return }
        let built = buildShelf(
            slots: slots,
            effectiveFrom: effFrom,
            sessions: controller.historySessions,
            now: now,
            isTemp: isTempLessonTitle
        )
        cachedShelf = built
        lastShelfKey = key
        var titles = slots.map(\.title)
        if let cur = built.terms.first(where: { $0.semester == built.current }) {
            titles.append(contentsOf: cur.courses.map(\.title))
        }
        CourseArtStore.shared.prepare(schedule: titles)
    }

    private var activeSemester: Semester {
        if let selectedSemester, shelf.terms.contains(where: { $0.semester == selectedSemester }) {
            return selectedSemester
        }
        return shelf.current
    }

    private var activeTerm: ShelfTerm? {
        shelf.terms.first(where: { $0.semester == activeSemester })
    }

    private var courses: [ShelfCourse] {
        activeTerm?.courses ?? []
    }

    private var tempSessions: [ClassSession] {
        activeTerm?.temp ?? []
    }

    private var frontIndex: Int {
        guard !courses.isEmpty else { return 0 }
        if let saved = frontKeyByTerm[activeSemester],
           let idx = courses.firstIndex(where: { $0.key == saved }) {
            return idx
        }
        if activeSemester == shelf.current {
            let mainKey = courseKey(ui.mainBookTitle)
            if !mainKey.isEmpty, let idx = courses.firstIndex(where: { $0.key == mainKey }) {
                return idx
            }
        }
        if let fallback = frontCourseKey(courses),
           let idx = courses.firstIndex(where: { $0.key == fallback }) {
            return idx
        }
        return 0
    }

    private var backdropBook: RGB {
        guard courses.indices.contains(frontIndex) else { return kraftBook }
        return CourseArtStore.shared.color(for: courses[frontIndex].title)
    }

    private var headingText: String {
        activeSemester == shelf.current ? "本学期" : semesterTitle(activeSemester, enrollYear: enrollYear)
    }

    var body: some View {
        NavigationStack(path: pathBinding) {
            ZStack {
                BookBackdropView(book: backdropBook, tier: .deep)

                if courses.isEmpty && tempSessions.isEmpty {
                    emptyView
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 18) {
                            topBar

                            if !courses.isEmpty {
                                BookFan(
                                    courses: courses,
                                    selectedIndex: frontIndex,
                                    onSettled: { idx in
                                        if courses.indices.contains(idx) {
                                            frontKeyByTerm[activeSemester] = courses[idx].key
                                        }
                                    },
                                    onTapFront: { course in
                                        onOpenCourse?(course, activeSemester, true)
                                    },
                                    hiddenCourseKey: hiddenCourseKey,
                                    zoomDimProgress: zoomDimProgress,
                                    onFrontFrame: onFrontFrame
                                )
                            }

                            courseListCard
                                .padding(.horizontal, 16)
                                .padding(.bottom, controller.isInClass ? 160 : 100)
                        }
                    }
                    .scrollEdgeEffectStyle(.soft, for: .bottom)
                }
            }
            .bookPageChrome()
            .onAppear { refreshShelfCache() }
            .onChange(of: shelfKey) { _, _ in refreshShelfCache() }
            .navigationDestination(for: ShelfRoute.self) { route in
                switch route {
                case .semesters:
                    SemesterView(
                        shelf: shelf,
                        backdropBook: backdropBook,
                        selectedSemester: $selectedSemester,
                        enrollYear: $enrollYear,
                        onBack: {
                            if !pathBinding.wrappedValue.isEmpty {
                                pathBinding.wrappedValue.removeLast()
                            }
                        }
                    )
                case .search:
                    SearchView(controller: controller, ui: ui, now: now)
                case .lesson(let id):
                    if let s = controller.historySessions.first(where: { $0.id == id }) {
                        SessionDetailView(controller: controller, ui: ui, session: s, demoOpenFileMenu: demoOpenFileMenu)
                    } else {
                        ContentUnavailableView("找不到这节课", systemImage: "doc.questionmark")
                    }
                }
            }
        }
    }

    private var topBar: some View {
        HStack {
            Button {
                pathBinding.wrappedValue.append(.semesters)
            } label: {
                HStack(spacing: 6) {
                    PageTitle(text: headingText)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                }
            }
            .buttonStyle(.plain)

            Spacer()

            GlassIcon(systemImage: "magnifyingglass", label: "搜索") {
                pathBinding.wrappedValue.append(.search)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 4)
    }

    private var emptyView: some View {
        VStack(spacing: 0) {
            topBar
            Spacer()
            Text("还没有课程")
                .font(.system(size: 24, weight: .bold, design: .serif))
                .foregroundStyle(.white.opacity(0.92))
            Button {
                onImportSchedule?()
            } label: {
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
        }
    }

    private var courseListCard: some View {
        VStack(spacing: 0) {
            ForEach(Array(courses.enumerated()), id: \.element.id) { idx, course in
                if idx > 0 {
                    Rectangle()
                        .fill(Color.white.opacity(0.16))
                        .frame(height: 0.5)
                        .padding(.leading, 76)
                }
                Button {
                    onOpenCourse?(course, activeSemester, false)
                } label: {
                    courseRow(
                        rowKey: course.key,
                        title: displayCourseName(course.title),
                        color: CourseArtStore.shared.color(for: course.title),
                        image: CourseArtStore.shared.cover(for: course.title),
                        count: lessonCount(courseKey: course.key, sessions: course.lessons, slots: slots)
                    )
                }
                .buttonStyle(.plain)
            }

            if !tempSessions.isEmpty {
                if !courses.isEmpty {
                    Rectangle()
                        .fill(Color.white.opacity(0.16))
                        .frame(height: 0.5)
                        .padding(.leading, 76)
                }
                Button {
                    onOpenTemp?(activeSemester)
                } label: {
                    courseRow(
                        rowKey: "temp",
                        title: "临时笔记",
                        color: kraftBook,
                        image: nil,
                        count: tempSessions.count
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .frostCard(20)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func courseRow(rowKey: String, title: String, color: RGB, image: UIImage?, count: Int) -> some View {
        HStack(spacing: 14) {
            DefaultCover(title: "", book: color, image: image, showsShadow: true)
                .frame(width: 46, height: 69)
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .named("CourseZoomSpace"))
                } action: { frame in
                    onRowFrame?(rowKey, frame)
                }
                .onDisappear {
                    onRowDisappear?(rowKey)
                }

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(recordedCountText(count))
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white.opacity(0.60))
        }
        .padding(.horizontal, 16)
        .frame(height: 89)
        .contentShape(Rectangle())
    }
}
