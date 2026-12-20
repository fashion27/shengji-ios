import SJCore
import SwiftUI

/// 首页传送带舞台：Animatable 逐帧重算 ringPoses，支持跟手拖动、甩动、点书脊、减弱动态效果。
struct HomeBookStage: View, Equatable {
    static func == (lhs: HomeBookStage, rhs: HomeBookStage) -> Bool {
        lhs.books == rhs.books
            && lhs.selectedIndex == rhs.selectedIndex
            && lhs.isRecording == rhs.isRecording
            && lhs.isLocked == rhs.isLocked
            && lhs.now == rhs.now
            && lhs.tilt == rhs.tilt
            && lhs.hiddenBookID == rhs.hiddenBookID
            && lhs.accessibilityText == rhs.accessibilityText
    }
    let books: [HomeBook]
    let selectedIndex: Int
    let isRecording: Bool
    let isLocked: Bool
    let now: Date
    let tilt: CGSize
    let onDragStateChanged: (Bool) -> Void
    let onSettled: (Int) -> Void
    let onPositionChanged: (Double) -> Void
    let onTapMain: (HomeBook) -> Void
    let onLockedInteraction: () -> Void
    var hiddenBookID: String? = nil
    var accessibilityText: String = ""
    var onBookFrame: ((HomeBook, CGRect) -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position: Double = 0
    @State private var dragStartPosition: Double? = nil
    @State private var isDragging = false
    @State private var isAnimating = false
    @State private var animToken = 0
    @State private var animFrom: Double = 0
    @State private var animTo: Double = 0
    @State private var animStart: Date? = nil
    @State private var animDuration: Double = 0.5
    @State private var animTargetIndex: Int? = nil
    @GestureState private var gestureActive = false
    @State private var rubberBandOffset: CGFloat = 0
    @State private var feedbackTick = 0
    @State private var lastRoundedIndex = 0

    init(
        books: [HomeBook],
        selectedIndex: Int,
        isRecording: Bool,
        isLocked: Bool,
        now: Date,
        tilt: CGSize,
        onDragStateChanged: @escaping (Bool) -> Void,
        onSettled: @escaping (Int) -> Void,
        onPositionChanged: @escaping (Double) -> Void,
        onTapMain: @escaping (HomeBook) -> Void,
        onLockedInteraction: @escaping () -> Void,
        hiddenBookID: String? = nil,
        accessibilityText: String = "",
        onBookFrame: ((HomeBook, CGRect) -> Void)? = nil
    ) {
        self.books = books
        self.selectedIndex = selectedIndex
        self.isRecording = isRecording
        self.isLocked = isLocked
        self.now = now
        self.tilt = tilt
        self.onDragStateChanged = onDragStateChanged
        self.onSettled = onSettled
        self.onPositionChanged = onPositionChanged
        self.onTapMain = onTapMain
        self.onLockedInteraction = onLockedInteraction
        self.hiddenBookID = hiddenBookID
        self.accessibilityText = accessibilityText
        self.onBookFrame = onBookFrame
        _position = State(initialValue: Double(max(0, min(max(0, books.count - 1), selectedIndex))))
        _lastRoundedIndex = State(initialValue: selectedIndex)
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let scale = min(1.0, max(0.72, geo.size.height / 330.0)) * (w / 390.0)
            let s = min(w / 390.0, max(0.72, geo.size.height / 330.0))
            let stageHeight = geo.size.height
            let baselineY = min(stageHeight, 314.0 * s)

            ZStack(alignment: .topLeading) {
                if reduceMotion {
                    reduceMotionBody(stageWidth: w, scale: s, baselineY: baselineY)
                } else {
                    HomeRingAnimatableCanvas(
                        books: books,
                        position: position,
                        scale: s,
                        baselineY: baselineY,
                        now: now,
                        tilt: tilt,
                        hiddenBookID: hiddenBookID,
                        onBookFrame: onBookFrame
                    )
                    .offset(x: rubberBandOffset)
                }

                // 透明点按热区：主书打开课程页，右边书脊移到正中
                hitTargets(stageWidth: w, scale: s, baselineY: baselineY)
            }
            .frame(width: w, height: stageHeight, alignment: .topLeading)
            .mask(
                Rectangle()
                    .frame(width: w, height: stageHeight + 180)
                    .offset(y: -40)
            )
            .contentShape(Rectangle())
            .gesture(dragGesture(scale: scale))
        }
        .sensoryFeedback(.selection, trigger: feedbackTick)
        .onChange(of: gestureActive) { old, active in
            if old && !active {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(100))
                    if isDragging && !gestureActive {
                        settleNow()
                    }
                }
            }
        }
        .onChange(of: selectedIndex) { _, newIdx in
            guard !isDragging && !isAnimating else { return }
            let count = books.count
            guard count > 0 else { return }
            let currentMod = ((Int(position.rounded()) % count) + count) % count
            if currentMod == newIdx { return }
            // 选最短路径移过去
            var delta = newIdx - currentMod
            if delta > count / 2 { delta -= count }
            if delta < -count / 2 { delta += count }
            let target = position.rounded() + Double(delta)
            if reduceMotion {
                withAnimation(.easeInOut(duration: 0.25)) {
                    position = Double(newIdx)
                }
            } else {
                withAnimation(.smooth(duration: 0.5)) {
                    position = target
                }
            }
            onPositionChanged(target)
        }
        .onChange(of: books.map(\.id)) { _, _ in
            guard !isDragging && !isAnimating, !books.isEmpty else { return }
            let clamped = max(0, min(books.count - 1, selectedIndex))
            position = Double(clamped)
            lastRoundedIndex = clamped
            onPositionChanged(position)
        }
        .onDisappear {
            settleNow()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
        .accessibilityAdjustableAction { direction in
            guard !isLocked else { return }
            if isRecording {
                onLockedInteraction()
                return
            }
            guard books.count > 1 else { return }
            let step = direction == .increment ? 1 : -1
            let next = ((selectedIndex + step) % books.count + books.count) % books.count
            let target = position.rounded() + Double(step)
            animateTo(target: target, settledIndex: next, duration: 0.5)
        }
    }

    private var accessibilitySummary: String {
        if !accessibilityText.isEmpty { return accessibilityText }
        guard books.indices.contains(selectedIndex) else { return "书架" }
        return displayCourseName(books[selectedIndex].title)
    }

    private func currentVisualPosition() -> Double {
        guard isAnimating, let start = animStart, animDuration > 0 else { return position }
        let t = max(0, min(1, Date().timeIntervalSince(start) / animDuration))
        let eased = t < 0.5 ? (2 * t * t) : (1 - pow(-2 * t + 2, 2) / 2)
        return animFrom + (animTo - animFrom) * eased
    }

    private func settleNow() {
        guard isAnimating || isDragging else { return }
        animToken += 1
        let wasRecording = isRecording
        if wasRecording {
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                rubberBandOffset = 0
            }
            isAnimating = false
            isDragging = false
            animStart = nil
            animTargetIndex = nil
            dragStartPosition = nil
            onDragStateChanged(false)
            return
        }
        let count = books.count
        let targetIdx: Int? = count > 0
            ? (((animTargetIndex ?? Int(position.rounded())) % count) + count) % count
            : nil
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            if let targetIdx {
                position = Double(targetIdx)
            }
            rubberBandOffset = 0
        }
        isAnimating = false
        isDragging = false
        animStart = nil
        animTargetIndex = nil
        dragStartPosition = nil
        if let targetIdx {
            lastRoundedIndex = targetIdx
            onPositionChanged(Double(targetIdx))
            onSettled(targetIdx)
        }
        onDragStateChanged(false)
    }

    private func animateTo(target: Double, settledIndex: Int, duration: Double) {
        let count = books.count
        guard count > 0 else { return }
        let modIdx = ((settledIndex % count) + count) % count
        let startFrom = isAnimating ? currentVisualPosition() : position
        animToken += 1
        let myToken = animToken
        animFrom = startFrom
        animTo = reduceMotion ? Double(modIdx) : target
        animStart = Date()
        animDuration = reduceMotion ? 0.25 : duration
        animTargetIndex = modIdx
        isAnimating = true
        onDragStateChanged(true)
        feedbackTick += 1

        let anim: Animation = reduceMotion ? .easeInOut(duration: 0.25) : .smooth(duration: duration)
        withAnimation(anim) {
            position = animTo
        } completion: {
            guard myToken == animToken else { return }
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                position = Double(modIdx)
            }
            isAnimating = false
            animStart = nil
            animTargetIndex = nil
            lastRoundedIndex = modIdx
            onPositionChanged(Double(modIdx))
            onSettled(modIdx)
            onDragStateChanged(false)
        }
    }

    @ViewBuilder
    private func reduceMotionBody(stageWidth: CGFloat, scale: CGFloat, baselineY: CGFloat) -> some View {
        let count = books.count
        if count > 0 {
            let idx = ((selectedIndex % count) + count) % count
            let book = books[idx]
            let h = (count == 1 ? 333.0 : 294.0) * scale
            let isFinished = book.kind == .lesson && (book.block?.end ?? .distantFuture) <= now
            let bookColor = book.kind == .temp ? kraftBook : CourseArtStore.shared.color(for: book.title)
            let coverW = h / 1.5
            let x = 39.0 * scale
            Book3D(
                title: displayCourseName(book.title),
                book: bookColor,
                image: book.kind == .temp ? nil : CourseArtStore.shared.cover(for: book.title),
                height: h,
                theta: 14,
                depth: (count == 1 ? 26.64 : 23.52) * scale,
                faded: isFinished,
                tilt: tilt,
                shadow: true
            )
            .opacity(hiddenBookID == book.id ? 0 : 1)
            .position(x: x + coverW * 0.5, y: baselineY - h * 0.5)
            .id(book.id)
            .transition(.opacity)
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named("CourseZoomSpace"))
            } action: { frame in
                if idx == selectedIndex {
                    onBookFrame?(book, frame)
                }
            }
        }
    }

    @ViewBuilder
    private func hitTargets(stageWidth: CGFloat, scale: CGFloat, baselineY: CGFloat) -> some View {
        let count = books.count
        let poses = ringPoses(count: count, position: position) { idx in
            let b = books[idx]
            let finished = b.kind == .lesson && (b.block?.end ?? .distantFuture) <= now
            return spineHeight(id: b.id, isTemp: b.kind == .temp, finished: finished)
        }
        ForEach(Array(poses.enumerated()), id: \.offset) { _, pose in
            let book = books[pose.index]
            let h = CGFloat(pose.height) * scale
            let topY = baselineY - h
            if pose.role == .main && abs(pose.x - 39.0) < 40 {
                let w = max(120, h / 1.5)
                Color.clear
                    .frame(width: w, height: h)
                    .contentShape(Rectangle())
                    .position(x: CGFloat(pose.x) * scale + w * 0.5, y: topY + h * 0.5)
                    .onTapGesture {
                        guard !isLocked else { return }
                        onTapMain(book)
                    }
            } else if pose.role == .next || pose.role == .shelf {
                let steps = ((pose.index - ((Int(position.rounded()) % max(1, count)) + max(1, count)) % max(1, count)) + count) % count
                if steps > 0 {
                    Color.clear
                        .frame(width: 44, height: h)
                        .contentShape(Rectangle())
                        .position(x: CGFloat(pose.x) * scale + 22, y: topY + h * 0.5)
                        .onTapGesture {
                            guard !isLocked else { return }
                            if isRecording {
                                onLockedInteraction()
                                return
                            }
                            let duration = 0.5 + 0.08 * Double(steps - 1)
                            let nextPos = position.rounded() + Double(steps)
                            let modIdx = ((Int(nextPos.rounded()) % count) + count) % count
                            animateTo(target: nextPos, settledIndex: modIdx, duration: duration)
                        }
                }
            }
        }
    }

    private func dragGesture(scale: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .updating($gestureActive) { _, state, _ in
                state = true
            }
            .onChanged { value in
                guard !isLocked else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                if !isDragging {
                    guard abs(dx) > abs(dy) * 1.2 else { return }
                    if isRecording {
                        isDragging = true
                        onDragStateChanged(true)
                        onLockedInteraction()
                    } else {
                        guard books.count > 1 else { return }
                        isDragging = true
                        let startPos = isAnimating ? currentVisualPosition() : position
                        if isAnimating {
                            animToken += 1
                            isAnimating = false
                            animStart = nil
                            animTargetIndex = nil
                            var tx = Transaction()
                            tx.disablesAnimations = true
                            withTransaction(tx) {
                                position = startPos
                            }
                        }
                        dragStartPosition = startPos
                        onDragStateChanged(true)
                    }
                }

                if isRecording {
                    let clamped = max(-18, min(18, dx * 0.25))
                    rubberBandOffset = clamped
                    return
                }

                let start = dragStartPosition ?? position
                let next = start + ringOffset(dx: Double(dx))
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    position = next
                }
                onPositionChanged(next)

                let count = books.count
                if count > 0 {
                    let rounded = ((Int(next.rounded()) % count) + count) % count
                    if rounded != lastRoundedIndex {
                        lastRoundedIndex = rounded
                        feedbackTick += 1
                    }
                }
            }
            .onEnded { value in
                guard isDragging else { return }
                isDragging = false

                if isRecording {
                    onDragStateChanged(false)
                    withAnimation(.spring(duration: 0.35, bounce: 0.2)) {
                        rubberBandOffset = 0
                    }
                    return
                }

                let start = dragStartPosition ?? position
                dragStartPosition = nil
                let count = books.count
                guard count > 0 else {
                    onDragStateChanged(false)
                    return
                }
                let baseIdx = Int(start.rounded())
                let settledRaw = ringSettle(
                    from: baseIdx,
                    dx: Double(value.translation.width),
                    predictedDx: Double(value.predictedEndTranslation.width)
                )
                let modIdx = ((settledRaw % count) + count) % count
                animateTo(target: Double(settledRaw), settledIndex: modIdx, duration: 0.5)
            }
    }
}

