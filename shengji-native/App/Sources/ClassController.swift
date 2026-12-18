import Foundation
import Photos
import Security
import SJCore
import UIKit

/// 声记·课堂 1.2 总控：
/// 开课与失败回滚 / 实时字幕落盘与崩溃恢复 / 3 分钟滚动提纲 / 拼音同音热更新 + 点名抢占与锁屏直达 /
/// 提问耗时无隐私日志 / 暂停与收音中断转暂停 / 16k AAC m4a + 课程照片落盘 + 资料包按需导出。
@MainActor
final class ClassController: ObservableObject {
    struct CaptionLine: Identifiable, Equatable {
        let id: String          // "\(capture):\(gen):\(sentenceId)" 或 "restored:\(seq)"
        var text: String
        var fin: Bool
    }

    enum SheetKind: Equatable {
        case answer
        case followup
        case recap
    }

    enum Modal: Identifiable, Equatable {
        case settings
        case camera
        case answer

        var id: Self { self }
    }

    enum PendingReason {
        case notificationTap
        case foreground
    }

    enum AskKind: Equatable {
        case manual
        case followup
        case recap
        case rollcall
    }

    struct NowTopic: Equatable {
        let a: Int
        let b: Int
        let topic: String
        let movie: Bool
    }

    struct RoundPreview: Equatable {
        let question: String
        let lead: String
        let called: Bool
        let startedAt: Date
        let canOpen: Bool
        var issue: String? = nil
    }

    struct ActiveSheet: Equatable {
        var kind: SheetKind
        var status: String
        var isError: Bool = false
        var isStreaming: Bool = false
        var isHistory: Bool = false
        var fromPre: Bool = false
        var at: Date = Date()
        var isNameCall: Bool = false
        var answer: ParsedAnswer = ParsedAnswer()
        var recap: ParsedRecap = ParsedRecap()
        var moreCount: Int = 0
        /// 旧课答案所属的课程；笔记出处要按它找，不能按当前课程
        var course: String? = nil
    }

    private struct AskTiming {
        let token: Int
        let kind: String
        let call: Bool
        var pre: Bool
        let t0: Date
        var leadAt: Date?
    }

    private final class PreJob {
        let id = UUID()
        let t0 = Date()
        let source: PreValidity
        let notesHash: String
        let triggerKey: String
        let questionKey: String?
        init(source: PreValidity, notesHash: String, triggerKey: String, questionKey: String?) {
            self.source = source
            self.notesHash = notesHash
            self.triggerKey = triggerKey
            self.questionKey = questionKey
        }
        var text = ""
        var done = false
        var error: String?
        var doneAt: Date?
        var task: Task<Void, Never>?
        var onUpdate: (() -> Void)?
        var photo: PhotoUse?
    }

    struct CameraContext {
        let lesson: String
        let epoch: Int
        let scope: AnswerPhotoPolicy.Scope?
        let questionKey: String?
        let questionTime: Int64?
    }

    /// 仅在内存持有最新照片的压缩任务。每次请求单独记录是否实际带图。
    private final class PreparedPhoto {
        let id = UUID()
        let created = ContinuousClock().now
        let path: String
        let encoding: Task<String?, Never>
        var policy: AnswerPhotoPolicy

        init(scope: AnswerPhotoPolicy.Scope, date: Date, path: String, jpeg: Data) {
            policy = AnswerPhotoPolicy(scope: scope, capturedAt: date)
            self.path = path
            encoding = Task.detached(priority: .utility) { () -> String? in
                for quality in [CGFloat(0.7), CGFloat(0.5)] {
                    guard !Task.isCancelled else { return nil }
                    if let data = TelephotoCamera.makeCourseJPEG(jpeg, maxLongEdge: 1280, quality: quality),
                       let encoded = AnswerPhotoPolicy.encodedJPEG(data) { return encoded }
                }
                return nil
            }
        }
    }

    private final class PhotoUse {
        let id: UUID
        var sentPath: String?
        init(_ photo: PreparedPhoto) { id = photo.id }
    }

    private var answerPhoto: PreparedPhoto?
    private var activePhotoUse: PhotoUse?
    private var photoHealthURL: URL?
    @Published private var photoPermission: UUID?

    // MARK: - 设置与同步状态

    @Published var settings: RelaySettings.Snapshot {
        didSet {
            if oldValue.url != settings.url || oldValue.pass != settings.pass {
                photoHealthURL = nil
                setAnswerPhotoEnabled(false)
            }
        }
    }
    @Published private(set) var textFocusEnabled = UserDefaults.standard.object(forKey: "sj.verify.textFocus") as? Bool ?? true
    @Published private(set) var detectMusicEnabled = UserDefaults.standard.bool(forKey: "sj.verify.detectMusic")
    @Published private(set) var nameFuzzyEnabled = UserDefaults.standard.bool(forKey: "sj.verify.nameFuzzy")
    @Published private(set) var callHapticEnabled = UserDefaults.standard.bool(forKey: "sj.verify.callHaptic")
    @Published var settingsSaveMessage = ""
    @Published var syncStatusText = ""
    @Published var isSyncing = false
    @Published var suggestedCourseText = ""
    @Published var availableCourses: [String] = []
    @Published var todayOccurrences: [CourseOccurrence] = []
    @Published var suggestedOccurrence: CourseOccurrence?
    @Published var noteSummaries: [NotesSync.NoteSummary] = []
    @Published var prewarmState: NotesSync.PrewarmState = .idle
    @Published var health = RelayHealthInfo()

    // MARK: - 上课状态

    @Published var session: ClassSession?
    @Published var historySessions: [ClassSession] = []
    @Published var isRunning = false
    @Published var isPaused = false
    @Published var isMovieMode = false
    @Published var statusText = "未开始"
    @Published var errorText = ""
    @Published var micDenied = false
    @Published var toastMessage = ""
    @Published var movieHintVisible = false

    @Published var elapsedSeconds = 0
    @Published var framesSent = 0
    @Published var captions: [CaptionLine] = []
    @Published var currentTopic = ""
    @Published var nowTopic: NowTopic?
    @Published var finalizedCount = 0
    @Published var finalizedChars = 0
    @Published var nameHits = 0
    @Published var netState = "unknown"
    @Published var wsState = "idle"
    @Published var linkState: LiveClient.LinkState = .stopped
    @Published var audioRunning = false

    // MARK: - 单一弹窗路由与问答状态

    @Published var modal: Modal? {
        didSet {
            if oldValue == .answer && modal != .answer {
                // 看旧课期间本节的点名预览若被换题、新点名或超时清掉，这里就是 nil，不再恢复
                let livePreviewAt = calledPreviewAt
                calledPreviewAt = nil
                // 上课中看完旧课答案：换回本节的答案（期间若有新提问，已覆盖旧课答案，不再换回）；
                // 本节点名的预览卡还没过期就一并恢复
                if activeSheet?.isHistory == true, session != nil {
                    activeSheet = stashedLiveSheet
                    if let since = stashedPreviewAt, livePreviewAt == since, Date().timeIntervalSince(since) < 60,
                       activeSheet?.isNameCall == true, activeSheet?.isHistory == false {
                        calledPreviewAt = since
                    }
                }
                stashedLiveSheet = nil
                stashedPreviewAt = nil
                refreshRoundPreview()
            }
        }
    }
    /// 上课中打开旧课答案前，本节正在用的答案
    private var stashedLiveSheet: ActiveSheet?

    /// 换回一份被新答案顶掉的本节点名答案：追问链也换成它的，追问才会带对上下文
    func restoreRollcallSheet(_ sheet: ActiveSheet) {
        activeSheet = sheet
        let a = sheet.answer
        chain = sheet.isError || a.answer.isEmpty ? [] : [QAItem(q: a.question, a: a.answer)]
    }
    private var stashedPreviewAt: Date?
    @Published var activeSheet: ActiveSheet? {
        didSet { if calledPreviewAt != nil { refreshRoundPreview() } }
    }
    @Published private(set) var roundPreview: RoundPreview?
    private var episode = EpisodeTracker()
    private var calledPreviewAt: Date?
    private var calledQuestion: String?
    private var callEvidence: PreValidity?
    @Published var isAsking = false

    // MARK: - N0 日志导出保留

    @Published var currentLogURL: URL?
    @Published var logLineCount = 0
    @Published var batteryReadingText = "—"

    // MARK: - 服务组件

    private let audio = AudioCapture()
    private let archive = AudioArchive()
    private let askClient = AskClient()
    private let notesSync = NotesSync()
    private let scheduleSync = ScheduleSync()
    private let store = SessionStore()
    private(set) lazy var study = StudyHandoff(store: store)

    private var client: LiveClient?
    private var soundHints: LiveSoundHints?
    private var captureEpoch = 0

    // 音频线程轻量锁（不阻塞主线程）
    private let framerLock = NSLock()
    private var framer = PCMFramer(frame: 1600)
    private var sentFramesCounter = 0

    // 字幕与点名链路状态
    private var sentences: [TranscriptSentence] = []
    private var sentenceIndexByKey: [String: Int] = [:]
    private var nextSeq = 0
    private var finalizedKeys = Set<String>()
    private var pinyinMatcher = PinyinMatcher(names: [])
    private var nameGeneration = 0
    private var nameDeadline: Date?
    private var nameWork: DispatchWorkItem?
    private var fatalHandled = false

    // 备答、gate、请求代号、提问耗时、锁屏待展示答案与提纲状态
    private var preJob: PreJob?
    private var adoptedPre: PreJob?
    private var activeNotificationID: String?
    private var lastPreAt: Date = .distantPast
    private var preCount = 0
    private var gateToken: UUID?
    private var gateSource: (key: String, hit: String, ownPreID: UUID?)?
    private var gateTask: Task<Void, Never>?
    private var activeAskTask: Task<Void, Never>?
    private var askToken = 0
    private var askKind: AskKind?
    private var askTiming: AskTiming?
    private(set) var pendingAnswerAt: Date?
    private var chain: [QAItem] = []
    private var recentRecap: (text: String, at: Date)?
    private var outlineTask: Task<Void, Never>?
    private var notesTask: Task<Void, Never>?
    private var lastOutlineAttempt: (feed: OutlineFeedResult, retried: Bool)?
    private var lastMovieHintAt: Date = .distantPast
    private var manualSubjectEditedAt: Date = .distantPast

    private var tickTimer: DispatchSourceTimer?
    private var minuteLogTimer: DispatchSourceTimer?
    private var secondsSinceOutline: Int = 0
    private var toastClearTask: Task<Void, Never>?

    private static let maxVisibleCaptions = 40
    private static let maxStoredSentences = 400
    private static let trimStoredSentencesTo = 300

