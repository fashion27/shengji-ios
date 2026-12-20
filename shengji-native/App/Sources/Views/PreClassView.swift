import SJCore
import SwiftUI

/// 首页：书色深档底色、传送带书环、大字课名、唯一主操作与优先级提示条。
struct PreClassView: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI
    let now: Date
    var reselectToken: Int = 0
    var onOpenCourse: ((HomeBook) -> Void)? = nil
    var onImportSchedule: (() -> Void)? = nil
    var hiddenBookID: String? = nil
    var onBookFrame: ((HomeBook, CGRect) -> Void)? = nil

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var tilt = BookTilt()

    @State private var expiration: Date? = Provision.expiration(at: Provision.bundledURL)
    @State private var starting = false
    @State private var isDragging = false
    @State private var dragPosition: Double = 0
    @State private var settledBookID: String = ""
    @State private var frozenRing: HomeRing? = nil
    @State private var lastLockedToastAt: Date = .distantPast
    @State private var displayNow: Date = Date()

    private var effectiveNow: Date {
        DemoScene.fromLaunch != nil ? now : displayNow
    }

    private var slots: [ScheduleSlot] { ui.effectiveSlots(controller) }

    private var liveRing: HomeRing {
        homeRing(
            slots: slots,
            sessions: controller.historySessions,
            recording: controller.session,
            hold: ui.homeHold,
            now: effectiveNow
        )
    }

    private var ring: HomeRing {
        if isDragging, let frozenRing {
            return frozenRing
        }
        return liveRing
    }

    private var today: [CourseOccurrence] {
        slotsToday(slots, now: effectiveNow)
    }

    private var recordingID: String? {
        recordingBookID(ring.books, recording: controller.session, today: today)
    }

    private var resolvedID: String {
        resolveHomeBook(ring, recordingID: recordingID, hold: ui.homeHold, pick: ui.homePick, now: effectiveNow)
    }

    private var selectedIndex: Int {
        if let idx = ring.books.firstIndex(where: { $0.id == resolvedID }) {
            return idx
        }
        return 0
    }

    private var settledBook: HomeBook? {
        if let found = ring.books.first(where: { $0.id == settledBookID }) {
            return found
        }
        return ring.books.indices.contains(selectedIndex) ? ring.books[selectedIndex] : ring.books.first
    }

    private var settledColor: RGB {
        guard let book = settledBook else { return kraftBook }
        return (book.kind == .temp) ? kraftBook : CourseArtStore.shared.color(for: book.title)
    }

    private var expiry: ExpiryStatus {
        ExpiryStatus.of(expiration: expiration, now: effectiveNow)
    }

    private var isLocked: Bool {
        starting || controller.statusText == "准备中"
    }

    private var hasAnyButton: Bool {
        guard let book = settledBook else { return false }
        let st = homeBookState(book, ring: ring, sessions: controller.historySessions, today: today, recordingID: recordingID, now: effectiveNow)
        return homeBookText(book, state: st, now: effectiveNow).button != .none
    }

    var body: some View {
        GeometryReader { outerGeo in
            let w = outerGeo.size.width
            let minH = outerGeo.size.height
            let s = w / 390.0
            let stageHeight = min(330.0 * s, max(240.0, minH * 0.44))

            ZStack {
                BookBackdropView(book: settledColor, tier: .deep)
                    .equatable()

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        // 顶行（高 44）
                        HStack {
                            PageTitle(text: "声记")
                            Spacer()
                            GlassIcon(systemImage: "gearshape", label: "设置") {
                                controller.modal = .settings
                            }
                        }
                        .padding(.horizontal, 24)
                        .frame(height: 44)
                        .padding(.top, 4)

                        // 日期行
                        Text(homeDateLine(slots: slots, now: effectiveNow))
                            .font(.system(size: 14))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                            .padding(.leading, 26)
                            .padding(.top, 6)

                        // 提示条（一次只显示优先级最高的一条）
                        if let banner = topBanner {
                            bannerView(banner)
                                .padding(.horizontal, 16)
                                .padding(.top, 10)
                        }

                        Spacer(minLength: 8)

                        // 书的舞台
                        let stageA11y: String = {
                            if ring.mode == .noSchedule { return "还没有课表" }
                            guard let b = settledBook else { return "书架" }
                            let st = homeBookState(b, ring: ring, sessions: controller.historySessions, today: today, recordingID: recordingID, now: effectiveNow)
                            let tx = homeBookText(b, state: st, now: effectiveNow)
                            let t = (st == .temp || st == .noSchedule) ? tx.title : displayCourseName(tx.title)
                            return [t, tx.time, tx.note].filter { !$0.isEmpty }.joined(separator: "，")
                        }()
                        HomeBookStage(
                            books: ring.books,
                            selectedIndex: selectedIndex,
                            isRecording: controller.isInClass,
                            isLocked: isLocked,
                            now: effectiveNow,
                            tilt: tilt.value,
                            onDragStateChanged: { dragging in
                                if dragging {
                                    if frozenRing == nil {
                                        frozenRing = liveRing
                                    }
                                    isDragging = true
                                    tilt.stop()
                                } else {
                                    isDragging = false
                                    frozenRing = nil
                                    updateTiltState()
                                }
                            },
                            onSettled: { newIndex in
                                guard ring.books.indices.contains(newIndex) else { return }
                                let book = ring.books[newIndex]
                                settledBookID = book.id
                                dragPosition = Double(newIndex)
                                if !controller.isInClass {
                                    ui.homePick = HomePick(id: book.id, at: Date())
                                }
                            },
                            onPositionChanged: { pos in
                                dragPosition = pos
                            },
                            onTapMain: { book in
                                handleTapMain(book)
                            },
                            onLockedInteraction: {
                                showLockedToast()
                            },
                            hiddenBookID: hiddenBookID,
                            accessibilityText: stageA11y,
                            onBookFrame: onBookFrame
                        )
                        .equatable()
                        .frame(height: stageHeight)

                        Spacer(minLength: 10)

                        // 书名文字（跨书拖动时交叉淡入淡出）
                        textBlock
                            .padding(.bottom, hasAnyButton ? 18 : 34)

                        // 主按钮
                        if let book = settledBook {
                            let state = homeBookState(book, ring: ring, sessions: controller.historySessions, today: today, recordingID: recordingID, now: effectiveNow)
                            let text = homeBookText(book, state: state, now: effectiveNow)
                            if text.button != .none {
                                actionButtons(book: book, button: text.button)
                                    .padding(.horizontal, 30)
                                    .padding(.bottom, 24)
                            }
                        }
                    }
                    .frame(minHeight: minH, alignment: .top)
                }
                .scrollEdgeEffectStyle(.soft, for: .bottom)
            }
        }
        .bookPageChrome()
        .navigationDestination(isPresented: $ui.showClass) {
            InClassView(controller: controller, ui: ui)
        }
        .onAppear {
            displayNow = now
            ui.enterHome(now: Date())
            syncMainBookTitle()
            settledBookID = resolvedID
            updateTiltState()
        }
        .onDisappear {
            ui.leaveHome(now: Date())
            tilt.stop()
        }
        .onChange(of: now) { _, next in
            displayNow = next
            guard !isDragging else { return }
            syncMainBookTitle()
            if settledBookID != resolvedID {
                settledBookID = resolvedID
            }
        }
        .onChange(of: ui.demoSlots) { _, _ in
            guard !isDragging else { return }
            syncMainBookTitle()
            settledBookID = resolvedID
        }
        .onChange(of: controller.scheduleSlots) { _, _ in
            guard !isDragging else { return }
            syncMainBookTitle()
            settledBookID = resolvedID
        }
        .onChange(of: controller.isInClass) { _, _ in
            syncMainBookTitle()
            settledBookID = resolvedID
            updateTiltState()
        }
        .onChange(of: ui.homeHold) { _, _ in
            guard !isDragging else { return }
            settledBookID = resolvedID
        }
        .onChange(of: ui.homePick) { _, _ in
            guard !isDragging else { return }
            settledBookID = resolvedID
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                displayNow = Date()
                controller.refreshCourseSuggestions(forceFill: false)
                ui.enterHome(now: Date())
                syncMainBookTitle()
                settledBookID = resolvedID
                updateTiltState()
            } else {
                ui.leaveHome(now: Date())
                tilt.stop()
            }
        }
        .onChange(of: reselectToken) { _, _ in
            if !controller.isInClass {
                ui.homePick = nil
                settledBookID = resolvedID
            }
        }
    }

    // MARK: - 文字交叉淡出

    @ViewBuilder
    private var textBlock: some View {
        let count = ring.books.count
        if count > 0 {
            let floorIdx = Int(floor(dragPosition))
            let frac = dragPosition - floor(dragPosition)
            let idxA = ((floorIdx % count) + count) % count
            let idxB = (((floorIdx + 1) % count) + count) % count

            if isDragging && count > 1 && frac > 0.001 && frac < 0.999 {
                let alphaA: Double = frac < 0.35 ? 1 : (frac > 0.65 ? 0 : (0.65 - frac) / 0.30)
                let alphaB: Double = frac < 0.35 ? 0 : (frac > 0.65 ? 1 : (frac - 0.35) / 0.30)
                ZStack(alignment: .leading) {
                    singleText(for: ring.books[idxA]).opacity(alphaA)
                    singleText(for: ring.books[idxB]).opacity(alphaB)
                }
            } else if let book = settledBook {
                singleText(for: book)
            }
        }
    }

    private func singleText(for book: HomeBook) -> some View {
        let state = homeBookState(book, ring: ring, sessions: controller.historySessions, today: today, recordingID: recordingID, now: effectiveNow)
        let text = homeBookText(book, state: state, now: effectiveNow)
        let shownTitle = (state == .temp || state == .noSchedule) ? text.title : displayCourseName(text.title)

        return VStack(alignment: .leading, spacing: 0) {
            if !text.time.isEmpty {
                Text(text.time)
                    .font(.system(size: 14, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .padding(.leading, 30)
                    .padding(.bottom, 4)
            }

            Text(shownTitle)
                .font(.system(size: 40, weight: .bold, design: .serif))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .truncationMode(.tail)
                .padding(.horizontal, 30)
                .contentShape(Rectangle())
                .onTapGesture {
                    guard !isLocked else { return }
                    handleTapMain(book)
                }

            if !text.note.isEmpty {
                Text(text.note)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(text.noteIsWarning ? Color.warnOnBook : .white.opacity(0.92))
                    .lineLimit(1)
                    .padding(.leading, 30)
                    .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 按钮

    @ViewBuilder
    private func actionButtons(book: HomeBook, button: HomeButton) -> some View {
        let transitionDisabled = isLocked || isDragging

        switch button {
        case .none:
            EmptyView()
        case .record:
            Button {
                startRecording(book: book)
            } label: {
                HStack(spacing: 10) {
                    if !isLocked {
                        Circle()
                            .fill(Color.rec)
                            .frame(width: 11, height: 11)
                    }
                    Text(isLocked ? "准备中…" : "开始录音")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.ink)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 56)
                .background(Color.paper, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(transitionDisabled || book.kind == .preview)
            .opacity(transitionDisabled ? 0.65 : 1.0)
        case .importSchedule:
            HStack(spacing: 10) {
                Button {
                    onImportSchedule?()
                } label: {
                    Label("导入课表", systemImage: "calendar.badge.plus")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.ink)
                        .frame(maxWidth: .infinity)
                        .frame(height: 56)
                        .background(Color.paper, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(transitionDisabled)

                Button {
                    // 无课表时右边“开始录音”固定录成临时笔记
                    let tempBook = HomeBook(id: "temp", kind: .temp, title: "临时笔记", block: nil)
                    startRecording(book: tempBook)
                } label: {
                    HStack(spacing: 8) {
                        if !isLocked {
                            Circle()
                                .fill(Color.rec)
                                .frame(width: 11, height: 11)
                        }
                        Text(isLocked ? "准备中…" : "开始录音")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 56)
                    .background(Color.white.opacity(0.22), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(transitionDisabled)
            }
        }
    }

    private func startRecording(book: HomeBook) {
        // 预览的书绝不能开录
        guard book.kind != .preview, !isLocked else { return }
        starting = true
        let target = recordTarget(for: book, now: Date())
        Task {
            await controller.startClass(target)
            starting = false
            if controller.isInClass {
                ui.showClass = true
            }
        }
    }

    private func handleTapMain(_ book: HomeBook) {
        if book.kind == .temp {
            let hasTempSessions = controller.historySessions.contains {
                $0.ended && (courseKey($0.title).isEmpty || isTempLessonTitle($0.title))
            }
            guard hasTempSessions else { return }
        }
        onOpenCourse?(book)
    }

    private func showLockedToast() {
        let now = Date()
        guard now.timeIntervalSince(lastLockedToastAt) >= 2.0 else { return }
        lastLockedToastAt = now
        controller.showToast("下课后才能换课")
    }

    private func syncMainBookTitle() {
        let currentRing = liveRing
        let curToday = slotsToday(slots, now: effectiveNow)
        let recID = recordingBookID(currentRing.books, recording: controller.session, today: curToday)
        let mainID = resolveHomeBook(currentRing, recordingID: recID, hold: nil, pick: nil, now: effectiveNow)
        if let mainBook = currentRing.books.first(where: { $0.id == mainID }) {
            let title = mainBook.kind == .temp ? "临时笔记" : mainBook.title
            if ui.mainBookTitle != title {
                ui.mainBookTitle = title
            }
        } else if ui.mainBookTitle != "临时笔记" {
            ui.mainBookTitle = "临时笔记"
        }
    }

    private func updateTiltState() {
        if scenePhase == .active && !controller.isInClass && !isDragging {
            tilt.start()
        } else {
            tilt.stop()
        }
    }

    // MARK: - 提示条（按优先级只取最上面一条）

    private struct HomeBanner {
        let text: String
        let buttonTitle: String?
        let bg: Color
        let fg: Color
        let showProgress: Bool
        let action: (() -> Void)?
    }

    private var topBanner: HomeBanner? {
        let errBg = Color(rgb: RGB(r: 0xFB, g: 0xE3, b: 0xDE))
        let errFg = Color(rgb: RGB(r: 0x9E, g: 0x1C, b: 0x0E))
        let warnBg = Color(rgb: RGB(r: 0xFB, g: 0xEB, b: 0xCB))
        let warnFg = Color(rgb: RGB(r: 0x6B, g: 0x4A, b: 0x00))

        // 1. 未保存
        if !controller.unsavedSessions.isEmpty {
            let count = controller.unsavedSessions.count
            let msg: String
            if count == 1, let first = controller.unsavedSessions.first {
                let name = isTempLessonTitle(first.title) ? "临时笔记" : displayCourseName(first.title)
                msg = "《\(name)》没保存"
            } else {
                msg = "\(count) 节课没保存"
            }
            return HomeBanner(text: msg, buttonTitle: "重试", bg: errBg, fg: errFg, showProgress: false) {
                controller.retrySave()
            }
        }

        // 2. 没有麦克风权限
        if controller.micDenied {
            return HomeBanner(text: "没有麦克风权限", buttonTitle: "去设置", bg: errBg, fg: errFg, showProgress: false) {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
        }

        // 3. 中转地址或口令为空
        if controller.settings.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || controller.settings.pass.isEmpty {
            return HomeBanner(text: "没设置中转", buttonTitle: "去设置", bg: errBg, fg: errFg, showProgress: false) {
                controller.modal = .settings
            }
        }

        // 4. errorText 非空（原样显示，最多两行）
        if !controller.errorText.isEmpty {
            return HomeBanner(text: controller.errorText, buttonTitle: nil, bg: errBg, fg: errFg, showProgress: false, action: nil)
        }

        // 5. 签名 2 天内到期
        if expiry.showsRedBanner {
            let msg: String
            switch expiry {
            case .expired:
                msg = "签名已过期"
            case .soon(let secondsLeft):
                if secondsLeft < 86_400 {
                    msg = "签名今天到期"
                } else {
                    let days = max(1, Int((secondsLeft / 86_400).rounded(.up)))
                    msg = "签名剩 \(days) 天"
                }
            default:
                msg = expiry.text
            }
            return HomeBanner(text: msg, buttonTitle: nil, bg: errBg, fg: errFg, showProgress: false, action: nil)
        }

        // 6. 录音中且字幕异常
        if controller.isInClass, let linkNote = controller.captionLinkNote {
            let msg = linkNote == "字幕已断开" ? "字幕断了" : "字幕重连中"
            return HomeBanner(text: msg, buttonTitle: nil, bg: warnBg, fg: warnFg, showProgress: false, action: nil)
        }

        // 7. 正在上传
        if controller.study.activeID != nil {
            return HomeBanner(text: controller.study.progress, buttonTitle: nil, bg: .paper, fg: .ink, showProgress: true, action: nil)
        }

        return nil
    }

    private func bannerView(_ b: HomeBanner) -> some View {
        HStack(spacing: 10) {
            if b.showProgress {
                ProgressView()
                    .controlSize(.small)
                    .tint(b.fg)
            }
            Text(b.text)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(b.fg)
                .lineLimit(2)
            Spacer(minLength: 8)
            if let btn = b.buttonTitle, let action = b.action {
                Button(btn, action: action)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(b.fg)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(b.fg.opacity(0.12), in: Capsule())
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(minHeight: 40)
        .background(b.bg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
