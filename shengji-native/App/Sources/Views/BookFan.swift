import SJCore
import SwiftUI

/// 书架扇形书摞：256pt 高，底边对齐，Animatable 线性插值，两头 1/3 阻尼，不循环。
struct BookFan: View {
    let courses: [ShelfCourse]
    let selectedIndex: Int
    let onSettled: (Int) -> Void
    let onTapFront: (ShelfCourse) -> Void
    var hiddenCourseKey: String? = nil
    var zoomDimProgress: Double = 0
    var onFrontFrame: ((ShelfCourse, CGRect) -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position: Double = 0
    @State private var dragStart: Double? = nil
    @State private var isDragging = false
    @State private var feedbackTick = 0
    @State private var lastIndex = 0

    init(
        courses: [ShelfCourse],
        selectedIndex: Int,
        onSettled: @escaping (Int) -> Void,
        onTapFront: @escaping (ShelfCourse) -> Void,
        hiddenCourseKey: String? = nil,
        zoomDimProgress: Double = 0,
        onFrontFrame: ((ShelfCourse, CGRect) -> Void)? = nil
    ) {
        self.courses = courses
        self.selectedIndex = selectedIndex
        self.onSettled = onSettled
        self.onTapFront = onTapFront
        self.hiddenCourseKey = hiddenCourseKey
        self.zoomDimProgress = zoomDimProgress
        self.onFrontFrame = onFrontFrame
        _position = State(initialValue: Double(max(0, min(max(0, courses.count - 1), selectedIndex))))
        _lastIndex = State(initialValue: selectedIndex)
    }

    var body: some View {
        VStack(spacing: 14) {
            GeometryReader { geo in
                let scale = geo.size.width / 390.0
                BookFanAnimatableStage(
                    courses: courses,
                    position: position,
                    scale: scale,
                    hiddenCourseKey: hiddenCourseKey,
                    zoomDimProgress: zoomDimProgress,
                    onFrontFrame: onFrontFrame,
                    onTapIndex: { idx in
                        if idx == selectedIndex {
                            onTapFront(courses[idx])
                        } else {
                            feedbackTick += 1
                            if reduceMotion {
                                withAnimation(.easeInOut(duration: 0.25)) { position = Double(idx) }
                            } else {
                                withAnimation(.smooth(duration: 0.35)) { position = Double(idx) }
                            }
                            lastIndex = idx
                            onSettled(idx)
                        }
                    }
                )
                .contentShape(Rectangle())
                .gesture(dragGesture)
            }
            .frame(height: 256)

            // 圆点指示（超过 8 本不画）
            if courses.count > 1 && courses.count <= 8 {
                HStack(spacing: 6) {
                    ForEach(0..<courses.count, id: \.self) { idx in
                        Capsule()
                            .fill(idx == selectedIndex ? Color.white : Color.white.opacity(0.40))
                            .frame(width: idx == selectedIndex ? 16 : 6, height: 6)
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: selectedIndex)
                    }
                }
                .accessibilityHidden(true)
            }
        }
        .sensoryFeedback(.selection, trigger: feedbackTick)
        .onChange(of: selectedIndex) { _, next in
            guard !isDragging else { return }
            let clamped = max(0, min(max(0, courses.count - 1), next))
            guard abs(position - Double(clamped)) > 0.001 else { return }
            if reduceMotion {
                withAnimation(.easeInOut(duration: 0.25)) { position = Double(clamped) }
            } else {
                withAnimation(.smooth(duration: 0.35)) { position = Double(clamped) }
            }
            lastIndex = clamped
        }
        .onChange(of: courses.map(\.key)) { _, _ in
            let clamped = max(0, min(max(0, courses.count - 1), selectedIndex))
            position = Double(clamped)
            lastIndex = clamped
        }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                guard courses.count > 1 else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                if !isDragging {
                    guard abs(dx) > abs(dy) * 1.15 else { return }
                    isDragging = true
                    dragStart = position
                }
                let start = dragStart ?? position
                let maxPos = Double(max(0, courses.count - 1))
                var next = start - Double(dx) / 150.0
                if next < 0 {
                    next /= 3.0
                } else if next > maxPos {
                    next = maxPos + (next - maxPos) / 3.0
                }
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) {
                    position = next
                }
                let rounded = max(0, min(courses.count - 1, Int(next.rounded())))
                if rounded != lastIndex {
                    lastIndex = rounded
                    feedbackTick += 1
                }
            }
            .onEnded { value in
                guard isDragging else { return }
                isDragging = false
                let start = dragStart ?? position
                dragStart = nil
                guard !courses.isEmpty else { return }
                let predictedDelta = -Double(value.predictedEndTranslation.width) / 150.0
                let clampedDelta = max(-2.0, min(2.0, predictedDelta.rounded()))
                let target = max(0, min(courses.count - 1, Int((start + clampedDelta).rounded())))
                if reduceMotion {
                    withAnimation(.easeInOut(duration: 0.25)) { position = Double(target) }
                } else {
                    withAnimation(.smooth(duration: 0.35)) { position = Double(target) }
                }
                lastIndex = target
                onSettled(target)
            }
    }
}

