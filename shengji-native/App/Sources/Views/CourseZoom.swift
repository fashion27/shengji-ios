import SJCore
import SwiftUI

struct CourseRef: Hashable {
    let key: String
    let title: String
    let semester: Semester
    let isTemp: Bool
}

@MainActor
final class CourseZoom: ObservableObject {
    enum Phase: Equatable {
        case idle
        case opening
        case open
        case closing
    }

    @Published var phase: Phase = .idle
    @Published var target: CourseRef? = nil
    @Published var sourceRect: CGRect? = nil
    @Published var fromShelfFront: Bool = false
    @Published var fromHome: Bool = false
    @Published var progress: Double = 0
    @Published var twistAngle: Double = 0
    @Published var navPath: [String] = []
    @Published var dragX: CGFloat = 0

    private var pendingClose = false
    private var openDuration: Double { fromShelfFront ? 0.32 : 0.40 }

    var isVisible: Bool { phase != .idle && target != nil }
    var hiddenCourseKey: String? { isVisible ? target?.key : nil }

    func open(_ ref: CourseRef, from rect: CGRect?, fromShelfFront: Bool = false, fromHome: Bool = false, reduceMotion: Bool) {
        guard phase == .idle else { return }
        self.target = ref
        self.sourceRect = rect
        self.fromShelfFront = fromShelfFront
        self.fromHome = fromHome
        self.pendingClose = false
        self.navPath = []
        self.dragX = 0
        self.twistAngle = 0
        self.progress = 0
        self.phase = .opening

        let dur = reduceMotion ? 0.25 : openDuration
        withAnimation(reduceMotion ? .easeInOut(duration: dur) : .linear(duration: dur)) {
            self.progress = 1
        } completion: { [weak self] in
            guard let self, self.phase == .opening else { return }
            if self.pendingClose {
                self.pendingClose = false
                self.phase = .open
                self.close(reduceMotion: reduceMotion)
                return
            }
            self.phase = .open
            if !reduceMotion {
                withAnimation(.easeInOut(duration: 0.25)) {
                    self.twistAngle = 6
                } completion: { [weak self] in
                    guard let self, self.phase == .open else { return }
                    withAnimation(.easeInOut(duration: 0.25)) {
                        self.twistAngle = 0
                    }
                }
            }
        }
    }

    func close(reduceMotion: Bool) {
        if phase == .opening {
            pendingClose = true
            return
        }
        guard phase == .open else { return }
        phase = .closing
        let dur = reduceMotion ? 0.25 : (sourceRect != nil ? 0.30 : 0.25)
        withAnimation(reduceMotion ? .easeInOut(duration: dur) : .linear(duration: dur)) {
            self.progress = 0
            self.dragX = 0
        } completion: { [weak self] in
            guard let self, self.phase == .closing else { return }
            self.forceCloseImmediately()
        }
    }

    func forceCloseImmediately() {
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            self.phase = .idle
            self.target = nil
            self.sourceRect = nil
            self.progress = 0
            self.twistAngle = 0
            self.pendingClose = false
            self.dragX = 0
            self.navPath = []
        }
    }
}

/// 课程页放大覆盖层：放在每个标签根 ZStack 的上层，不抢占上课页导航栈。
struct CourseZoomOverlay: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI
    @ObservedObject var zoom: CourseZoom
    let now: Date

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var swipingBack = false

    var body: some View {
        if let target = zoom.target, zoom.phase != .idle {
            GeometryReader { geo in
                CourseZoomFrame(
                    controller: controller,
                    ui: ui,
                    zoom: zoom,
                    target: target,
                    now: now,
                    screenSize: geo.size,
                    progress: zoom.progress,
                    reduceMotion: reduceMotion
                )
                .simultaneousGesture(edgeSwipeBackGesture)
            }
            .ignoresSafeArea()
        }
    }

    private var edgeSwipeBackGesture: some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                guard zoom.phase == .open, zoom.navPath.isEmpty else { return }
                if !swipingBack {
                    guard value.startLocation.x <= 24,
                          value.translation.width > abs(value.translation.height) * 1.2 else {
                        return
                    }
                    swipingBack = true
                }
                zoom.dragX = max(0, value.translation.width)
            }
            .onEnded { value in
                guard swipingBack else { return }
                swipingBack = false
                if value.translation.width > 100 || value.predictedEndTranslation.width > 200 {
                    zoom.close(reduceMotion: reduceMotion)
                } else {
                    withAnimation(.spring(duration: 0.3, bounce: 0.1)) {
                        zoom.dragX = 0
                    }
                }
            }
    }
}