/// 逐帧插值书环的 Animatable 视图
private struct HomeRingAnimatableCanvas: View, Animatable {
    let books: [HomeBook]
    var position: Double
    let scale: CGFloat
    let baselineY: CGFloat
    let now: Date
    let tilt: CGSize
    let hiddenBookID: String?
    let onBookFrame: ((HomeBook, CGRect) -> Void)?

    var animatableData: Double {
        get { position }
        set { position = newValue }
    }

    private func zPriority(_ role: BookPose.Role) -> Double {
        switch role {
        case .next: return 4
        case .main: return 3
        case .shelf: return 2
        case .incoming: return 1
        }
    }

    var body: some View {
        let poses = ringPoses(count: books.count, position: position) { idx in
            let b = books[idx]
            let finished = b.kind == .lesson && (b.block?.end ?? .distantFuture) <= now
            return spineHeight(id: b.id, isTemp: b.kind == .temp, finished: finished)
        }
        ZStack(alignment: .topLeading) {
            ForEach(Array(poses.enumerated()), id: \.offset) { _, pose in
                let book = books[pose.index]
                let h = CGFloat(pose.height) * scale
                let d = CGFloat(pose.depth) * scale
                let x = CGFloat(pose.x) * scale
                let finished = book.kind == .lesson && (book.block?.end ?? .distantFuture) <= now
                let color = book.kind == .temp ? kraftBook : CourseArtStore.shared.color(for: book.title)
                let image = book.kind == .temp ? nil : CourseArtStore.shared.cover(for: book.title)

                Book3D(
                    title: displayCourseName(book.title),
                    book: color,
                    image: image,
                    height: h,
                    theta: pose.theta,
                    depth: d,
                    faded: finished,
                    tilt: pose.role == .main ? tilt : .zero,
                    shadow: true
                )
                .opacity(hiddenBookID == book.id ? 0 : 1)
                .offset(x: x, y: baselineY - h)
                .zIndex(zPriority(pose.role))
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .named("CourseZoomSpace"))
                } action: { frame in
                    if pose.role == .main {
                        onBookFrame?(book, frame)
                    }
                }
            }
        }
    }
}