private struct BookFanAnimatableStage: View, Animatable {
    let courses: [ShelfCourse]
    var position: Double
    let scale: CGFloat
    let hiddenCourseKey: String?
    let zoomDimProgress: Double
    let onFrontFrame: ((ShelfCourse, CGRect) -> Void)?
    let onTapIndex: (Int) -> Void

    var animatableData: Double {
        get { position }
        set { position = newValue }
    }

    private struct SlotGeom {
        let left: Double
        let width: Double
        let angle: Double
        let opacity: Double
    }

    private func geometry(for delta: Double) -> SlotGeom {
        // −2 / −1 / 0 / +1 / +2 → 左边缘 22 / 62 / 120 / 216 / 272；宽 96 / 112 / 150 / 112 / 96；转角 −3 / 0 / 0 / 0 / +3
        let stops: [(d: Double, left: Double, w: Double, a: Double, op: Double)] = [
            (-3, 22, 96, -3, 0),
            (-2, 22, 96, -3, 1),
            (-1, 62, 112, 0, 1),
            (0, 120, 150, 0, 1),
            (1, 216, 112, 0, 1),
            (2, 272, 96, 3, 1),
            (3, 272, 96, 3, 0),
        ]
        if delta <= stops.first!.d { return SlotGeom(left: 22, width: 96, angle: -3, opacity: 0) }
        if delta >= stops.last!.d { return SlotGeom(left: 272, width: 96, angle: 3, opacity: 0) }
        for i in 0..<(stops.count - 1) {
            let a = stops[i]
            let b = stops[i + 1]
            if delta >= a.d && delta <= b.d {
                let t = (delta - a.d) / (b.d - a.d)
                return SlotGeom(
                    left: a.left + (b.left - a.left) * t,
                    width: a.w + (b.w - a.w) * t,
                    angle: a.a + (b.a - a.a) * t,
                    opacity: a.op + (b.op - a.op) * t
                )
            }
        }
        return SlotGeom(left: 120, width: 150, angle: 0, opacity: 1)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(courses.enumerated()), id: \.element.id) { idx, course in
                let delta = Double(idx) - position
                let g = geometry(for: delta)
                if g.opacity > 0.01 {
                    let w = CGFloat(g.width) * scale
                    let h = w * 1.5
                    let x = CGFloat(g.left) * scale
                    let y = 256.0 - h
                    let color = CourseArtStore.shared.color(for: course.title)
                    let isFront = abs(delta) < 0.01
                    let backDim = isFront ? 0.0 : (0.12 * zoomDimProgress)
                    let backScale = isFront ? 1.0 : (1.0 - 0.03 * zoomDimProgress)
                    let z = 100.0 - abs(delta) * 10.0

                    DefaultCover(
                        title: displayCourseName(course.title),
                        book: color,
                        image: CourseArtStore.shared.cover(for: course.title),
                        showsShadow: true
                    )
                    .frame(width: w, height: h)
                    .overlay(Color.black.opacity(backDim))
                    .scaleEffect(backScale, anchor: .bottom)
                    .rotationEffect(.degrees(g.angle), anchor: .bottom)
                    .opacity(hiddenCourseKey == course.key ? 0 : g.opacity)
                    .offset(x: x, y: y)
                    .zIndex(z)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onTapIndex(idx)
                    }
                    .onGeometryChange(for: CGRect.self) { proxy in
                        proxy.frame(in: .named("CourseZoomSpace"))
                    } action: { frame in
                        if isFront {
                            onFrontFrame?(course, frame)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