private struct CourseZoomFrame: View, Animatable {
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI
    @ObservedObject var zoom: CourseZoom
    let target: CourseRef
    let now: Date
    let screenSize: CGSize
    var progress: Double
    let reduceMotion: Bool

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    private func clamp(_ t: Double) -> Double {
        max(0, min(1, t))
    }

    private func ease(_ t: Double) -> Double {
        t < 0.5 ? (4 * t * t * t) : (1 - pow(-2 * t + 2, 3) / 2)
    }

    var body: some View {
        let p = clamp(progress)
        let color = target.isTemp ? kraftBook : CourseArtStore.shared.color(for: target.title)

        ZStack(alignment: .topLeading) {
            Color.black
                .opacity(reduceMotion ? 0 : 0.40 * ease(clamp(p / 0.6)))
                .ignoresSafeArea()
                .allowsHitTesting(false)

            if !reduceMotion, let src = zoom.sourceRect, p < 0.999 {
                let g = ease(clamp(p / 0.6))
                let destH = screenSize.height * 1.08
                let destW = destH / 1.5
                let destX = (screenSize.width - destW) * 0.5
                let destY = (screenSize.height - destH) * 0.5

                let curW = src.width + (destW - src.width) * g
                let curH = src.height + (destH - src.height) * g
                let curX = src.minX + (destX - src.minX) * g
                let curY = src.minY + (destY - src.minY) * g
                let contentAlpha = 1.0 - clamp((p - 0.05) / 0.4)
                let flyAngle = zoom.fromHome ? (14.0 * (1.0 - ease(clamp(p / 0.4)))) : 0.0

                ZStack {
                    Color(rgb: color)
                    if contentAlpha > 0.01 {
                        CoverFront(
                            title: target.isTemp ? "临时笔记" : displayCourseName(target.title),
                            book: color,
                            image: target.isTemp ? nil : CourseArtStore.shared.cover(for: target.title),
                            width: max(1, curW)
                        )
                        .opacity(contentAlpha)
                    }
                }
                .frame(width: max(1, curW), height: max(1, curH))
                .rotation3DEffect(.degrees(flyAngle), axis: (x: 0, y: 1, z: 0), perspective: 0.4)
                .position(x: curX + curW * 0.5, y: curY + curH * 0.5)
                .allowsHitTesting(false)
            }

            let bgAlpha = reduceMotion ? p : ease(clamp((p - 0.3) / 0.5))
            let bookAlpha = reduceMotion ? p : clamp((p - 0.3) / 0.45)
            let bookScale = reduceMotion ? 1.0 : (0.85 + 0.15 * bookAlpha)
            let titleAlpha = reduceMotion ? p : clamp((p - 0.45) / 0.45)
            let titleY = reduceMotion ? 0.0 : (8.0 * (1.0 - titleAlpha))
            let listAlpha = reduceMotion ? p : clamp((p - 0.6) / 0.4)
            let listY = reduceMotion ? 0.0 : (12.0 * (1.0 - listAlpha))

            let dragScale = max(0.94, 1.0 - Double(zoom.dragX) / 2000.0)
            let dragRadius = min(34.0, zoom.dragX / 6.0)
            let noSourceClosingScale = (!reduceMotion && zoom.sourceRect == nil && zoom.phase == .closing)
                ? (0.9 + 0.1 * p) : 1.0

            NavigationStack(path: $zoom.navPath) {
                CoursePage(
                    controller: controller,
                    ui: ui,
                    course: target,
                    now: now,
                    onBack: { zoom.close(reduceMotion: reduceMotion) },
                    onOpenLesson: { session in
                        zoom.navPath.append(session.id)
                    },
                    bookOpacity: bookAlpha,
                    bookScale: bookScale,
                    titleOpacity: titleAlpha,
                    titleOffsetY: CGFloat(titleY),
                    listOpacity: listAlpha,
                    listOffsetY: CGFloat(listY),
                    backdropOpacity: bgAlpha,
                    twistAngle: zoom.twistAngle
                )
                .navigationDestination(for: String.self) { lessonID in
                    if let s = controller.historySessions.first(where: { $0.id == lessonID }) {
                        SessionDetailView(controller: controller, ui: ui, session: s)
                    } else {
                        ContentUnavailableView("找不到这节课", systemImage: "doc.questionmark")
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: dragRadius, style: .continuous))
            .scaleEffect(dragScale * noSourceClosingScale)
            .offset(x: zoom.dragX * 0.35)
            .opacity(reduceMotion ? p : (zoom.sourceRect == nil && zoom.phase == .closing ? p : 1.0))
            .allowsHitTesting(p >= 0.75)
        }
    }
}
