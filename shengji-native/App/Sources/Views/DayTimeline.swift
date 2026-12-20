import SJCore
import SwiftUI

/// 一天的时间轴：按 layoutDay 精确摆放 4 种状态的课卡、现在时间线、并排与“还有 N 节”。
struct DayTimeline: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI
    let day: Date
    let cards: [DayCard]
    let now: Date
    let onOpenLesson: (ClassSession) -> Void
    let onTapUpcomingToday: (DayCard) -> Void

    private var layout: DayLayout {
        layoutDay(cards, day: day)
    }

    private var isToday: Bool {
        Calendar.current.isDate(day, inSameDayAs: now)
    }

    private var nowY: CGFloat? {
        guard isToday else { return nil }
        let start = Calendar.current.startOfDay(for: day)
        let hours = now.timeIntervalSince(start) / 3600.0
        guard hours >= Double(layout.firstHour) && hours <= Double(layout.lastHour) else { return nil }
        return 12 + CGFloat(hours - Double(layout.firstHour)) * 50.0
    }

    private var unfinishedMap: [String: Bool] {
        ui.effectiveUnfinished(controller)
    }

    private var initialScrollHour: Int {
        if isToday {
            let h = Calendar.current.component(.hour, from: now)
            return max(layout.firstHour, h - 2)
        }
        if let first = cards.first {
            let h = Calendar.current.component(.hour, from: first.start)
            return max(layout.firstHour, h - 1)
        }
        return layout.firstHour
    }

    var body: some View {
        let totalHours = max(1, layout.lastHour - layout.firstHour)
        let totalHeight = CGFloat(totalHours) * 50.0 + 24.0

        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                GeometryReader { geo in
                    let areaWidth = max(100, geo.size.width - 66 - 16)
                    ZStack(alignment: .topLeading) {
                        // 钟点标签与细线
                        ForEach(layout.firstHour...layout.lastHour, id: \.self) { hour in
                            let y = 12 + CGFloat(hour - layout.firstHour) * 50.0
                            let nearNow = nowY.map { abs($0 - y) < 24 } ?? false
                            if !nearNow {
                                Text(String(format: "%02d:00", hour))
                                    .font(.system(size: 12.5).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.90))
                                    .position(x: 38, y: y)
                            }
                            Rectangle()
                                .fill(Color.white.opacity(0.10))
                                .frame(width: areaWidth, height: 0.5)
                                .offset(x: 66, y: y)
                                .id("h-\(hour)")
                        }

                        // 现在时间横线：有两列时不画横线（只留胶囊），单列只画没有卡片覆盖的段
                        if let nowY {
                            let hm = hourMinute.string(from: now)
                            let nowRelY = Double(nowY - 12)
                            let covering = layout.cards.filter { placed in
                                let top = placed.top
                                let bottom = placed.top + placed.height
                                return nowRelY >= top && nowRelY <= bottom
                            }
                            let hasTwoColumnsAtNow = covering.contains { $0.columns == 2 }
                            if covering.isEmpty && !hasTwoColumnsAtNow {
                                Rectangle()
                                    .fill(Color.paper)
                                    .frame(width: areaWidth, height: 1.5)
                                    .offset(x: 66, y: nowY - 0.75)
                            }
                            Text(hm)
                                .font(.system(size: 12, weight: .bold).monospacedDigit())
                                .foregroundStyle(Color.ink)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.paper, in: Capsule())
                                .offset(x: 8, y: nowY - 10)
                        }

                        // 课卡
                        ForEach(layout.cards, id: \.card.id) { placed in
                            let colWidth = placed.columns == 2 ? (areaWidth - 6) / 2 : areaWidth
                            let x = 66 + (placed.columns == 2 && placed.column == 1 ? colWidth + 6 : 0)
                            let y = 12 + CGFloat(placed.top)
                            let h = CGFloat(placed.height)
                            cardView(placed, width: colWidth, height: h)
                                .frame(width: colWidth, height: h)
                                .offset(x: x, y: y)
                        }
                    }
                    .frame(width: geo.size.width, height: totalHeight, alignment: .topLeading)
                }
                .frame(height: totalHeight)
                .padding(.bottom, controller.isInClass ? 180 : 110)
            }
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            .onAppear {
                proxy.scrollTo("h-\(initialScrollHour)", anchor: .top)
            }
            .onChange(of: day) { _, _ in
                proxy.scrollTo("h-\(initialScrollHour)", anchor: .top)
            }
        }
    }

    @ViewBuilder
    private func cardView(_ placed: PlacedCard, width: CGFloat, height: CGFloat) -> some View {
        let card = placed.card
        let twoCol = placed.columns == 2

        if !placed.more.isEmpty {
            Menu {
                ForEach(placed.more) { extra in
                    let extraSessions = extra.sessionIDs.compactMap { id in
                        controller.historySessions.first(where: { $0.id == id })
                    }.sorted { $0.startedAt < $1.startedAt }
                    if extra.kind == .recorded && extraSessions.count > 1 {
                        Menu("\(displayCourseName(extra.title)) · \(hourMinute.string(from: extra.start))") {
                            ForEach(extraSessions) { s in
                                Button("\(lessonName(s)) · \(hourMinute.string(from: s.startedAt))") {
                                    onOpenLesson(s)
                                }
                            }
                        }
                    } else {
                        Button("\(displayCourseName(extra.title)) · \(hourMinute.string(from: extra.start))") {
                            handleTap(extra)
                        }
                    }
                }
            } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.white.opacity(0.12))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(Color.white.opacity(0.14), lineWidth: 0.5)
                        )
                    Text("还有 \(placed.more.count) 节")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            .buttonStyle(.plain)
        } else {
            let sessions = card.sessionIDs.compactMap { id in
                controller.historySessions.first(where: { $0.id == id })
            }
            if card.kind == .recorded && sessions.count > 1 {
                Menu {
                    ForEach(sessions) { s in
                        Button("\(hourMinute.string(from: s.startedAt)) · \(lessonName(s))") {
                            onOpenLesson(s)
                        }
                    }
                } label: {
                    cardContent(card, sessions: sessions, twoCol: twoCol)
                }
                .buttonStyle(.plain)
            } else {
                let tappable = card.kind == .recorded || card.kind == .recording || (card.kind == .upcoming && isToday)
                if tappable {
                    Button {
                        handleTap(card)
                    } label: {
                        cardContent(card, sessions: sessions, twoCol: twoCol)
                    }
                    .buttonStyle(.plain)
                } else {
                    cardContent(card, sessions: sessions, twoCol: twoCol)
                }
            }
        }
    }

    private func cardContent(_ card: DayCard, sessions: [ClassSession], twoCol: Bool) -> some View {
        let isTemp = isTempLessonTitle(card.title)
        let color = isTemp ? kraftBook : CourseArtStore.shared.color(for: card.title)
        let title = isTemp ? "临时笔记" : displayCourseName(card.title)
        let isMissed = card.kind == .missed
        let timeStr = "\(hourMinute.string(from: card.start))–\(hourMinute.string(from: card.end))"
        let hasRollcall = sessions.contains { !controller.rollcallMarks(in: $0).isEmpty }
        let isUploading = sessions.contains { controller.study.activeID == $0.id }
        let isUnfinished = sessions.contains { unfinishedMap[$0.id] != nil }

        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        return HStack(spacing: twoCol ? 8 : 13) {
            DefaultCover(
                title: "",
                book: color,
                image: isTemp ? nil : CourseArtStore.shared.cover(for: card.title),
                showsShadow: !isMissed
            )
            .frame(width: twoCol ? 28 : 36, height: twoCol ? 42 : 54)
            .opacity(isMissed ? 0.85 : 1.0)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: twoCol ? 15 : 17, weight: .bold))
                        .foregroundStyle(.white.opacity(isMissed ? 0.82 : 1.0))
                        .lineLimit(1)
                    if !twoCol {
                        Spacer(minLength: 4)
                        Text(timeStr)
                            .font(.system(size: 13).monospacedDigit())
                            .foregroundStyle(.white.opacity(isMissed ? 0.82 : 1.0))
                            .lineLimit(1)
                    }
                }

                // 第二行
                switch card.kind {
                case .recording:
                    DayRecordingClockText(clock: controller.clock, twoCol: twoCol)
                case .recorded:
                    if !twoCol {
                        HStack(spacing: 5) {
                            if sessions.count > 1 {
                                Text("\(sessions.count) 段")
                            } else if let first = sessions.first {
                                Text(lessonName(first))
                            }
                            if hasRollcall {
                                Image(systemName: "hand.raised.fill")
                                    .font(.caption)
                            }
                            if isUploading {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(.white)
                            } else if isUnfinished {
                                Image(systemName: "icloud.and.arrow.up")
                                    .font(.caption)
                            }
                        }
                        .font(.system(size: 14))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    }
                case .missed:
                    if !twoCol {
                        Text("未录")
                            .font(.system(size: 14))
                            .foregroundStyle(.white.opacity(0.82))
                            .lineLimit(1)
                    }
                case .upcoming:
                    EmptyView()
                }
            }
        }
        .padding(.horizontal, twoCol ? 8 : 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background {
            if card.kind == .recorded || card.kind == .recording {
                shape.fill(Color.white.opacity(0.12))
            }
        }
        .overlay {
            switch card.kind {
            case .recorded:
                shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
            case .recording:
                shape.strokeBorder(Color.white.opacity(0.75), lineWidth: 1.5)
            case .upcoming:
                shape.strokeBorder(Color.white.opacity(0.38), lineWidth: 1)
            case .missed:
                shape.strokeBorder(
                    Color.white.opacity(0.32),
                    style: StrokeStyle(lineWidth: 1, dash: [4, 4])
                )
            }
        }
        .contentShape(shape)
    }

    private func handleTap(_ card: DayCard) {
        switch card.kind {
        case .recorded:
            if let firstID = card.sessionIDs.first,
               let s = controller.historySessions.first(where: { $0.id == firstID }) {
                onOpenLesson(s)
            }
        case .recording:
            ui.showClass = true
        case .upcoming:
            if isToday {
                onTapUpcomingToday(card)
            }
        case .missed:
            break
        }
    }
}

private struct DayRecordingClockText: View {
    @ObservedObject var clock: ClassClock
    let twoCol: Bool

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(Color.white)
                .frame(width: 7, height: 7)
            Text(twoCol ? recordingClock(clock.elapsedSeconds) : "正在录 \(recordingClock(clock.elapsedSeconds))")
                .font(.system(size: twoCol ? 12 : 14).monospacedDigit())
                .foregroundStyle(.white)
                .lineLimit(1)
        }
    }
}