    private var logsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SessionLogs", isDirectory: true)
    }

    var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.2.0"
    }

    var appBuild: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "5"
    }

    /// 课堂页是否展示上课页（上课中或课间暂停都算）。
    var isInClass: Bool {
        session != nil
    }

    /// 底栏「提问」Tab 是否显示：仅运行中（未暂停）显示。
    var canAskNow: Bool {
        session != nil && isRunning && !isPaused
    }

    var audioModeText: String {
        settings.useRecordCategory ? ".record" : ".playAndRecord"
    }

    var elapsedText: String {
        let h = elapsedSeconds / 3600
        let m = (elapsedSeconds % 3600) / 60
        let s = elapsedSeconds % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    var realMarkCount: Int {
        realMarks(session?.marks ?? []).count
    }

    var canFollowup: Bool {
        guard let sheet = activeSheet, !sheet.isStreaming, !sheet.isError, sheet.kind != .recap else { return false }
        return !chain.isEmpty && chain.count <= ClassroomConstants.followMax && !isPaused
    }

    var canListenMore: Bool {
        guard let sheet = activeSheet, !sheet.isStreaming, !sheet.isHistory, sheet.kind == .answer else { return false }
        return sheet.moreCount < ClassroomConstants.moreMax && !isPaused
    }

    var notesCount: Int { notesSync.courseCount }
    var scheduleSlotCount: Int { scheduleSync.slots.count }

    func noteSummary(for course: String) -> NotesSync.NoteSummary? {
        notesSync.matchedSummary(for: course)
    }

    func noteText(for course: String) -> String {
        notesSync.text(for: course)
    }

    private func syncNotesPublished() {
        noteSummaries = notesSync.summaries
        prewarmState = notesSync.prewarmState
    }

    private func updateNowTopic(from outlineText: String?) {
        guard let text = outlineText, !text.isEmpty,
              let parsed = parseOutline(text),
              let last = parsed.items.last
        else {
            currentTopic = ""
            nowTopic = nil
            return
        }
        currentTopic = last.topic
        nowTopic = NowTopic(a: last.a, b: last.b, topic: last.topic, movie: last.movie)
    }

    init() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        let (loaded, status) = RelaySettings.load()
        self.settings = loaded
        self.pinyinMatcher = PinyinMatcher(raw: loaded.namesRaw)
        if status != errSecSuccess && status != errSecItemNotFound {
            self.settingsSaveMessage = "读取钥匙串失败 \(status)：\(KeychainProbe.message(status))"
        }
        self.batteryReadingText = Self.formatBattery(UIDevice.current.batteryLevel)
        if let latest = try? SessionLogStore.prune(in: logsDirectory, keep: 10).first {
            self.currentLogURL = latest
        }

        // 恢复历史课程与未下课的节
        reloadHistory()
        if let unfinished = store.loadUnfinished() {
            self.session = unfinished
            self.isPaused = true
            self.isRunning = false
            self.linkState = .stopped
            self.audioRunning = false
            self.statusText = "已暂停（上次未下课）"
            self.elapsedSeconds = sessionElapsedSeconds(unfinished, now: Date())
            if let outlineText = unfinished.outline?.text {
                self.updateNowTopic(from: outlineText)
            }
            if !unfinished.title.isEmpty {
                self.settings.subject = unfinished.title
            }
            self.restoreTranscriptTail(for: unfinished)
        }

        syncNotesPublished()
        refreshCourseSuggestions(forceFill: false)
    }

    // MARK: - 锁屏点名待展示答案（§1.1）

    func presentPendingAnswer(reason: PendingReason) {
        switch reason {
        case .notificationTap:
            pendingAnswerAt = nil
            guard activeSheet != nil else { return }
            modal = .answer
        case .foreground:
            guard let at = pendingAnswerAt else { return }
            let withinWindow = Date().timeIntervalSince(at) <= ClassroomConstants.pendingShowSec
            pendingAnswerAt = nil
            guard withinWindow, activeSheet != nil, modal != .answer else { return }
            modal = .answer
        }
    }

    // MARK: - 设置、选课与课表/资料同步

    func markSubjectEditedManually() {
        manualSubjectEditedAt = Date()
    }

    /// 统一选课方法（Hero「更换」菜单与「今天」课表行共用），立即保存。
    func selectCourse(_ name: String) {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        settings.subject = cleaned
        markSubjectEditedManually()
        saveSettings()
    }

    func rebuildNameMatcher() {
        let names = NameMatcher.parse(settings.namesRaw)
        if let source = gateSource, !names.contains(source.hit) {
            retractNameCandidate()
        }
        pinyinMatcher.updateNames(names)
        pinyinMatcher.fuzzy = nameFuzzyEnabled && health.gate
        scheduleNameDeadline()
    }

    func setNameFuzzy(_ enabled: Bool) {
        guard !isInClass else { return }
        nameFuzzyEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "sj.verify.nameFuzzy")
        rebuildNameMatcher()
    }

    func setCallHaptic(_ enabled: Bool) {
        callHapticEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "sj.verify.callHaptic")
    }

    private var photoEndpoint: URL? {
        guard let url = RelayHTTPURL.endpoint(settings.url, path: "/ask"),
              url.scheme?.lowercased() == "https", url.user == nil, url.password == nil else { return nil }
        return url
    }

    var canEnableAnswerPhoto: Bool { photoEndpoint != nil }
    var answerPhotoEnabled: Bool { photoPermission != nil }

    func setAnswerPhotoEnabled(_ enabled: Bool) {
        guard enabled != answerPhotoEnabled, !enabled || canEnableAnswerPhoto else { return }
        discardAnswerPhoto()
        photoPermission = enabled ? UUID() : nil
    }

    private var photoScope: AnswerPhotoPolicy.Scope? {
        guard canAskNow, !isMovieMode, let lesson = session?.id, let consent = photoPermission,
              let endpoint = photoEndpoint, photoHealthURL == endpoint, health.ok, health.img else { return nil }
        return .init(lesson: lesson, capture: captureEpoch, consent: consent)
    }

    var cameraContext: CameraContext? {
        guard canAskNow, let lesson = session?.id else { return nil }
        return CameraContext(lesson: lesson, epoch: captureEpoch, scope: photoScope,
                             questionKey: episode.current?.key, questionTime: episode.current?.atMs)
    }

    func saveSettings() {
        let status = RelaySettings.save(settings)
        if status == errSecSuccess {
            settingsSaveMessage = "已保存"
        } else {
            settingsSaveMessage = "保存失败 \(status)：\(KeychainProbe.message(status))"
        }
        rebuildNameMatcher()
    }

    func setTextFocus(_ enabled: Bool) {
        guard !isInClass else { return }
        dropPre()
        textFocusEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "sj.verify.textFocus")
    }

    func setDetectMusic(_ enabled: Bool) {
        guard !isInClass, textFocusEnabled else { return }
        dropPre()
        detectMusicEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "sj.verify.detectMusic")
    }

    /// 启动或手动点「立即同步」时刷新 /health、/sync/schedule、/sync/notes（不再吞错）。
    func refreshRelayMetadata(showCompletionToast: Bool = false) async {
        let url = settings.url.trimmingCharacters(in: .whitespacesAndNewlines)
        let pass = settings.pass
        guard !url.isEmpty, !pass.isEmpty else {
            syncStatusText = "请先填写中转地址和口令"
            if showCompletionToast {
                showToast(syncStatusText)
            }
            return
        }
        isSyncing = true
        defer { isSyncing = false }
        syncStatusText = "同步中…"
        do {
            let h = try await askClient.health(baseURL: url, pass: pass)
            guard settings.url.trimmingCharacters(in: .whitespacesAndNewlines) == url, settings.pass == pass else { return }
            self.health = h
            photoHealthURL = h.ok && h.img ? photoEndpoint : nil

            var parts: [String] = []
            var failures: [String] = []

            if h.schedule {
                do {
                    _ = try await scheduleSync.refresh(baseURL: url, pass: pass)
                    parts.append("课表 \(scheduleSync.slots.count) 节")
                } catch {
                    parts.append("课表 \(scheduleSync.slots.count) 节（未更新）")
                    failures.append("课表同步失败：\(error.localizedDescription)")
                }
            }
            if h.sync {
                do {
                    _ = try await notesSync.refresh(baseURL: url, pass: pass)
                    parts.append("资料 \(notesSync.courseCount) 科")
                } catch {
                    parts.append("资料 \(notesSync.courseCount) 科（未更新）")
                    failures.append("资料同步失败：\(error.localizedDescription)")
                }
            }

            syncNotesPublished()
            syncStatusText = parts.isEmpty ? "已连上中转" : parts.joined(separator: " · ")
            refreshCourseSuggestions(forceFill: true)
            if showCompletionToast {
                if failures.isEmpty {
                    showToast("已同步")
                } else {
                    showToast(failures.joined(separator: "；"))
                }
            }
        } catch {
            self.health = RelayHealthInfo()
            syncStatusText = error.localizedDescription
            if showCompletionToast {
                showToast(error.localizedDescription)
            }
        }
    }

    func refreshCourseSuggestions(forceFill: Bool) {
        var names = scheduleSync.courseNames
        for n in notesSync.courseNames where !names.contains(n) {
            names.append(n)
        }
        availableCourses = names

        let now = Date()
        todayOccurrences = scheduleSync.todayOccurrences(now: now)
        let occ = scheduleSync.suggestedOccurrence(now: now)
        suggestedOccurrence = occ

        if let occ {
            let fmt = DateFormatter()
            fmt.dateFormat = "HH:mm"
            suggestedCourseText = "课表推荐：\(occ.summary)（\(fmt.string(from: occ.start))–\(fmt.string(from: occ.end))）"
            let manualRecent = now.timeIntervalSince(manualSubjectEditedAt) < ClassroomConstants.manualCourseTTLSec
            if session == nil, !manualRecent, (forceFill || settings.subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                settings.subject = occ.summary
            }
        } else {
            suggestedCourseText = ""
        }
    }

    func reloadHistory() {
        historySessions = store.loadAll().filter { $0.ended }
    }

    @discardableResult
    func deleteHistorySession(_ s: ClassSession) -> Bool {
        guard study.activeID != s.id else {
            showToast("正在上传，请等上传确认后再删除")
            return false
        }
        store.delete(sessionId: s.id)
        reloadHistory()
        if historySessions.contains(where: { $0.id == s.id }) {
            showToast("删除失败，原件仍在本机")
            return false
        }
        study.forget(s.id)
        return true
    }

    func shareWithStudy(_ archived: ClassSession, mode: StudyMode) {
        guard session == nil, statusText != "准备中" else {
            showToast("请下课后再上传")
            return
        }
        study.start(archived, mode: mode, settings: settings)
    }

    func shareStudyGaps(_ archived: ClassSession, clips: [StudyGapClip], mode: StudyMode) {
        guard session == nil, statusText != "准备中", study.activeID == nil else {
            showToast("请等上课或上传结束后再提交")
            return
        }
        guard archived.ended, !clips.isEmpty, mode.paid else { return }
        study.start(archived, mode: mode, settings: settings, clips: clips)
    }

    // MARK: - 存档详情数据与按需导出

    func photoURLs(for s: ClassSession) -> [URL] {
        store.photoURLs(sessionId: s.id)
    }

    func hasTranscript(for s: ClassSession) -> Bool {
        store.hasTranscript(sessionId: s.id)
    }

    func transcriptText(for s: ClassSession) -> String {
        store.readTranscriptAll(sessionId: s.id)
    }

    func transcriptFileURL(for s: ClassSession) -> URL {
        store.transcriptURL(sessionId: s.id)
    }

    func buildArchivePackage(for s: ClassSession) async throws -> ExportPayload {
        let storeRef = self.store
        let ver = self.appVersion
        return try await Task.detached(priority: .userInitiated) {
            try storeRef.buildArchivePackage(for: s, appVersion: ver)
        }.value
    }

    func buildRawExport(for s: ClassSession) async throws -> ExportPayload {
        let storeRef = self.store
        let ver = self.appVersion
        return try await Task.detached(priority: .userInitiated) {
            try storeRef.buildRawExport(for: s, appVersion: ver)
        }.value
    }

    // MARK: - 拍屏幕照片落盘 + photo 标记（§2.1）

    /// onStored：照片已存进本节（或确定存不了）时调用，在写系统相册之前
    func savePhoto(_ jpeg: Data, lensName: String, focusTimedOut: Bool, capture: CameraContext?,
                   onStored: @escaping @MainActor () -> Void = {}) async {
        var storedReported = false
        func reportStored() {
            if !storedReported { storedReported = true; onStored() }
        }
        defer { reportStored() }
        guard let capture, let s = session, !s.ended, canAskNow,
              capture.lesson == s.id, capture.epoch == captureEpoch else { return }
        let sid = s.id
        let capturedAt = Date()
        discardAnswerPhoto()

        let relPath: String
        do {
            relPath = try store.savePhotoJPEG(jpeg, sessionId: sid, capturedAt: capturedAt)
        } catch {
            showToast("保存照片失败：\(error.localizedDescription)")
            return
        }

        // 写盘后再次核对仍是同一节课
        guard var latest = session, latest.id == sid, !latest.ended else { return }
        let position = latest.markPosition(at: capturedAt)
        let netSec = sessionElapsedSeconds(latest, now: capturedAt)
        let recentFinalized = sentences
            .filter { $0.fin && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .suffix(2)
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }

        let mark = Mark(
            at: capturedAt,
            part: position?.part ?? -1,
            t: position?.t ?? 0,
            mode: "live",
            kind: "photo",
            img: true,
            imageFile: relPath,
            offsetSec: netSec,
            context: recentFinalized.isEmpty ? nil : recentFinalized
        )
        latest.marks.append(mark)
        session = latest
        let saved = store.save(latest)
        if saved, let scope = capture.scope, scope == photoScope,
           capture.questionKey == episode.current?.key, capture.questionTime == episode.current?.atMs {
            let photo = PreparedPhoto(scope: scope, date: capturedAt, path: relPath, jpeg: jpeg)
            if let q = episode.current {
                let source = PreValidity(key: q.key, text: q.evidence[q.key] ?? q.text, evidence: q.evidence)
                photo.policy.reserve(for: q.key, evidence: source)
            }
            answerPhoto = photo
            if screenReference(atMs: nowMs()) != nil { dropPre() }
        }

        Haptics.light()
        appendLog(event: "拍屏幕(\(lensName)\(focusTimedOut ? ",超时" : ""))")

        // 最后尝试写系统相册；没权限或失败时课程目录照片仍安全落盘
        reportStored()
        let savedToLibrary = await saveJPEGToPhotoLibrary(jpeg)
        guard session?.id == sid, captureEpoch == capture.epoch, canAskNow else { return }
        if !saved {
            showToast("照片已存入本机，标记未保存，未用于问答")
        } else if savedToLibrary {
            showToast("照片已保存")
        } else {
            showToast("已存进本节，未存相册")
        }
    }

    private func saveJPEGToPhotoLibrary(_ jpeg: Data) async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return false }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let req = PHAssetCreationRequest.forAsset()
                req.addResource(with: .photo, data: jpeg, options: nil)
            }
            return true
        } catch {
            return false
        }
    }

    // MARK: - 开课 / 暂停（方案 B）/ 继续 / 下课

    func startClass() async {
        guard !isRunning else { return }
        if session != nil && isPaused {
            await resumeClass()
            return
        }

        errorText = ""
        micDenied = false
        saveSettings()

        guard let wsURL = LiveURL.make(settings.url) else {
            errorText = "中转地址格式不对，请先在设置里填写"
            return
        }
        guard !settings.pass.isEmpty else {
            errorText = "请先在设置里填口令"
            return
        }

        // 先让旧课回放停下，再动音频会话（观察者同步执行，返回时已暂停）
        NotificationCenter.default.post(name: .sjStopPlayback, object: nil)
        study.stopForClass()
        statusText = "准备中"
        _ = await TestNotifier.requestAuthorization()

        let micOK = await AudioCapture.requestPermission()
        guard micOK else {
            statusText = "未开始"
            micDenied = true
            errorText = AudioCaptureError.permissionDenied.localizedDescription
            return
        }

        // 先探测 /health（若失败仍允许连 /live，降级默认能力）
        let url = settings.url, pass = settings.pass
        photoHealthURL = nil
        if let h = try? await askClient.health(baseURL: url, pass: pass),
           settings.url == url, settings.pass == pass {
            self.health = h
            photoHealthURL = h.ok && h.img ? photoEndpoint : nil
        }

        UIDevice.current.isBatteryMonitoringEnabled = true
        resetRuntimeState()

        let now = Date()
        let subject = settings.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        let newSession = ClassSession(
            id: ClassSession.makeSessionId(now: now),
            title: subject,
            startedAt: now
        )
        self.session = newSession
        store.save(newSession)

        let logURL = SessionLogStore.makeFileURL(in: logsDirectory, now: now)
        currentLogURL = logURL
        _ = try? SessionLogStore.prune(in: logsDirectory, keep: 10)

        // 等权限和健康检查期间可能又点了回放：收音前再停一次（同步）
        NotificationCenter.default.post(name: .sjStopPlayback, object: nil)
        do {
            try openNewAudioPart(at: now)
            try startAudioAndLive(wsURL: wsURL, subject: subject)
        } catch {
            rollbackFailedStart(sessionId: newSession.id, reason: "启动收音失败：\(error.localizedDescription)")
            return
        }

        isRunning = true
        isPaused = false
        wsState = "连接中"
        linkState = .connecting
        statusText = "收音中 · 连接中"
        startTimers()
        Haptics.light()
        appendLog(event: "开始(\(audioModeText))")

        // 启动成功后才后台预热课程资料，完成后核对仍是同一节课
        startNotesPrewarm(course: subject, sessionId: newSession.id)
    }

    private func rollbackFailedStart(sessionId: String, reason: String) {
        cancelGate()
        dropPre()
        stopTimers()
        client?.close()
        client = nil
        stopAudioCapture()
        _ = archive.closePart()
        store.delete(sessionId: sessionId)

        session = nil
        isRunning = false
        isPaused = false
        audioRunning = false
        linkState = .stopped
        wsState = "idle"
        notesSync.clearActive()
        syncNotesPublished()
        statusText = "未开始"
        errorText = reason
    }

    private func startNotesPrewarm(course: String, sessionId: String) {
        let urlCopy = settings.url
        let passCopy = settings.pass
        let hashOK = health.notesHash
        notesTask?.cancel()
        notesTask = Task { [weak self] in
            guard !Task.isCancelled, let self, self.session?.id == sessionId else { return }
            await self.notesSync.prepare(course: course, baseURL: urlCopy, pass: passCopy, hashSupported: hashOK)
            guard !Task.isCancelled, self.session?.id == sessionId else { return }
            self.syncNotesPublished()
            self.notesTask = nil
        }
    }

    private func cancelBackgroundRequests() {
        notesTask?.cancel()
        notesTask = nil
        outlineTask?.cancel()
        outlineTask = nil
    }

    /// 暂停（裁决方案 B）：作废 gate 和备答 → 关 LiveClient → 关当前 m4a 段写 moov → 停引擎 → 记 pauses[] → 落盘。
    func pauseClass() {
        guard isRunning, !isPaused, session != nil else { return }
        finalizePause(statusLabel: "课间暂停", logEvent: "暂停", toast: "已暂停，课间不计费", haptic: true)
    }

    /// 音频恢复两次失败后自动进暂停态（与手动暂停走同一收尾，不震动）。
    private func enterPausedAfterFailure(reason: String) {
        guard session != nil else { return }
        finalizePause(statusLabel: reason, logEvent: "收音中断转暂停", toast: nil, haptic: false)
    }

    private func finalizePause(statusLabel: String, logEvent: String, toast: String?, haptic: Bool) {
        guard var s = session else { return }
        cancelGate()
        cancelBackgroundRequests()
        if isAsking {
            cancelActiveAsk()
        } else {
            activeAskTask?.cancel()
            activeAskTask = nil
        }
        dropPre()
        stopTimers()

        client?.close()
        client = nil

        stopAudioCapture()
        audioRunning = false
        let now = Date()
        closeCurrentAudioPart(at: now)

        s = session ?? s
        if s.pauses.last?.until != nil || s.pauses.isEmpty {
            s.pauses.append(SessionPause(at: now))
        }
        session = s
        store.save(s)

        isRunning = false
        isPaused = true
        wsState = "paused"
        linkState = .stopped
        statusText = statusLabel
        appendLog(event: logEvent)
        if haptic {
            Haptics.light()
        }
        if let toast {
            showToast(toast)
        }
    }

    /// 继续上课：开新段 → 启引擎与连接 → 成功后补齐 pause.until 并落盘；失败回滚空段不改原暂停记录。
    func resumeClass() async {
        guard isPaused, var s = session else { return }
        errorText = ""
        micDenied = false
        guard let wsURL = LiveURL.make(settings.url) else {
            errorText = "中转地址格式不对"
            return
        }
        guard !settings.pass.isEmpty else {
            errorText = "请先在设置里填口令"
            return
        }

        let micOK = await AudioCapture.requestPermission()
        guard isPaused, session?.id == s.id else { return }
        guard micOK else {
            micDenied = true
            errorText = AudioCaptureError.permissionDenied.localizedDescription
            return
        }

        NotificationCenter.default.post(name: .sjStopPlayback, object: nil)
        statusText = "恢复中"
        let now = Date()
        let prevPartCount = s.parts.count
        let subject = s.title

        do {
            try openNewAudioPart(at: now)
            try startAudioAndLive(wsURL: wsURL, subject: subject)
        } catch {
            client?.close()
            client = nil
            stopAudioCapture()
            audioRunning = false
            _ = archive.closePart()
            // 回滚本次新建的空段，保持原暂停记录不变
            if var cur = session, cur.parts.count > prevPartCount {
                let removed = cur.parts.removeLast()
                let fileURL = store.audioURL(sessionId: cur.id, fileName: removed.file)
                try? FileManager.default.removeItem(at: fileURL)
                session = cur
                store.save(cur)
            }
            isRunning = false
            isPaused = true
            linkState = .stopped
            statusText = "课间暂停"
            errorText = "继续收音失败：\(error.localizedDescription)"
            return
        }

        // 启动成功后补齐 pause.until 并存盘
        s = session ?? s
        if let lastIdx = s.pauses.indices.last, s.pauses[lastIdx].until == nil {
            s.pauses[lastIdx].until = now
        }
        session = s
        store.save(s)

        rebuildNameMatcher()
        if currentLogURL == nil {
            currentLogURL = SessionLogStore.makeFileURL(in: logsDirectory, now: now)
        }
        if notesSync.activeCourse != subject || (health.notesHash && notesSync.prewarmState == .idle) {
            startNotesPrewarm(course: subject, sessionId: s.id)
        }

        fatalHandled = false
        isRunning = true
        isPaused = false
        wsState = "连接中"
        linkState = .connecting
        statusText = "收音中 · 连接中"
        startTimers()
        appendLog(event: "继续")
        showToast("继续上课")
    }

    /// 下课：停引擎与连接、落盘最后一段 m4a、标 ended = true、刷新历史列表。
    func endClass() {
        setAnswerPhotoEnabled(false)
        cancelGate()
        cancelBackgroundRequests()
        if isAsking {
            cancelActiveAsk()
        } else {
            activeAskTask?.cancel()
            activeAskTask = nil
        }
        dropPre()
        stopTimers()

        client?.close()
        client = nil
        stopAudioCapture()
        audioRunning = false

        let now = Date()
        closeCurrentAudioPart(at: now)

        var savedSession: ClassSession?
        if var s = session {
            if let lastIdx = s.pauses.indices.last, s.pauses[lastIdx].until == nil {
                s.pauses[lastIdx].until = now
            }
            s.ended = true
            if store.save(s) { savedSession = s }
        }

        syncCountersFromAudio()
        appendLog(event: "下课")

        session = nil
        isRunning = false
        isPaused = false
        isMovieMode = false
        lastOutlineAttempt = nil
        movieHintVisible = false
        pendingAnswerAt = nil
        activeSheet = nil
        modal = nil
        chain = []
        recentRecap = nil
        notesSync.clearActive()
        syncNotesPublished()
        sentences = []
        sentenceIndexByKey = [:]
        captions = []
        currentTopic = ""
        nowTopic = nil
        wsState = "stopped"
        linkState = .stopped
        statusText = "已下课"
        // 本节的错误不带到课前页
        errorText = ""
        micDenied = false

        reloadHistory()
        refreshCourseSuggestions(forceFill: false)
        guard let savedSession else {
            showToast("未能保存下课状态。请检查本机空间，暂未上传")
            return
        }
        let mode = study.selection(for: settings.url)
        if mode == .local {
            showToast("已存本机。打开“记录”中的本节课可导出资料包")
        } else if study.activeID != nil {
            showToast("本节已存本机。上一节还在处理，稍后请在“记录”中手动上传")
        } else {
            shareWithStudy(savedSession, mode: mode)
            showToast("已存本机，上传完成前请保持前台")
        }
    }

    func toggleMovieMode(_ on: Bool) {
        guard session != nil else { return }
        if isMovieMode != on {
            discardAnswerPhoto()
            cancelGate()
            resetRound()
        }
        isMovieMode = on
        movieHintVisible = false
        if on {
            lastMovieHintAt = Date()
            showToast("放片中：仅定稿且带提问词才触发点名")
        } else {
            showToast("已结束放片")
        }
        if isRunning {
            statusText = liveStateLabel(ws: wsState)
        }
    }

    // MARK: - 音频段管理（m4a）

    private func openNewAudioPart(at now: Date) throws {
        guard var s = session else { return }
        let nextIdx = (s.parts.last?.idx ?? -1) + 1
        let fileName = ExportNamer.audioFileName(partStartedAt: now, partIndex: nextIdx)
        let url = store.audioURL(sessionId: s.id, fileName: fileName)
        try archive.openPart(at: url)

        let part = SessionPart(idx: nextIdx, startedAt: now, endedAt: nil, file: fileName, bytes: 0)
        s.parts.append(part)
        session = s
        store.save(s)
    }

    private func closeCurrentAudioPart(at now: Date) {
        let bytes = archive.closePart()
        guard var s = session, let idx = s.parts.indices.last else { return }
        if s.parts[idx].endedAt == nil {
            s.parts[idx].endedAt = now
        }
        if bytes > 0 {
            s.parts[idx].bytes = bytes
        }
        session = s
        store.save(s)
    }

    /// 打断或换线路时按蓝图关旧段、切新段。
    private func handleSegmentBoundary(_ reason: String) {
        guard isRunning, !isPaused, session != nil else { return }
        let now = Date()
        if reason == "打断暂停" {
            if archive.isOpen {
                closeCurrentAudioPart(at: now)
            }
            return
        }
        if archive.isOpen {
            closeCurrentAudioPart(at: now)
        }
        do {
            try openNewAudioPart(at: now)
            appendLog(event: "切段(\(reason))")
        } catch {
            appendLog(event: "切段失败:\(error.localizedDescription)")
        }
    }

    private func stopAudioCapture() {
        soundHints?.stop()
        soundHints = nil
        audio.stop()
    }

    private func startAudioAndLive(wsURL: URL, subject: String) throws {
        pinyinMatcher.fuzzy = nameFuzzyEnabled && health.gate
        // 课间恢复会创建新客户端，连接代号及句子编号可能与上一段相同。
        captureEpoch += 1
        let epoch = captureEpoch
        nameGeneration = 0
        framerLock.lock()
        framer.reset()
        framerLock.unlock()
        let liveClient = LiveClient(url: wsURL, pass: settings.pass, subject: subject)
        liveClient.onMessage = { [weak self, weak liveClient] gen, msg in
            Task { @MainActor in
                guard let self, let liveClient, self.client === liveClient else { return }
                self.handleLiveMessage(gen: gen, message: msg)
            }
        }
        liveClient.onDrop = { [weak self] gen, fatalReason in
            Task { @MainActor in
                guard let self, self.captureEpoch == epoch, self.isRunning else { return }
                if let reason = fatalReason {
                    self.handleFatal(reason: reason)
                } else {
                    self.advanceNameGeneration(to: gen + 1)
                }
            }
        }
        liveClient.onStateChange = { [weak self] state in
            Task { @MainActor in
                guard let self, self.captureEpoch == epoch, self.isRunning else { return }
                self.wsState = state
                self.statusText = self.liveStateLabel(ws: state)
            }
        }
        liveClient.onLinkState = { [weak self] state in
            Task { @MainActor in
                guard let self, self.captureEpoch == epoch, self.isRunning else { return }
                self.linkState = state
            }
        }
        liveClient.onEvent = { [weak self] event in
            Task { @MainActor in
                guard let self, self.captureEpoch == epoch, self.isRunning else { return }
                self.appendLog(event: event)
            }
        }
        liveClient.onNetChange = { [weak self] net in
            Task { @MainActor in
                guard let self, self.captureEpoch == epoch, self.isRunning else { return }
                self.netState = net
            }
        }

        audio.onEvent = { [weak self] event in
            Task { @MainActor in
                guard let self, self.captureEpoch == epoch, self.isRunning else { return }
                self.appendLog(event: event)
            }
        }
        audio.onRunningChange = { [weak self] running in
            Task { @MainActor in
                guard let self, self.captureEpoch == epoch, self.isRunning else { return }
                self.audioRunning = running
            }
        }
        audio.onSegmentBoundary = { [weak self] reason in
            Task { @MainActor in
                guard let self, self.captureEpoch == epoch else { return }
                self.handleSegmentBoundary(reason)
            }
        }
        audio.onRecoveryFailure = { [weak self] detail in
            Task { @MainActor in
                guard let self, self.captureEpoch == epoch, self.isRunning else { return }
                self.errorText = "收音中断：\(detail)"
                self.appendLog(event: "后台恢复失败:\(detail)")
                TestNotifier.notifyNow(
                    idPrefix: "audio-recovery",
                    title: "声记·课堂",
                    body: "收音停了，打开 App 继续",
                    userInfo: [:]
                )
                self.enterPausedAfterFailure(reason: "收音中断")
            }
        }

        let archiveRef = self.archive
        soundHints?.stop()
        let hints = textFocusEnabled && detectMusicEnabled ? LiveSoundHints() : nil
        soundHints = hints
        try audio.start(useRecordCategory: settings.useRecordCategory) { [weak self, weak liveClient] samples in
            guard let self else { return }
            archiveRef.append(samples: samples)

            guard let liveClient else { return }
            self.framerLock.lock()
            let frames = self.framer.push(samples)
            self.framerLock.unlock()

            for frame in frames {
                liveClient.send(frame) { [weak self] in
                    guard let self else { return }
                    self.framerLock.lock()
                    self.sentFramesCounter += 1
                    self.framerLock.unlock()
                }
            }
            // 原件和实时链路始终优先，分类仅旁听本次收音。
            hints?.feed(samples)
        }

        self.audioRunning = true
        self.client = liveClient
        liveClient.open()
    }

    private func liveStateLabel(ws: String) -> String {
        if ws == "已连接" {
            return isMovieMode ? "收音中 · 放片中" : "收音中 · 实时"
        }
        return "收音中 · \(ws)"
    }

    // MARK: - 实时字幕、落盘与崩溃恢复

    private func restoreTranscriptTail(for unfinished: ClassSession) {
        let rawLines = store.readTranscriptTail(sessionId: unfinished.id, maxLines: 100)
        let parsed = rawLines.compactMap(parseTranscriptLine)
        let upto = unfinished.outline?.upto ?? 0
        guard !parsed.isEmpty else {
            nextSeq = upto
            return
        }

        let n = parsed.count
        let base = upto > 0 ? upto : n
        var restoredSentences: [TranscriptSentence] = []
        restoredSentences.reserveCapacity(n)

        for (idx, item) in parsed.enumerated() {
            let seq = base - n + 1 + idx
            let wall = wallDate(forNetSeconds: item.sec, session: unfinished) ?? unfinished.startedAt
            let ms = Int64((wall.timeIntervalSince1970 * 1000).rounded())
            restoredSentences.append(TranscriptSentence(seq: seq, text: item.text, atMs: ms, fin: true, movie: false))
        }

        sentences = restoredSentences
        nextSeq = base
        captions = restoredSentences.suffix(Self.maxVisibleCaptions).map { s in
            CaptionLine(id: "restored:\(s.seq)", text: s.text, fin: true)
        }
    }

    private func handleLiveMessage(gen: Int, message: LiveMessage) {
        guard isRunning, !isPaused else { return }
        if case .ok = message {
            advanceNameGeneration(to: gen)
            return
        }
        guard case .sentence(let sentenceId, let raw, let fin) = message else { return }
        advanceNameGeneration(to: gen)
        // 换链重叠期内保留旧链的最后定稿，但不让旧链再发起点名。
        guard gen == nameGeneration || fin else { return }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        let now = Date()
        let nowMs = Int64((now.timeIntervalSince1970 * 1000).rounded())
        let key = "\(captureEpoch):\(gen):\(sentenceId)"

        // 更新可见字幕列表
        if let idx = captions.firstIndex(where: { $0.id == key }) {
            captions[idx].text = text
            captions[idx].fin = fin
        } else {
            captions.append(CaptionLine(id: key, text: text, fin: fin))
            if captions.count > Self.maxVisibleCaptions {
                captions.removeFirst(captions.count - Self.maxVisibleCaptions)
            }
        }

        // 更新全量字幕数组（供前段/末尾切片与滚动提纲）
        let music = !text.isEmpty && soundHints?.musicLikely() == true
        if let sIdx = sentenceIndexByKey[key], sIdx < sentences.count {
            sentences[sIdx].text = text
            sentences[sIdx].fin = fin
            // 同一句任一修订含人声或不确定，整句不再标为音乐。
            if !music { sentences[sIdx].suspectedMusic = false }
            if fin {
                sentences[sIdx].atMs = nowMs
            }
        } else {
            nextSeq += 1
            var s = TranscriptSentence(seq: nextSeq, text: text, atMs: nowMs, fin: fin, movie: isMovieMode)
            s.suspectedMusic = music
            sentences.append(s)
            sentenceIndexByKey[key] = sentences.count - 1
            if sentences.count > Self.maxStoredSentences {
                let dropCount = sentences.count - Self.trimStoredSentencesTo
                sentences.removeFirst(dropCount)
                var rebuilt: [String: Int] = [:]
                for (k, oldIdx) in sentenceIndexByKey where oldIdx >= dropCount {
                    rebuilt[k] = oldIdx - dropCount
                }
                sentenceIndexByKey = rebuilt
            }
        }

        // 定稿的更正也必须参与判废。旧连接收尾只归档，不能触发或覆盖新连接的预览。
        if gen == nameGeneration {
            var excluded = isMovieMode
            if let index = sentenceIndexByKey[key], sentences.indices.contains(index) {
                let s = sentences[index]
                let aside = textFocusEnabled && !isMovieMode && !s.movie && !s.suspectedMusic &&
                    ContextHints.isAside(text, seq: s.seq, atMs: nowMs, sentences: sentences,
                                         nameHit: pinyinMatcher.match(in: text) != nil)
                // 中间帧只保护当前题目；发给中转的范围必须来自定稿。
                sentences[index].suspectedAside = fin && aside
                excluded = isMovieMode || (textFocusEnabled && (s.movie || s.suspectedMusic || aside))
            }
            let oldQuestion = episode.current
            let start = episode.observe(key: key, text: text, final: fin, atMs: nowMs,
                                        names: pinyinMatcher.names, excluded: excluded)
            if let photo = answerPhoto, photo.policy.isBound,
               !photoIsCurrent(photo) || photo.policy.invalidated(by: text, key: key, names: pinyinMatcher.names,
                                                                  excluded: excluded,
                                                                  seq: sentenceIndexByKey[key].map { self.sentences[$0].seq }) {
                discardAnswerPhoto()
            }
            if oldQuestion?.key != episode.current?.key || oldQuestion?.text != episode.current?.text {
                calledPreviewAt = nil
                roundPreview = nil
            }
            if let job = preJob, job.questionKey != episode.current?.key ||
                job.source.invalidated(by: text, key: key, names: pinyinMatcher.names,
                                       excluded: excluded) {
                dropPre()
            }
            if (adoptedPre?.source ?? callEvidence)?.invalidated(by: text, key: key, names: pinyinMatcher.names,
                                                               excluded: excluded) == true {
                if isAsking {
                    cancelActiveAsk()
                    chain = []
                    activeSheet = ActiveSheet(kind: .answer, status: "题目已变更，请重新提问", isError: true)
                }
                callEvidence = nil
                calledPreviewAt = nil
                roundPreview = nil
            }
            if let source = gateSource, source.key == key,
               text.isEmpty || pinyinMatcher.match(in: text) != source.hit {
                retractNameCandidate()
            }
            if start && !excluded, let q = episode.current {
                maybeStartPre(sentence: q.evidence[q.key] ?? q.text, key: q.key)
            }
        }
        if text.isEmpty {
            _ = pinyinMatcher.feed(key: key, text: text, fin: fin, now: now)
            scheduleNameDeadline()
            return
        }

        if fin, finalizedKeys.insert(key).inserted {
            finalizedCount += 1
            finalizedChars += text.count

            // 实时字幕定稿边收到边追加落盘（后台串行队列，不阻塞主线程）
            if let s = session {
                let singleLine = text
                    .replacingOccurrences(of: "\r\n", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !singleLine.isEmpty {
                    let netSec = sessionElapsedSeconds(s, now: now)
                    store.appendTranscriptLine(sessionId: s.id, line: "[\(formatNetStamp(netSec))] \(singleLine)")
                }
            }

            if gen == nameGeneration && !isMovieMode {
                checkMovieHint(nowMs: nowMs)
            }
        }

        // 点名检测
        guard gen == nameGeneration, !pinyinMatcher.names.isEmpty, canStartNameGate, fin || health.gate else { return }
        if isMovieMode {
            guard fin, nameCue(text) else { return }
        }

        if let hit = pinyinMatcher.feed(key: key, text: text, fin: fin, now: now) {
            triggerCallCandidate(hit: hit, line: text, key: key)
        } else {
            scheduleNameDeadline()
        }
    }

    private func checkMovieHint(nowMs: Int64) {
        guard !isMovieMode else { return }
        guard Date().timeIntervalSince(lastMovieHintAt) >= ClassroomConstants.movieHintSec else { return }
        let recent20 = recentTranscript(sentences: sentences, nowMs: nowMs, sec: 20)
        if looksForeign(recent20) {
            lastMovieHintAt = Date()
            movieHintVisible = true
        }
    }

    // MARK: - 点名把关与抢占（§1.5）

    private var canStartNameGate: Bool {
        isRunning && !isPaused && session != nil && askKind != .rollcall && gateTask == nil
    }

    private func clearNameDeadline() {
        nameWork?.cancel()
        nameWork = nil
        nameDeadline = nil
        pinyinMatcher.clearPending()
    }

    private func advanceNameGeneration(to gen: Int) {
        guard gen > nameGeneration else { return }
        if nameGeneration != 0 {
            resetRound()
            // 断线时未定稿的半句不能混入新请求。已经写入的定稿和本机录音原样保留。
            for i in sentences.indices where !sentences[i].fin { sentences[i].text = "" }
            captions.removeAll { !$0.fin }
        }
        nameGeneration = gen
        clearNameDeadline()
        // 已定稿的真实点名可继续等待判断，未定稿的称呼不能跨连接触发。
        if let source = gateSource, let index = sentenceIndexByKey[source.key],
           sentences.indices.contains(index), sentences[index].fin { return }
        if gateSource != nil { retractNameCandidate() }
    }

    private func scheduleNameDeadline() {
        // 旧中转没有点名判断能力时不额外根据定时器触发。
        let deadline = canStartNameGate && !isMovieMode && health.gate ? pinyinMatcher.nextDeadline() : nil
        guard deadline != nameDeadline else { return }
        nameWork?.cancel()
        nameWork = nil
        nameDeadline = deadline
        guard let deadline else { return }
        let epoch = captureEpoch, gen = nameGeneration
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.captureEpoch == epoch, self.nameGeneration == gen,
                  self.nameDeadline == deadline else { return }
            self.nameWork = nil
            self.nameDeadline = nil
            guard self.canStartNameGate, !self.isMovieMode, self.health.gate else {
                self.pinyinMatcher.clearPending()
                return
            }
            if let hit = self.pinyinMatcher.pollHit(now: Date()) {
                if let index = self.sentenceIndexByKey[hit.key], self.sentences.indices.contains(index),
                   self.pinyinMatcher.match(in: self.sentences[index].text) == hit.name {
                    self.triggerCallCandidate(hit: hit.name, line: self.sentences[index].text, key: hit.key)
                } else {
                    self.pinyinMatcher.retractPendingGate(key: hit.key, name: hit.name)
                }
            }
            self.scheduleNameDeadline()
        }
        nameWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline.timeIntervalSinceNow), execute: work)
    }

    private func retractNameCandidate() {
        guard let source = gateSource else { return }
        if let ownID = source.ownPreID, preJob?.id == ownID {
            if let photo = preJob?.photo, photo.id == answerPhoto?.id { discardAnswerPhoto() }
            dropPre()
        }
        cancelGate()
        pinyinMatcher.retractPendingGate(key: source.key, name: source.hit)
        appendLog(event: "call_retract")
    }

    private func triggerCallCandidate(hit: String, line: String, key: String) {
        // 正在出的本身是点名答案时才拦；普通提问 / 刚讲了啥允许进 gate，放行后再抢占
        guard canStartNameGate else { return }
        clearNameDeadline()
        if !isMovieMode { episode.signal(atMs: nowMs()) }
        let available = isPreUsable()
        let ready = available && preJob?.done == true && !(preJob?.text.isEmpty ?? true)
        // 与「点名后才启动」分开统计，不能用历史记录里的 pre 字段代替已备好比例。
        let wasReady = ready && preJob?.triggerKey != key
        if !health.gate {
            nameHits += 1
            appendLog(event: "call_no_gate(ready=\(wasReady ? 1 : 0))")
            preemptIfNeededAndDispatchCall(hit: hit)
            return
        }

        let ownPre: PreJob?
        if available {
            // 这句定稿也可能先进入了普通问句路径。只有同一句发起的答复随判否撤销。
            ownPre = preJob?.triggerKey == key ? preJob : nil
        } else {
            ownPre = isMovieMode ? nil : startPre(key: key, sentence: line, allowWhileAsking: true)
        }
        let token = UUID()
        gateToken = token
        gateSource = (key, hit, ownPre?.id)
        let t0 = Date()
        let subject = session?.title ?? settings.subject
        let tail = recentTranscript(sentences: sentences, nowMs: nowMs(), sec: ClassroomConstants.followSec)
        let names = pinyinMatcher.names

        gateTask = Task { [weak self] in
            guard !Task.isCancelled, let self, self.gateToken == token else { return }
            let verdict = await self.runGateWithTimeout(subject: subject, tail: tail, names: names)
            guard self.gateToken == token else { return }
            self.gateToken = nil
            self.gateSource = nil
            self.gateTask = nil
            guard self.session != nil, !self.isPaused else { return }
            let ms = max(0, Int(Date().timeIntervalSince(t0) * 1000))
            self.appendLog(event: "gate(ms=\(ms),verdict=\(verdict.rawValue),ready=\(wasReady ? 1 : 0))")

            if verdict == .no {
                // 只丢弃本次新开的备答，原有备答保留；退回冷却；完全不碰当前普通提问
                if let own = ownPre, self.preJob?.id == own.id {
                    if let photo = own.photo, photo.id == self.answerPhoto?.id { self.discardAnswerPhoto() }
                    self.dropPre()
                }
                self.pinyinMatcher.rollbackCooldown(for: hit)
                self.recordMark(
                    at: t0,
                    kind: "gate_no",
                    more: 0,
                    answer: nil,
                    error: "",
                    pre: false,
                    name: hit,
                    line: String(line.prefix(120))
                )
                self.appendLog(event: "gate_no")
                return
            }

            self.nameHits += 1
            self.appendLog(event: "点名确认(\(verdict.rawValue))")
            self.preemptIfNeededAndDispatchCall(hit: hit)
        }
    }

    private func preemptIfNeededAndDispatchCall(hit: String) {
        if isAsking && askKind != .rollcall {
            cancelActiveAsk()
        }
        dispatchConfirmedCall(hit: hit)
    }

    private func runGateWithTimeout(subject: String, tail: String, names: [String]) async -> GateVerdict {
        let body = AskBody.gate(subject: subject, tail: tail, names: names)
        let baseURL = settings.url
        let pass = settings.pass

        return await withTaskGroup(of: GateVerdict.self) { group in
            group.addTask { [askClient] in
                var out = ""
                var gotErr = false
                do {
                    try await askClient.streamAsk(baseURL: baseURL, pass: pass, body: body) { ev in
                        switch ev {
                        case .delta(let piece):
                            out += piece
                        case .error:
                            gotErr = true
                        default:
                            break
                        }
                    }
                    return gotErr ? .unsure : parseGate(out)
                } catch {
                    return .unsure
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(ClassroomConstants.gateWaitSec * 1_000_000_000))
                return .unsure
            }
            let first = await group.next() ?? .unsure
            group.cancelAll()
            return first
        }
    }

    func cancelGate() {
        clearNameDeadline()
        if let source = gateSource {
            pinyinMatcher.rollbackCooldown(for: source.hit)
        }
        gateToken = nil
        gateSource = nil
        gateTask?.cancel()
        gateTask = nil
    }

    private func dispatchConfirmedCall(hit: String) {
        let isBackground = UIApplication.shared.applicationState == .background
        if isBackground {
            handleLockedCall(hit: hit)
        } else {
            ask(more: 0, why: "听到「\(hit)」", fresh: false, callName: hit)
        }
    }

    // MARK: - 请求代号与耗时日志（§1.2 / §1.10）

    private func beginAsk(_ kind: AskKind, logKind: String, pre: Bool = false) -> Int {
        activePhotoUse = adoptedPre?.photo
        if kind != .rollcall { calledPreviewAt = nil; roundPreview = nil }
        calledQuestion = kind == .rollcall ? episode.current?.text : nil
        callEvidence = kind == .rollcall ? adoptedPre?.source : nil
        askToken += 1
        let token = askToken
        askKind = kind
        isAsking = true
        askTiming = AskTiming(
            token: token,
            kind: logKind,
            call: kind == .rollcall,
            pre: pre,
            t0: Date(),
            leadAt: nil
        )
        return token
    }

    private func isCurrent(_ token: Int) -> Bool {
        token == askToken
    }

    private func endAsk(_ token: Int) {
        guard isCurrent(token) else { return }
        adoptedPre = nil
        activeNotificationID = nil
        isAsking = false
        askKind = nil
        refreshRoundPreview()
        if askTiming?.token == token {
            askTiming = nil
        }
    }

    private func noteLeadIfReady(token: Int, answerText: String, force: Bool = false) {
        guard isCurrent(token), var timing = askTiming, timing.token == token, timing.leadAt == nil else { return }
        guard timing.kind != "recap" else { return }
        let split = splitLead(answerText)
        guard !split.lead.isEmpty else { return }
        let sentenceComplete = !split.rest.isEmpty || split.lead.last.map { "。！？!?」』”\"".contains($0) } == true
        if sentenceComplete || force {
            timing.leadAt = Date()
            askTiming = timing
        }
    }

    private func finishAskSuccess(token: Int) {
        guard isCurrent(token) else { return }
        if let timing = askTiming, timing.token == token {
            let now = Date()
            let totalMs = max(0, Int((now.timeIntervalSince(timing.t0) * 1000).rounded()))
            let leadMs: Int = {
                guard timing.kind != "recap", let leadAt = timing.leadAt else { return -1 }
                return max(0, Int((leadAt.timeIntervalSince(timing.t0) * 1000).rounded()))
            }()
            appendLog(event: "ask_ok(kind=\(timing.kind),pre=\(timing.pre ? 1 : 0),call=\(timing.call ? 1 : 0),lead_ms=\(leadMs),ms=\(totalMs),img=\(activePhotoUse?.sentPath == nil ? 0 : 1))")
        }
        endAsk(token)
    }

    private func finishAskError(token: Int) {
        guard isCurrent(token) else { return }
        if let timing = askTiming, timing.token == token {
            let totalMs = max(0, Int((Date().timeIntervalSince(timing.t0) * 1000).rounded()))
            appendLog(event: "ask_err(kind=\(timing.kind),pre=\(timing.pre ? 1 : 0),call=\(timing.call ? 1 : 0),ms=\(totalMs))")
        }
        endAsk(token)
    }

    /// 同步取消当前请求并记 ask_cancel；不等待旧任务自己退出。
    func cancelActiveAsk() {
        activePhotoUse = nil
        callEvidence = nil
        calledQuestion = nil
        calledPreviewAt = nil
        roundPreview = nil
        let wasAsking = isAsking
        if let timing = askTiming, timing.token == askToken {
            let totalMs = max(0, Int((Date().timeIntervalSince(timing.t0) * 1000).rounded()))
            appendLog(event: "ask_cancel(kind=\(timing.kind),call=\(timing.call ? 1 : 0),ms=\(totalMs))")
        }
        askToken += 1
        askTiming = nil
        adoptedPre?.onUpdate = nil
        adoptedPre?.task?.cancel()
        adoptedPre = nil
        if let id = activeNotificationID {
            TestNotifier.withdraw(identifier: id)
            activeNotificationID = nil
            pendingAnswerAt = nil
        }
        isAsking = false
        askKind = nil
        activeAskTask?.cancel()
        activeAskTask = nil
        if wasAsking {
            activeSheet?.isStreaming = false
            activeSheet?.status = "已取消"
        }
    }

    /// 锁屏点名：1.2s 内没出保命句先推保底通知，保命句就绪后用同一 identifier 覆盖；点通知或 60s 内回前台自动弹卡。
    private func handleLockedCall(hit: String) {
        calledPreviewAt = nil
        roundPreview = nil
        let notifyId = "call-\(UUID().uuidString)"
        let rollcallInfo: [AnyHashable: Any] = ["kind": "rollcall"]
        let t0 = Date()
        var pushedLead = false

        pendingAnswerAt = t0
        activeNotificationID = notifyId
        let selectedPre = isPreUsable() ? takePre() : nil
        let usePre = selectedPre != nil
        let token = beginAsk(.rollcall, logKind: "answer", pre: usePre)

        activeSheet = ActiveSheet(
            kind: .answer,
            status: usePre ? "提前备答中（锁屏收到）" : "听到「\(hit)」· 锁屏生成中",
            isStreaming: true,
            fromPre: usePre,
            at: t0,
            isNameCall: true
        )

        let fallbackTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(ClassroomConstants.lockAlertFallbackSec * 1_000_000_000))
            guard !Task.isCancelled, let self, self.isCurrent(token), !pushedLead else { return }
            TestNotifier.notify(
                identifier: notifyId,
                title: "声记·课堂",
                body: "老师可能在点名",
                userInfo: rollcallInfo
            )
        }

        func tryPushLead(from text: String, force: Bool) {
            guard self.isCurrent(token) else { return }
            let parsed = parseAnswer(text)
            self.activeSheet?.answer = parsed
            self.noteLeadIfReady(token: token, answerText: parsed.answer, force: force)

            guard !pushedLead else { return }
            let split = splitLead(parsed.answer)
            guard !split.lead.isEmpty else { return }
            let sentenceComplete = !split.rest.isEmpty || split.lead.last.map { "。！？!?」』”\"".contains($0) } == true
            if sentenceComplete || force {
                pushedLead = true
                fallbackTask.cancel()
                TestNotifier.notify(
                    identifier: notifyId,
                    title: "声记·课堂 · 保命句",
                    body: String(split.lead.prefix(120)),
                    userInfo: rollcallInfo
                )
            }
        }

        activeAskTask?.cancel()
        activeAskTask = Task { [weak self] in
            defer { fallbackTask.cancel() }
            guard !Task.isCancelled, let self, self.isCurrent(token) else { return }

            if let job = selectedPre {
                tryPushLead(from: job.text, force: job.done)
                if !job.done {
                    job.onUpdate = { [weak self] in
                        guard let self, self.isCurrent(token) else { return }
                        tryPushLead(from: job.text, force: job.done)
                    }
                    await self.awaitAdoptedPre(job)
                    job.onUpdate = nil
                }
                guard self.isCurrent(token) else { return }
                if job.error == nil, !job.text.isEmpty {
                    tryPushLead(from: job.text, force: true)
                    let parsed = parseAnswer(job.text)
                    self.chain = [QAItem(q: parsed.question, a: parsed.answer)]
                    self.recordMark(at: job.t0, kind: "answer", more: 0, answer: parsed, error: "", pre: true, name: hit)
                    self.activeSheet = ActiveSheet(
                        kind: .answer,
                        status: "已提前备好（锁屏收到）",
                        isStreaming: false,
                        fromPre: true,
                        at: job.t0,
                        isNameCall: true,
                        answer: parsed
                    )
                    self.finishAskSuccess(token: token)
                    return
                }
            }
            if usePre {
                // 备答失败时改用当前字幕正式提问。撤回会使 token 失效，不能触发重发。
                self.adoptedPre = nil
                if var timing = self.askTiming, timing.token == token {
                    timing.pre = false
                    self.askTiming = timing
                }
                self.activeSheet?.fromPre = false
            }

            // 无可用备答或备答失败：直接请求 answer
            var text = ""
            do {
                let body = self.makeAnswerBody(more: 0, pre: false)
                try await self.streamAskWithNotesRetry(body: body, photo: self.activePhotoUse) { ev in
                    guard self.isCurrent(token) else { throw CancellationError() }
                    switch ev {
                    case .delta(let piece):
                        text += piece
                        tryPushLead(from: text, force: false)
                    case .error(let msg, _, _):
                        throw AskHTTPError(status: 500, message: msg)
                    default:
                        break
                    }
                }
                guard self.isCurrent(token) else { return }
                tryPushLead(from: text, force: true)
                let parsed = parseAnswer(text)
                self.chain = [QAItem(q: parsed.question, a: parsed.answer)]
                self.recordMark(at: t0, kind: "answer", more: 0, answer: parsed, error: "", pre: false, name: hit)
                self.activeSheet = ActiveSheet(
                    kind: .answer,
                    status: "锁屏收到",
                    isStreaming: false,
                    at: t0,
                    isNameCall: true,
                    answer: parsed
                )
                self.finishAskSuccess(token: token)
            } catch is CancellationError {
                guard self.isCurrent(token) else { return }
                self.activeSheet?.isStreaming = false
                self.activeSheet?.status = "已取消"
                self.endAsk(token)
            } catch {
                guard self.isCurrent(token) else { return }
                if !pushedLead {
                    pushedLead = true
                    fallbackTask.cancel()
                    TestNotifier.notify(
                        identifier: notifyId,
                        title: "声记·课堂",
                        body: "老师可能在点名（打开查看）",
                        userInfo: rollcallInfo
                    )
                }
                self.activeSheet?.isStreaming = false
                self.activeSheet?.isError = true
                self.activeSheet?.status = "出错了：\(error.localizedDescription)"
                self.recordMark(at: t0, kind: "answer", more: 0, answer: nil, error: error.localizedDescription, pre: false, name: hit)
                self.finishAskError(token: token)
            }
        }
    }

    // MARK: - 提前备答（Pre）

    private func resetRound() {
        if answerPhoto?.policy.isBound == true { discardAnswerPhoto() }
        episode.reset()
        calledPreviewAt = nil
        calledQuestion = nil
        callEvidence = nil
        roundPreview = nil
        dropPre()
    }

    private func refreshRoundPreview() {
        guard canAskNow, !isMovieMode else { roundPreview = nil; return }
        let preview: RoundPreview?
        if let since = calledPreviewAt, let sheet = activeSheet, sheet.isNameCall, !sheet.isHistory {
            let lead = splitLead(sheet.answer.answer).lead
            let issue = sheet.isError ? "生成失败，可重新问" : (!sheet.isStreaming && lead.isEmpty ? "没有可用回答" : nil)
            preview = RoundPreview(question: calledQuestion ?? sheet.answer.question,
                                   lead: lead, called: true, startedAt: since, canOpen: true, issue: issue)
        } else if !isAsking, let current = episode.current, let job = preJob,
                  current.key == job.questionKey, job.error == nil,
                  !job.done || !job.text.isEmpty {
            let parsed = parseAnswer(job.text)
            let lead = splitLead(parsed.answer).lead
            preview = job.done && lead.isEmpty ? nil :
                RoundPreview(question: current.text, lead: lead, called: false,
                             startedAt: job.t0, canOpen: true)
        } else {
            preview = nil
        }
        if roundPreview != preview { roundPreview = preview }
    }

    /// 预览里的完整答案只读现有结果或接管原请求，不启动另一笔付费任务。
    func openRoundAnswer() {
        guard canAskNow, let preview = roundPreview, preview.canOpen else { return }
        if preview.called, calledPreviewAt != nil, activeSheet?.isNameCall == true {
            if let use = activePhotoUse, validPhoto(for: use) == nil { return }
            modal = .answer
        } else if !isAsking, !episode.expire(atMs: nowMs()), isPreUsable(), let job = takePre() {
            cancelGate()
            adoptPre(job: job, why: "", allowFallback: false)
        } else {
            roundPreview = nil
        }
    }

    func reaskRound() {
        guard canAskNow, roundPreview?.canOpen == true else { return }
        if isAsking {
            guard askKind == .rollcall else { return }
            cancelActiveAsk()
        }
        resetRound()
        ask(fresh: true)
    }

    private func isPreUsable() -> Bool {
        if episode.expire(atMs: nowMs()) { dropPre() }
        guard let job = preJob, job.error == nil else { return false }
        if let use = job.photo {
            guard validPhoto(for: use) != nil else { dropPre(); return false }
        } else if answerPhoto != nil && screenReference(atMs: nowMs()) != nil {
            dropPre()
            return false
        }
        guard job.notesHash == notesSync.activeHash, job.questionKey == episode.current?.key,
              !job.done || !job.text.isEmpty else { dropPre(); return false }
        let ref = job.done ? (job.doneAt ?? job.t0) : job.t0
        guard Date().timeIntervalSince(ref) < ClassroomConstants.preTTLSec else { dropPre(); return false }
        return true
    }

    private func takePre() -> PreJob? {
        let j = preJob
        preJob = nil
        j?.onUpdate = nil
        roundPreview = nil
        adoptedPre = j
        return j
    }

    private func dropPre() {
        preJob?.task?.cancel()
        preJob?.onUpdate = nil
        preJob = nil
        if calledPreviewAt == nil { roundPreview = nil }
    }

    // 已接管的备答不在 preJob 中。暂停或取消时也要一并终止它的请求。
    private func awaitAdoptedPre(_ job: PreJob) async {
        guard let task = job.task else { return }
        await withTaskCancellationHandler(operation: { await task.value }, onCancel: { task.cancel() })
    }

    private func maybeStartPre(sentence: String, key: String) {
        guard isRunning, !isPaused, !isMovieMode, !isAsking, health.kindsOk else { return }
        guard episode.current?.key == key, !isPreUsable() else { return }
        _ = startPre(key: key, sentence: sentence)
    }

    @discardableResult
    private func startPre(key: String, sentence: String, allowWhileAsking: Bool = false) -> PreJob? {
        // 疑问句和待判定的点名共用限额。确认点名后仍可直接生成正式答案。
        let now = Date()
        guard session != nil, isRunning, !isPaused, !isMovieMode, health.kindsOk,
              allowWhileAsking || !isAsking,
              preCount < ClassroomConstants.preMax,
              now.timeIntervalSince(lastPreAt) >= ClassroomConstants.preGapSec
        else { return nil }
        lastPreAt = now
        preCount += 1
        dropPre()

        let atMs = nowMs()
        let (body, used) = answerRequest(more: 0, pre: true, atMs: atMs)
        let job = PreJob(source: evidenceSnapshot(used, key: key, text: sentence),
                         notesHash: notesSync.activeHash, triggerKey: key, questionKey: episode.current?.key)
        job.photo = bindAnswerPhoto(atMs: atMs, used: used, evidence: job.source)
        preJob = job
        job.onUpdate = { [weak self, weak job] in
            guard let self, let job, self.preJob === job else { return }
            self.refreshRoundPreview()
        }
        refreshRoundPreview()

        job.task = Task { [weak self, weak job] in
            guard !Task.isCancelled, let self, let job else { return }
            do {
                try await self.streamAskWithNotesRetry(body: body, photo: job.photo) { ev in
                    try Task.checkCancellation()
                    switch ev {
                    case .delta(let piece):
                        job.text += piece
                        job.onUpdate?()
                    case .error(let msg, _, _):
                        throw AskHTTPError(status: 500, message: msg)
                    default:
                        break
                    }
                }
            } catch is CancellationError {
                job.error = "abort"
            } catch {
                job.error = error.localizedDescription
            }
            job.done = true
            job.doneAt = Date()
            job.onUpdate?()
        }
        return job
    }

    // MARK: - 手动提问 / 接追问 / 刚讲了啥 / 历史复看

    func onAskTapped() {
        guard session != nil else { return }
        if roundPreview?.called == true { openRoundAnswer(); return }
        if isAsking {
            // 生成中把答案卡收起后，再点提问直接重新弹出，不发新请求
            modal = .answer
            return
        }
        if isPaused {
            showToast("已暂停，点继续后再提问")
            return
        }
        Haptics.light()
        ask(more: 0, why: "", fresh: false)
    }

    func ask(more: Int = 0, why: String = "", fresh: Bool = false, callName: String? = nil, playHaptic: Bool = true) {
        guard session != nil, !isAsking else { return }
        guard !isPaused else {
            showToast("已暂停，点继续后再提问")
            return
        }
        cancelGate()

        let isCall = callName != nil
        if !isCall && fresh && more == 0 { resetRound() }
        // 前台在原位置显示首句。已打开的答案层仍更新原层，放片时保持原有提醒。
        calledPreviewAt = isCall && !isMovieMode && modal != .answer ? Date() : nil
        if isCall && playHaptic && callHapticEnabled {
            Haptics.warning()
        }

        if more == 0, !fresh, isPreUsable(), let job = takePre() {
            adoptPre(job: job, why: why, callName: callName)
            return
        }

        dropPre()
        let token = beginAsk(isCall ? .rollcall : .manual, logKind: "answer", pre: false)
        if more == 0 { chain = [] }
        let t0 = Date()
        activeSheet = ActiveSheet(
            kind: .answer,
            status: why.isEmpty ? "处理中" : "\(why) · 处理中",
            isStreaming: true,
            at: t0,
            isNameCall: isCall,
            moreCount: more
        )
        if calledPreviewAt == nil { modal = .answer }

        // 在当前事件内冻结正式请求的原题和证据，避免异步启动前被同编号的修订替换。
        let body = makeAnswerBody(more: more, pre: false)
        let photo = activePhotoUse
        activeAskTask?.cancel()
        activeAskTask = Task { [weak self] in
            guard !Task.isCancelled, let self, self.isCurrent(token) else { return }
            var text = ""
            let slowTask = self.makeSlowStatusTask(token: token, prefix: "生成中")
            do {
                try await self.streamAskWithNotesRetry(body: body, photo: photo) { ev in
                    guard self.isCurrent(token) else { throw CancellationError() }
                    switch ev {
                    case .stage(let s, let partial):
                        if s == "llm" {
                            self.activeSheet?.status = partial ? "生成中 · 部分未识别" : "生成中"
                        }
                    case .delta(let piece):
                        text += piece
                        let parsed = parseAnswer(text)
                        self.activeSheet?.answer = parsed
                        self.noteLeadIfReady(token: token, answerText: parsed.answer)
                    case .error(let msg, _, _):
                        throw AskHTTPError(status: 500, message: msg)
                    default:
                        break
                    }
                }
                slowTask.cancel()
                guard self.isCurrent(token) else { return }
                let parsed = parseAnswer(text)
                self.noteLeadIfReady(token: token, answerText: parsed.answer, force: true)
                let sec = String(format: "%.1f 秒", Date().timeIntervalSince(t0))
                self.activeSheet?.answer = parsed
                self.activeSheet?.isStreaming = false
                self.activeSheet?.status = sec
                self.chain = [QAItem(q: parsed.question, a: parsed.answer)]
                self.recordMark(at: t0, kind: "answer", more: more, answer: parsed, error: "", pre: false, name: callName)
                self.finishAskSuccess(token: token)
            } catch is CancellationError {
                slowTask.cancel()
                guard self.isCurrent(token) else { return }
                self.activeSheet?.isStreaming = false
                self.activeSheet?.status = "已取消"
                self.endAsk(token)
            } catch {
                slowTask.cancel()
                guard self.isCurrent(token) else { return }
                self.activeSheet?.isStreaming = false
                self.activeSheet?.isError = true
                self.activeSheet?.status = "出错了：\(error.localizedDescription)"
                self.recordMark(at: t0, kind: "answer", more: more, answer: nil, error: error.localizedDescription, pre: false, name: callName)
                self.finishAskError(token: token)
            }
        }
    }

    private func adoptPre(job: PreJob, why: String, callName: String? = nil, allowFallback: Bool = true) {
        let isCall = callName != nil
        let token = beginAsk(isCall ? .rollcall : .manual, logKind: "answer", pre: true)
        chain = []
        let initialParsed = job.text.isEmpty ? ParsedAnswer() : parseAnswer(job.text)
        activeSheet = ActiveSheet(
            kind: .answer,
            status: job.done ? "预备答案" : (why.isEmpty ? "提前备答中" : "\(why) · 提前备答中"),
            isStreaming: !job.done,
            fromPre: true,
            at: job.t0,
            isNameCall: isCall,
            answer: initialParsed
        )
        if calledPreviewAt == nil { modal = .answer }
        if !initialParsed.answer.isEmpty {
            noteLeadIfReady(token: token, answerText: initialParsed.answer, force: job.done)
        }

        activeAskTask?.cancel()
        activeAskTask = Task { [weak self] in
            guard !Task.isCancelled, let self, self.isCurrent(token) else {
                job.task?.cancel()
                return
            }
            if !job.done {
                job.onUpdate = { [weak self] in
                    guard let self, self.isCurrent(token), !job.text.isEmpty else { return }
                    let parsed = parseAnswer(job.text)
                    self.activeSheet?.answer = parsed
                    self.noteLeadIfReady(token: token, answerText: parsed.answer)
                }
                await self.awaitAdoptedPre(job)
                job.onUpdate = nil
            }
            guard self.isCurrent(token) else { return }
            if job.error == "abort" {
                self.activeSheet?.isStreaming = false
                self.activeSheet?.status = "已取消"
                self.endAsk(token)
                return
            }
            if job.error != nil || job.text.isEmpty {
                if !allowFallback {
                    self.activeSheet = ActiveSheet(kind: .answer, status: "备答未完成，可重新问", isError: true)
                    self.finishAskError(token: token)
                    return
                }
                self.endAsk(token)
                self.ask(more: 0, why: why, fresh: true, callName: callName, playHaptic: false)
                return
            }
            let parsed = parseAnswer(job.text)
            self.noteLeadIfReady(token: token, answerText: parsed.answer, force: true)
            self.activeSheet?.answer = parsed
            self.activeSheet?.isStreaming = false
            self.activeSheet?.status = "预备答案"
            self.chain = [QAItem(q: parsed.question, a: parsed.answer)]
            self.recordMark(at: job.t0, kind: "answer", more: 0, answer: parsed, error: "", pre: true, name: callName)
            self.finishAskSuccess(token: token)
        }
    }

    func followup() {
        guard session != nil, !isAsking, !isPaused, !chain.isEmpty, chain.count <= ClassroomConstants.followMax else { return }
        cancelGate()
        guard health.kindsOk else {
            showToast("中转不支持接追问")
            return
        }

        let token = beginAsk(.followup, logKind: "followup", pre: false)
        let t0 = Date()
        activeSheet = ActiveSheet(kind: .followup, status: "接追问 · 处理中", isStreaming: true, at: t0)
        modal = .answer

        activeAskTask?.cancel()
        activeAskTask = Task { [weak self] in
            guard !Task.isCancelled, let self, self.isCurrent(token) else { return }
            let body = self.makeFollowupBody()
            var text = ""
            let slowTask = self.makeSlowStatusTask(token: token, prefix: "追问生成中")
            do {
                try await self.streamAskWithNotesRetry(body: body) { ev in
                    guard self.isCurrent(token) else { throw CancellationError() }
                    switch ev {
                    case .stage(let s, _):
                        if s == "llm" { self.activeSheet?.status = "追问生成中" }
                    case .delta(let piece):
                        text += piece
                        let parsed = parseAnswer(text)
                        self.activeSheet?.answer = parsed
                        self.noteLeadIfReady(token: token, answerText: parsed.answer)
                    case .error(let msg, _, _):
                        throw AskHTTPError(status: 500, message: msg)
                    default:
                        break
                    }
                }
                slowTask.cancel()
                guard self.isCurrent(token) else { return }
                let parsed = parseAnswer(text)
                self.noteLeadIfReady(token: token, answerText: parsed.answer, force: true)
                self.chain.append(QAItem(q: parsed.question, a: parsed.answer))
                let sec = String(format: "%.1f 秒", Date().timeIntervalSince(t0))
                self.activeSheet?.answer = parsed
                self.activeSheet?.isStreaming = false
                self.activeSheet?.status = "追问 \(self.chain.count - 1)/\(ClassroomConstants.followMax) · \(sec)"
                self.recordMark(at: t0, kind: "followup", more: 0, answer: parsed, error: "", pre: false)
                self.finishAskSuccess(token: token)
            } catch is CancellationError {
                slowTask.cancel()
                guard self.isCurrent(token) else { return }
                self.activeSheet?.isStreaming = false
                self.activeSheet?.status = "已取消"
                self.endAsk(token)
            } catch {
                slowTask.cancel()
                guard self.isCurrent(token) else { return }
                self.activeSheet?.isStreaming = false
                self.activeSheet?.isError = true
                self.activeSheet?.status = "出错了：\(error.localizedDescription)"
                self.recordMark(at: t0, kind: "followup", more: 0, answer: nil, error: error.localizedDescription, pre: false)
                self.finishAskError(token: token)
            }
        }
    }

    func recap() {
        guard session != nil, !isAsking else { return }
        guard !isPaused else {
            showToast("已暂停，点继续后再提问")
            return
        }
        cancelGate()
        guard health.kindsOk else {
            showToast("中转不支持「刚讲了啥」")
            return
        }

        let tx = askTranscript(sentences: sentences, nowMs: nowMs(), tailSec: ClassroomConstants.recapSec,
                               frontSec: 0, focusEnabled: textFocusEnabled)
        let tail = tx.tail
        if tail.count < 10 {
            showToast("最近 3 分钟没有识别到内容")
            return
        }

        let token = beginAsk(.recap, logKind: "recap", pre: false)
        chain = []
        let t0 = Date()
        activeSheet = ActiveSheet(kind: .recap, status: "刚讲了啥 · 处理中", isStreaming: true, at: t0)
        modal = .answer

        activeAskTask?.cancel()
        activeAskTask = Task { [weak self] in
            guard !Task.isCancelled, let self, self.isCurrent(token) else { return }
            let subject = self.session?.title ?? self.settings.subject
            let ol = self.session?.outline?.text
            let body = AskBody.recap(subject: subject, tail: tail, outline: self.health.outline ? ol : nil,
                                     focus: tx.focus)
            var text = ""
            let slowTask = self.makeSlowStatusTask(token: token, prefix: "整理中")
            do {
                try await self.streamAskWithNotesRetry(body: body) { ev in
                    guard self.isCurrent(token) else { throw CancellationError() }
                    switch ev {
                    case .stage(let s, _):
                        if s == "llm" { self.activeSheet?.status = "整理中" }
                    case .delta(let piece):
                        text += piece
                        self.activeSheet?.recap = parseRecap(text)
                    case .error(let msg, _, _):
                        throw AskHTTPError(status: 500, message: msg)
                    default:
                        break
                    }
                }
                slowTask.cancel()
                guard self.isCurrent(token) else { return }
                let parsed = parseRecap(text)
                let sec = String(format: "%.1f 秒", Date().timeIntervalSince(t0))
                self.activeSheet?.recap = parsed
                self.activeSheet?.isStreaming = false
                self.activeSheet?.status = sec
                if !parsed.now.isEmpty || !parsed.points.isEmpty {
                    let combined = (parsed.now.isEmpty ? "" : "在讲\(parsed.now)。") + parsed.points.joined(separator: "；")
                    if self.recentRecap?.text != combined { self.dropPre() }
                    self.recentRecap = (combined, Date())
                }
                let stored = ParsedAnswer(
                    question: parsed.now.isEmpty ? "" : "在讲：\(parsed.now)",
                    keywords: [],
                    answer: parsed.points.joined(separator: "\n"),
                    basis: ""
                )
                self.recordMark(at: t0, kind: "recap", more: 0, answer: stored, error: "", pre: false)
                self.finishAskSuccess(token: token)
            } catch is CancellationError {
                slowTask.cancel()
                guard self.isCurrent(token) else { return }
                self.activeSheet?.isStreaming = false
                self.activeSheet?.status = "已取消"
                self.endAsk(token)
            } catch {
                slowTask.cancel()
                guard self.isCurrent(token) else { return }
                self.activeSheet?.isStreaming = false
                self.activeSheet?.isError = true
                self.activeSheet?.status = "出错了：\(error.localizedDescription)"
                self.recordMark(at: t0, kind: "recap", more: 0, answer: nil, error: error.localizedDescription, pre: false)
                self.finishAskError(token: token)
            }
        }
    }

    func reopenMark(at index: Int) {
        guard let s = session, index >= 0, index < s.marks.count else { return }
        if isAsking {
            showToast("正在出答案，稍后再看")
            return
        }
        cancelGate()
        let m = s.marks[index]
        guard isRealMark(m), m.error.isEmpty else { return }

        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm"
        let clock = fmt.string(from: m.at)
        let isCall = !(m.name ?? "").isEmpty

        if m.kind == "recap" {
            chain = []
            let nowText = m.question.hasPrefix("在讲：") ? String(m.question.dropFirst("在讲：".count)) : m.question
            let pts = m.answer.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
            activeSheet = ActiveSheet(
                kind: .recap,
                status: "回看 · \(clock)",
                isStreaming: false,
                isHistory: true,
                at: m.at,
                recap: ParsedRecap(now: nowText, points: pts)
            )
        } else {
            chain = chainFrom(s.marks, idx: index, maxFollowups: ClassroomConstants.followMax)
            activeSheet = ActiveSheet(
                kind: m.kind == "followup" ? .followup : .answer,
                status: "回看 · \(clock)",
                isStreaming: false,
                isHistory: true,
                at: m.at,
                isNameCall: isCall,
                answer: ParsedAnswer(question: m.question, keywords: m.keywords, answer: m.answer, basis: m.basis)
            )
        }
        modal = .answer
    }

    /// 历史存档复看（已下课）：纯只读，不重建追问链。
    func reopenArchived(_ s: ClassSession, at index: Int) {
        guard index >= 0, index < s.marks.count else { return }
        let m = s.marks[index]
        guard isRealMark(m), m.error.isEmpty else { return }
        if isAsking {
            showToast("正在出答案，稍后再看")
            return
        }
        // 上课中看旧课：不动本节的点名判定、追问链和待展示答案，关掉后换回本节的答案
        let duringClass = session != nil
        if duringClass {
            if gateSource != nil || pendingAnswerAt != nil {
                showToast("本节提问处理中，稍后再看旧课问答")
                return
            }
            if activeSheet?.isHistory != true {
                stashedLiveSheet = activeSheet
                stashedPreviewAt = calledPreviewAt
            }
        } else {
            cancelGate()
        }

        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm"
        let clock = fmt.string(from: m.at)
        let isCall = !(m.name ?? "").isEmpty

        if !duringClass { chain = [] }
        if m.kind == "recap" {
            let nowText = m.question.hasPrefix("在讲：") ? String(m.question.dropFirst("在讲：".count)) : m.question
            let pts = m.answer.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
            activeSheet = ActiveSheet(
                kind: .recap,
                status: "回看 · \(clock)",
                isStreaming: false,
                isHistory: true,
                at: m.at,
                recap: ParsedRecap(now: nowText, points: pts)
            )
        } else {
            activeSheet = ActiveSheet(
                kind: m.kind == "followup" ? .followup : .answer,
                status: "回看 · \(clock)",
                isStreaming: false,
                isHistory: true,
                at: m.at,
                isNameCall: isCall,
                answer: ParsedAnswer(question: m.question, keywords: m.keywords, answer: m.answer, basis: m.basis)
            )
        }
        activeSheet?.course = s.title
        modal = .answer
    }

    // MARK: - 滚动提纲（每 3 分钟）

    private func runOutlineIfNeeded() {
        guard isRunning, !isPaused, outlineTask == nil, health.outline, let s = session else { return }
        let old = s.outline
        let t0Ms = Int64((s.startedAt.timeIntervalSince1970 * 1000).rounded())
        let feed = outlineFeed(sentences: sentences, upto: old?.upto ?? 0, t0Ms: t0Ms, maxChars: ClassroomConstants.outlineFeedMaxChars)
        guard feed.text.count >= 40 else { return }

        // 相同输入最多在下个周期重试一次。新字幕或修订后的定稿可重新合并。
        let retry = lastOutlineAttempt?.feed == feed
        if retry && lastOutlineAttempt?.retried == true { return }
        lastOutlineAttempt = (feed, retry)
        let sessionId = s.id
        let body = AskBody.outline(
            subject: s.title,
            oldOutline: old?.text ?? "",
            tail: feed.text,
            movie: feed.movie,
            focus: textFocusEnabled ? [:] : nil
        )

        outlineTask = Task { [weak self] in
            guard !Task.isCancelled, let self else { return }
            // 暂停或换课同步清除任务。旧请求的收尾不能清除继续上课后的新请求。
            defer { if !Task.isCancelled { self.outlineTask = nil } }
            var out = ""
            do {
                try await self.askClient.streamAsk(baseURL: self.settings.url, pass: self.settings.pass, body: body) { ev in
                    switch ev {
                    case .delta(let piece):
                        await MainActor.run { out += piece }
                    case .error:
                        await MainActor.run { out = "" }
                    default:
                        break
                    }
                }
                guard !Task.isCancelled, self.isRunning, !self.isPaused, !out.isEmpty,
                      let parsed = parseOutline(out),
                      var current = self.session,
                      current.id == sessionId, current.outline == old,
                      outlineFeed(sentences: self.sentences.filter { $0.seq <= feed.upto },
                                  upto: old?.upto ?? 0, t0Ms: t0Ms) == feed
                else { return }
                if old?.text != parsed.text { self.dropPre() }
                current.outline = SessionOutline(text: parsed.text, at: Date(), upto: feed.upto)
                self.lastOutlineAttempt = nil
                self.session = current
                self.updateNowTopic(from: parsed.text)
                self.store.save(current)
            } catch {
                // 保留旧提纲和未合并字幕，由下一个周期决定是否重试。
            }
        }
    }

    // MARK: - 请求体构造与 409 补传资料

    /// 只看当前原题、最新的可信定稿。前文或课件资料里的旧指代不能触发附图。
    private func screenReference(atMs: Int64) -> (anchor: String?, latest: String?, seq: Int?)? {
        let anchor = episode.current.flatMap { $0.evidence[$0.key] }
        var latest: TranscriptSentence?
        if let index = sentences.lastIndex(where: { !$0.text.isEmpty }),
           sentenceIndexByKey.contains(where: { $0.value == index && $0.key.hasPrefix("\(captureEpoch):\(nameGeneration):") }) {
            let line = sentences[index]
            if line.fin, !line.movie, !line.suspectedMusic, !line.suspectedAside, (0...30_000).contains(atMs - line.atMs),
               let start = session?.parts.last?.startedAt,
               line.atMs >= Int64(start.timeIntervalSince1970 * 1000) {
                latest = line
            }
        }
        guard AnswerPhotoPolicy.referencesScreen(anchor) || AnswerPhotoPolicy.referencesScreen(latest?.text)
        else { return nil }
        return (anchor, latest?.text, latest?.seq)
    }

    private func photoIsCurrent(_ photo: PreparedPhoto) -> Bool {
        photo.created.duration(to: ContinuousClock().now) < .seconds(600) &&
            photo.policy.usable(in: photoScope, now: Date(), question: episode.current?.key)
    }

    private func validPhoto(for use: PhotoUse) -> PreparedPhoto? {
        guard let photo = answerPhoto, photo.id == use.id else { return nil }
        guard photoIsCurrent(photo) else {
            discardAnswerPhoto()
            return nil
        }
        return photo
    }

    private func bindAnswerPhoto(atMs: Int64, used: Set<Int>, evidence: PreValidity) -> PhotoUse? {
        guard let photo = answerPhoto else { return nil }
        guard photoIsCurrent(photo) else { discardAnswerPhoto(); return nil }
        guard let cue = screenReference(atMs: atMs) else { return nil }
        let latest = cue.seq.flatMap { used.contains($0) ? cue.latest : nil }
        guard photo.policy.bind(in: photoScope, now: Date(), question: episode.current?.key,
                                anchor: cue.anchor, latest: latest, latestSeq: cue.seq,
                                evidence: evidence) else { return nil }
        return PhotoUse(photo)
    }

    /// 只撤销带这张图的请求，不删除课程原件和既有问答，也不自动重发。
    private func discardAnswerPhoto() {
        guard let photo = answerPhoto else { return }
        answerPhoto = nil
        photo.encoding.cancel()
        if preJob?.photo?.id == photo.id { dropPre() }
        guard activePhotoUse?.id == photo.id else { return }
        activePhotoUse = nil
        calledPreviewAt = nil
        pendingAnswerAt = nil
        roundPreview = nil
        if isAsking {
            cancelActiveAsk()
            chain = []
            activeSheet = ActiveSheet(kind: .answer, status: "拍屏已失效，可重新提问", isError: true)
        }
    }

    private func makeAnswerBody(more: Int, pre: Bool) -> AskBody {
        let atMs = nowMs()
        let (body, used) = answerRequest(more: more, pre: pre, atMs: atMs)
        activePhotoUse = nil
        if askKind == .rollcall || answerPhoto != nil {
            let evidence = evidenceSnapshot(used, key: "", text: "")
            activePhotoUse = bindAnswerPhoto(atMs: atMs, used: used, evidence: evidence)
            if askKind == .rollcall {
                calledQuestion = episode.current?.text
                callEvidence = evidence
            }
        }
        return body
    }

    private func evidenceSnapshot(_ used: Set<Int>, key: String, text: String) -> PreValidity {
        var evidence = episode.current?.evidence ?? [:]
        for (id, index) in sentenceIndexByKey where sentences.indices.contains(index) {
            let s = sentences[index]
            if used.contains(s.seq) && !s.suspectedAside { evidence[id] = s.text }
        }
        return PreValidity(key: key, text: text, evidence: evidence)
    }

    private func answerRequest(more: Int, pre: Bool, atMs: Int64) -> (body: AskBody, evidence: Set<Int>) {
        if episode.expire(atMs: atMs) { dropPre() }
        let question = episode.current
        let subject = session?.title ?? settings.subject
        let tx = answerWindow(sentences: sentences, nowMs: atMs, outlineUpto: session?.outline?.upto,
                              anchor: question?.text, anchorAtMs: question?.atMs,
                              more: more, focusEnabled: textFocusEnabled)
        let hashOK = health.notesHash && !notesSync.activeHash.isEmpty && notesSync.activeCourse == subject
        let fallbackNotes = (!hashOK && health.notes)
            ? notesSync.fallbackPickedNotes(for: subject, query: ContextHints.notesQuery(front: tx.front, tail: tx.tail, focus: tx.focus))
            : ""
        let ol = health.outline ? session?.outline?.text : nil
        let body = AskBody.answer(
            subject: subject,
            front: tx.front,
            tail: tx.tail,
            notesHash: hashOK ? notesSync.activeHash : nil,
            notes: hashOK ? nil : fallbackNotes,
            recent: formattedRecentRecap(),
            outline: ol,
            pre: pre,
            focus: tx.focus
        )
        return (body, tx.evidenceSeqs)
    }

    private func makeFollowupBody() -> AskBody {
        let subject = session?.title ?? settings.subject
        let tx = askTranscript(sentences: sentences, nowMs: nowMs(), tailSec: ClassroomConstants.followSec,
                               frontSec: 0, focusEnabled: textFocusEnabled)
        let tail = tx.tail
        let hashOK = health.notesHash && !notesSync.activeHash.isEmpty && notesSync.activeCourse == subject
        let query = ContextHints.notesQuery(front: "", tail: tail, focus: tx.focus) + " " + chain.map(\.q).joined(separator: " ")
        let fallbackNotes = (!hashOK && health.notes)
            ? notesSync.fallbackPickedNotes(for: subject, query: query)
            : ""
        let ol = health.outline ? session?.outline?.text : nil
        return AskBody.followup(
            subject: subject,
            tail: tail,
            prev: chain,
            notesHash: hashOK ? notesSync.activeHash : nil,
            notes: hashOK ? nil : fallbackNotes,
            recent: formattedRecentRecap(),
            outline: ol,
            focus: tx.focus
        )
    }

    private func formattedRecentRecap() -> String? {
        guard let r = recentRecap, Date().timeIntervalSince(r.at) <= ClassroomConstants.recentSec else { return nil }
        let mins = max(1, Int((Date().timeIntervalSince(r.at) / 60).rounded()))
        return "（\(mins) 分钟前）\(r.text)"
    }

    /// 409 need_notes 补传一次 /notes 后重发；第二次仍 409 则不带资料直接问。
    private func streamAskWithNotesRetry(
        body: AskBody,
        photo: PhotoUse? = nil,
        onEvent: @escaping @MainActor (AskStreamEvent) throws -> Void
    ) async throws {
        let baseURL = settings.url
        let pass = settings.pass

        var prepared = body
        if let photo {
            try Task.checkCancellation()
            guard body.kind == "answer", let candidate = validPhoto(for: photo) else { throw CancellationError() }
            let encoded = await candidate.encoding.value
            try Task.checkCancellation()
            guard validPhoto(for: photo) != nil else { throw CancellationError() }
            prepared = body.attachingJPEG(encoded)
        }

        func runOnce(_ b: AskBody) async throws {
            try Task.checkCancellation()
            if let photo {
                guard let current = validPhoto(for: photo) else { throw CancellationError() }
                photo.sentPath = b.img == nil ? nil : current.path
            }
            var streamErr: Error?
            try await askClient.streamAsk(baseURL: baseURL, pass: pass, body: b) { ev in
                let failed = await MainActor.run { () -> Bool in
                    if streamErr != nil { return true }
                    if let photo, self.validPhoto(for: photo) == nil {
                        streamErr = CancellationError()
                        return true
                    }
                    do {
                        try onEvent(ev)
                        return false
                    } catch {
                        streamErr = error
                        return true
                    }
                }
                _ = failed
            }
            try Task.checkCancellation()
            if let photo, validPhoto(for: photo) == nil { throw CancellationError() }
            if let streamErr { throw streamErr }
        }

        do {
            try await runOnce(prepared)
        } catch let err as AskHTTPError where err.status == 409 && body.notesHash != nil {
            try Task.checkCancellation()
            if let photo, validPhoto(for: photo) == nil { throw CancellationError() }
            guard body.subject == notesSync.activeCourse, body.notesHash == notesSync.activeHash else {
                throw CancellationError()
            }
            _ = try? await notesSync.uploadActive(baseURL: baseURL, pass: pass)
            try Task.checkCancellation()
            syncNotesPublished()
            do {
                try await runOnce(prepared)
            } catch let err2 as AskHTTPError where err2.status == 409 {
                var stripped = prepared
                stripped.notesHash = nil
                stripped.notes = nil
                try await runOnce(stripped)
            }
        }
    }

    // MARK: - 标记写入（t 相对触发时所在段 startedAt）

    private func recordMark(
        at t0: Date,
        kind: String,
        more: Int,
        answer: ParsedAnswer?,
        error: String,
        pre: Bool,
        name: String? = nil,
        line: String? = nil
    ) {
        guard var s = session else { return }
        let position = s.markPosition(at: t0)
        let image = kind == "answer" ? activePhotoUse?.sentPath : nil
        let mark = Mark(
            at: t0,
            part: position?.part ?? -1,
            t: position?.t ?? 0,
            mode: "live",
            kind: kind,
            more: more,
            question: answer?.question ?? "",
            answer: answer?.answer ?? "",
            basis: answer?.basis ?? "",
            error: error,
            keywords: answer?.keywords ?? [],
            pre: pre,
            img: image != nil,
            name: name,
            line: line,
            imageFile: image
        )
        s.marks.append(mark)
        session = s
        store.save(s)
    }

    // MARK: - Fatal 与定时器、日志

    private func handleFatal(reason: String) {
        guard !fatalHandled else { return }
        fatalHandled = true
        syncCountersFromAudio()
        errorText = reason
        finalizePause(statusLabel: "已停止：\(reason)", logEvent: "fatal", toast: nil, haptic: false)
        wsState = "fatal"
        TestNotifier.notifyNow(
            idPrefix: "fatal",
            title: "声记·课堂 · 已停止",
            body: reason,
            userInfo: [:]
        )
    }

    private func resetRuntimeState() {
        framerLock.lock()
        sentFramesCounter = 0
        framerLock.unlock()

        pinyinMatcher = PinyinMatcher(raw: settings.namesRaw)
        finalizedKeys.removeAll()
        sentences = []
        sentenceIndexByKey = [:]
        nextSeq = 0
        episode = EpisodeTracker()
        calledPreviewAt = nil
        roundPreview = nil
        fatalHandled = false
        isMovieMode = false
        movieHintVisible = false
        currentTopic = ""
        nowTopic = nil
        chain = []
        recentRecap = nil
        pendingAnswerAt = nil
        preCount = 0
        lastPreAt = .distantPast
        lastOutlineAttempt = nil
        dropPre()
        cancelGate()

        elapsedSeconds = 0
        framesSent = 0
        captions = []
        finalizedCount = 0
        finalizedChars = 0
        nameHits = 0
        logLineCount = 0
        secondsSinceOutline = 0
        linkState = .stopped
        audioRunning = false
    }

    private func startTimers() {
        stopTimers()

        let tick = DispatchSource.makeTimerSource(queue: .main)
        tick.schedule(deadline: .now() + 1, repeating: 1)
        tick.setEventHandler { [weak self] in
            guard let self, self.isRunning, !self.isPaused else { return }
            if self.episode.expire(atMs: self.nowMs()) { self.dropPre() }
            if let photo = self.answerPhoto, !self.photoIsCurrent(photo) { self.discardAnswerPhoto() }
            if let since = self.calledPreviewAt, Date().timeIntervalSince(since) >= 60 {
                self.calledPreviewAt = nil
                self.refreshRoundPreview()
            }
            if self.preJob != nil { _ = self.isPreUsable() }
            if let s = self.session {
                self.elapsedSeconds = sessionElapsedSeconds(s, now: Date())
            }
            self.syncCountersFromAudio()
            self.batteryReadingText = Self.formatBattery(UIDevice.current.batteryLevel)
            self.secondsSinceOutline += 1
            if self.secondsSinceOutline >= Int(ClassroomConstants.outlineIntervalSec) {
                self.secondsSinceOutline = 0
                self.runOutlineIfNeeded()
            }
        }
        tick.resume()
        tickTimer = tick

        let logTimer = DispatchSource.makeTimerSource(queue: .main)
        logTimer.schedule(deadline: .now() + 60, repeating: 60)
        logTimer.setEventHandler { [weak self] in
            guard let self, self.isRunning, !self.isPaused else { return }
            self.syncCountersFromAudio()
            self.appendLog(event: nil)
        }
        logTimer.resume()
        minuteLogTimer = logTimer
    }

    private func stopTimers() {
        discardAnswerPhoto()
        clearNameDeadline()
        resetRound()
        tickTimer?.cancel()
        tickTimer = nil
        minuteLogTimer?.cancel()
        minuteLogTimer = nil
    }

    private func makeSlowStatusTask(token: Int, prefix: String) -> Task<Void, Never> {
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(ClassroomConstants.slowSec * 1_000_000_000))
            guard !Task.isCancelled, let self, self.isCurrent(token), self.activeSheet?.isStreaming == true else { return }
            self.activeSheet?.status = "\(prefix) · 网络慢"
        }
    }

    func showToast(_ msg: String) {
        toastMessage = msg
        toastClearTask?.cancel()
        toastClearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            self?.toastMessage = ""
        }
    }

    private func nowMs() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1000).rounded())
    }

    private func syncCountersFromAudio() {
        framerLock.lock()
        let count = sentFramesCounter
        framerLock.unlock()
        framesSent = count
    }

    private func appendLog(event: String?) {
        guard let url = currentLogURL else { return }
        syncCountersFromAudio()

        let batteryLevel = UIDevice.current.batteryLevel
        batteryReadingText = Self.formatBattery(batteryLevel)

        let row = MinuteLog(
            at: Date(),
            battery: batteryLevel,
            batteryState: Self.batteryStateString(UIDevice.current.batteryState),
            thermal: Self.thermalStateString(ProcessInfo.processInfo.thermalState),
            appState: Self.appStateString(UIApplication.shared.applicationState),
            net: netState,
            ws: wsState,
            framesSent: framesSent,
            captions: finalizedCount,
            captionChars: finalizedChars,
            nameHits: nameHits,
            event: event
        )
        if (try? SessionLogStore.append(row, to: url)) != nil {
            logLineCount += 1
        }
    }

    private static func formatBattery(_ level: Float) -> String {
        guard level >= 0 else { return "不可读" }
        return "\(Int((level * 100).rounded()))%"
    }

    private static func batteryStateString(_ state: UIDevice.BatteryState) -> String {
        switch state {
        case .unplugged: return "unplugged"
        case .charging: return "charging"
        case .full: return "full"
        case .unknown: return "unknown"
        @unknown default: return "unknown"
        }
    }

    private static func thermalStateString(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    private static func appStateString(_ state: UIApplication.State) -> String {
        switch state {
        case .active: return "active"
        case .inactive: return "inactive"
        case .background: return "background"
        @unknown default: return "unknown"
        }
    }
}
