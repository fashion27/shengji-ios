import Combine
import Foundation
import Photos
import Security
import SJCore
import UIKit

@MainActor
final class ClassClock: ObservableObject {
    @Published var elapsedSeconds = 0
    @Published var framesSent = 0
    @Published var batteryReadingText = "—"
}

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
        /// 这份答案的提问意图，重试时原样继承（每次重试只换请求代号）：
        /// 只是打开预览的不深想；点名确认的称呼要记进成功记录
        var allowDeep: Bool = true
        var callName: String?
        var answer: ParsedAnswer = ParsedAnswer()
        var recap: ParsedRecap = ParsedRecap()
        var moreCount: Int = 0
        /// 旧课答案所属的课程；笔记出处要按它找，不能按当前课程
        var course: String? = nil
        /// 看答案时到点下课：答案页留着，只读，并注明录音已保存
        var classEnded: Bool = false
        /// 到点下课但本机没存上：不能写“已保存”
        var classSaveFailed: Bool = false
        /// 课次已存上但录音不完整：不能写“已保存”
        var classAudioIncomplete: Bool = false
        /// 下课时答案还没生成完：保留已收到的文字，页面上标明只到这里
        var unfinished: Bool = false
        /// 生成中途被撤（照片失效、题目变更）：unfinished 同时为 true，页面写“中断，未完成”，给按原字幕重试
        var interrupted: Bool = false
        /// 这份答案的请求明确成功过（收到结束事件、有回答）。补跑深想只认这个
        var complete: Bool = false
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
        /// 备答实际发出的请求：被点名用上后，深想用同一份字幕
        var body: AskBody?
        /// 备答用到的字幕（身份 → 正文）：用上后核对这些句子有没有被改了数值
        var usedTexts: [String: String] = [:]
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
    @Published private(set) var scheduleSlots: [ScheduleSlot] = []
    @Published private(set) var scheduleEffectiveFrom: Date?
    @Published private(set) var deskHasNewSchedule = false
    /// 正在等待权限或探测中转，防止连点开出两节
    private var isStarting = false
    /// 供 ClassUI 在开录成功、下课保存成功时更新 homePick / homeHold
    var onClassStarted: (() -> Void)?
    var onClassEnded: ((String?, Date) -> Void)?
    @Published var noteSummaries: [NotesSync.NoteSummary] = []
    @Published var prewarmState: NotesSync.PrewarmState = .idle
    @Published var health = RelayHealthInfo()
    /// health 是从哪个中转查到的。上课前探测失败时，只有同一个中转的旧结果才能沿用
    private var healthURL: String?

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
    /// 下课保存失败的课次（内存暂存，供重试保存）。按课次分开留：上一节没存上、新一节照常开课，
    /// 新一节存成功或失败都不能冲掉上一节
    @Published private(set) var unsavedSessions: [ClassSession] = []
    /// 每节没存上的课次各自的失败类型
    private var saveFailures: [String: SaveFailure] = [:]
    /// 记录本轮有录音段写入失败的课次 id，用于录音完整性检查
    private var audioWriteFailedSessions: Set<String> = []
    /// 最近一节没存上的课次的失败类型（仅首页横幅用）；全部存上后为 nil
    @Published private(set) var saveFailure: SaveFailure?
    /// 这一次下课没存上的课次 id（只表示本次下课失败，与首页挂着的旧课分开）
    @Published private(set) var endFailureID: String?
    /// 这一次下课没存上的失败类型
    var endFailure: SaveFailure? {
        endFailureID.flatMap { saveFailures[$0] }
    }
    /// 这一次下课没存上的课次（内存暂存）
    var endFailureSession: ClassSession? {
        guard let id = endFailureID else { return nil }
        return unsavedSessions.first { $0.id == id }
    }

    let clock = ClassClock()
    @Published private(set) var historyVersion = 0

    var elapsedSeconds: Int {
        get { clock.elapsedSeconds }
        set { clock.elapsedSeconds = newValue }
    }
    var framesSent: Int {
        get { clock.framesSent }
        set { clock.framesSent = newValue }
    }
    @Published var captions: [CaptionLine] = []
    @Published var currentTopic = ""
    @Published var nowTopic: NowTopic?
    @Published var finalizedCount = 0
    @Published var finalizedChars = 0
    @Published var nameHits = 0
    /// 空键点名等新题超时作废的次数：界面据此撤掉点名提醒
    @Published private(set) var expiredCalls = 0
    /// 最近作废的那次点名是第几次点名（nameHits 当时的值）：界面只确认到这一次，不顺手确认后来的点名（五审 M09）
    private(set) var expiredCallHit = 0
    /// 待切换点名是第几次点名
    private var callWhileOpenHit = 0
    @Published var netState = "unknown"
    @Published var wsState = "idle"
    @Published var linkState: LiveClient.LinkState = .stopped
    @Published var audioRunning = false
    /// 系统音频打断进行中（等待系统结束打断并恢复采集）
    @Published var audioInterrupted = false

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
        var sheet = sheet
        // 冻结请求已被淘汰的旧答：按只读打开，不按当下的题重建题目记录，也不能重试成新提问（B07）
        if sheet.kind == .answer, !sheet.isHistory, answerBodyByAt[sheet.at] == nil {
            sheet.isHistory = true
            sheet.course = session?.title
        }
        activeSheet = sheet
        let a = sheet.answer
        chain = sheet.isError || a.answer.isEmpty ? [] : [QAItem(q: a.question, a: a.answer)]
    }
    /// 界面上还没看的点名答案（被别的页顶掉也留着）：它的冻结请求和题目记录不淘汰（B07）
    var unseenAnswerAt: Date?
    private var stashedPreviewAt: Date?
    @Published var activeSheet: ActiveSheet? {
        didSet {
            if calledPreviewAt != nil { refreshRoundPreview() }
            // 深想只在快答明确成功后由 finishAskSuccess 启动，不按答案页变化推断
            if let sheet = activeSheet { noteSheetQuestion(sheet) }
        }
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
    var batteryReadingText: String {
        get { clock.batteryReadingText }
        set { clock.batteryReadingText = newValue }
    }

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
    /// 本次启动的身份：字幕键带上它，重启后 captureEpoch 从头计也不会和存下的积压撞键
    private let runId = String(UUID().uuidString.prefix(8))

    /// 字幕身份的唯一写法：启动、收音段、连接、字幕编号。写入和判断归属都走这里，免得两边格式不一致
    private func captionKey(gen: Int, sentenceId: Int) -> String {
        "\(captionPrefix(gen: gen))\(sentenceId)"
    }

    /// 本次启动、当前收音段、某条连接的字幕键前缀
    private func captionPrefix(gen: Int) -> String {
        "\(runId):\(captureEpoch):\(gen):"
    }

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
    /// 这次提问成功后要不要接着深想：点名和手动「帮我答」要；只是打开提前备答预览、追问、回顾不要
    private var askDeep = false
    private var askTiming: AskTiming?
    private(set) var pendingAnswerAt: Date?
    private var chain: [QAItem] = []
    private var recentRecap: (text: String, at: Date)?
    private var outlineTask: Task<Void, Never>?
    private var notesTask: Task<Void, Never>?
    private var lastOutlineAttempt: (feed: OutlineBatch, retried: Bool)?
    /// 还没确认并进提纲的定稿（按字幕身份记账，保留正文；不随字幕缓冲裁剪丢失）
    private var outlinePending: [String: OutlineLine] = [:]
    /// 已确认并进提纲的字幕身份：之后的迟到修订不再重并
    private var outlineMerged: Set<String> = []
    /// 已整理进提纲的句子当时的正文（发现后来改口、撤回时作对照）
    private var outlineMergedText: [String: (atMs: Int64, text: String)] = [:]
    /// 已并进提纲后老师又改口或撤回的句子：下次本来就要发的提纲请求顺带更正，不为它单独多发
    private var outlineFixes: [String: OutlineFix] = [:]
    private var outlineLatestMergedAtMs: Int64?
    /// 超长句分片的进度：key → 原句正文和已经并进提纲的 Unicode 标量数。
    /// 退回中间稿时暂停（保留进度）；同一原句再次定稿就接着补剩下的；真的改写了就作废旧进度、整句重来
    private var outlinePartialOf: [String: (full: String, sent: Int)] = [:]
    /// 待整理流水的序号（连续递增，和提纲快照的 journalSeq 对得上）
    private var outlineJournalSeq = 0
    /// 恢复时流水缺号、有坏记录：缺的那部分已无法重建，这节课的提纲一直标“部分未整理”（四审 F12）
    private var outlineGapped = false
    private var lastMovieHintAt: Date = .distantPast
    private var manualSubjectEditedAt: Date = .distantPast

    private var tickTimer: DispatchSourceTimer?
    private var minuteLogTimer: DispatchSourceTimer?
    private var secondsSinceOutline: Int = 0
    private var toastClearTask: Task<Void, Never>?
    private var studyStateCancellable: AnyCancellable?

    // 上课页能往上翻看整节课。只是界面行数，问答仍按时间窗取字幕。
    private static let maxVisibleCaptions = 300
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

    /// 能不能拍照：上课中，或录音暂停、意外中断时（照片照样存进本节，只是不用于问答）
    var canTakePhoto: Bool {
        guard let s = session, !s.ended else { return false }
        return canAskNow || isPaused
    }

    /// 最近一次识别出字的时刻。声波图标只在有人说话时动，省电
    private(set) var lastVoiceAt: Date?
    var hearsVoice: Bool {
        guard isRunning, !isPaused, let lastVoiceAt else { return false }
        return Date().timeIntervalSince(lastVoiceAt) < 4
    }

    /// 最后一句有字的字幕是几点识别的。字幕断开时答案页据此注明「仅参考几点前的内容」
    var lastCaptionAt: Date? {
        sentences.last(where: { !$0.text.isEmpty }).map { Date(timeIntervalSince1970: TimeInterval($0.atMs) / 1000) }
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
    var scheduleSlotCount: Int { scheduleSync.deskSlotCount }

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
        // 尽早开始监视设备网络，下课时才有可靠的断网判断（五审 S04）
        _ = NetReach.shared
        UIDevice.current.isBatteryMonitoringEnabled = true
        let (loaded, status) = RelaySettings.load()
        self.settings = loaded
        self.pinyinMatcher = PinyinMatcher(raw: loaded.namesRaw)
        if status != errSecSuccess && status != errSecItemNotFound {
            self.settingsSaveMessage = "读取钥匙串失败 \(status)：\(KeychainProbe.message(status))"
        }
        self.batteryReadingText = Self.formatBattery(UIDevice.current.batteryLevel)
        // 待整理流水写失败：记日志，马上把完整的待整理写进课程记录当快照（以后从快照重放，不靠缺了的流水）
        store.onOutlineJournalError = { [weak self] sessionId, seq, why in
            guard let self else { return }
            self.appendLog(event: "outline_journal_failed(seq=\(seq.map(String.init) ?? "-"),\(why))")
            // 只给写失败的那节课补快照：换了课就不拿新课的待整理去写（B04）
            guard let s = self.session, s.id == sessionId else { return }
            self.snapshotOutlineLedger(sessionId: s.id, base: s)
        }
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
            if !unfinished.title.isEmpty && !isTempLessonTitle(unfinished.title) {
                self.settings.subject = unfinished.title
            }
            self.restoreTranscriptTail(for: unfinished)
        }

        syncNotesPublished()
        refreshCourseSuggestions(forceFill: false)
        studyStateCancellable = study.stateWillChange.sink { [weak self] in
            self?.objectWillChange.send()
        }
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
        guard canTakePhoto, let lesson = session?.id else { return nil }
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
            self.healthURL = url
            photoHealthURL = h.ok && h.img ? photoEndpoint : nil

            var parts: [String] = []
            var failures: [String] = []

            if h.schedule {
                do {
                    _ = try await scheduleSync.refresh(baseURL: url, pass: pass)
                    parts.append("课表 \(scheduleSync.deskSlotCount) 节")
                } catch {
                    parts.append("课表 \(scheduleSync.deskSlotCount) 节（未更新）")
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
            self.healthURL = nil
            syncStatusText = error.localizedDescription
            if showCompletionToast {
                showToast(error.localizedDescription)
            }
        }
    }

    func refreshCourseSuggestions(forceFill: Bool) {
        scheduleSlots = scheduleSync.slots
        scheduleEffectiveFrom = scheduleSync.effectiveFrom
        deskHasNewSchedule = scheduleSync.deskHasNew
        CourseArtStore.shared.prepare(schedule: scheduleSync.courseNames)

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

    @discardableResult
    func importSchedule(_ courses: [IcsCourse]) -> Bool {
        let merged = courses.flatMap(\.slots)
        do {
            try scheduleSync.importPhone(merged, now: Date())
            refreshCourseSuggestions(forceFill: true)
            return true
        } catch {
            showToast("没存上，请检查本机空间")
            return false
        }
    }

    func useDeskSchedule() {
        do {
            try scheduleSync.useDesk()
            refreshCourseSuggestions(forceFill: true)
        } catch {
            showToast("没换成，请检查本机空间")
        }
    }

    func dismissDeskSchedule() {
        scheduleSync.dismissDeskNew()
        deskHasNewSchedule = scheduleSync.deskHasNew
    }

    @discardableResult
    func renameLesson(_ s: ClassSession, to raw: String) -> Bool {
        guard s.ended else { return false }
        guard var latest = store.loadAll().first(where: { $0.id == s.id }), latest.ended else {
            showToast("没改成，请检查本机空间")
            return false
        }
        latest.displayName = cleanDisplayName(raw)
        guard store.save(latest) else {
            showToast("没改成，请检查本机空间")
            return false
        }
        reloadHistory()
        return true
    }

    @discardableResult
    func fileLesson(_ s: ClassSession, to course: String?) -> Bool {
        guard s.ended else { return false }
        guard var latest = store.loadAll().first(where: { $0.id == s.id }), latest.ended else {
            return false
        }
        let currentTitle = latest.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard currentTitle.isEmpty || isTempLessonTitle(currentTitle) else {
            return false
        }
        guard !study.hasAnyUploadRecord(latest.id) else {
            return false
        }
        if let course {
            let cleaned = course.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty, !isTempLessonTitle(cleaned) else { return false }
            latest.title = cleaned
            latest.keepUnfiled = nil
        } else {
            latest.keepUnfiled = true
        }
        guard store.save(latest) else {
            return false
        }
        reloadHistory()
        return true
    }

    func reloadHistory() {
        historySessions = store.loadAll().filter { $0.ended }
        historyVersion += 1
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
        guard let capture, let s = session, !s.ended, canTakePhoto,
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
        guard session?.id == sid, captureEpoch == capture.epoch, canTakePhoto else { return }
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

    func startClass(_ target: RecordTarget? = nil) async {
        guard !isRunning else { return }
        if session != nil && isPaused {
            await resumeClass()
            return
        }
        guard !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        // 在第一个 await 之前锁住课名与计划起止时间，避免等待期间被课表刷新改写
        let lockedTitle = (target?.title ?? settings.subject).trimmingCharacters(in: .whitespacesAndNewlines)
        let lockedPlannedStart = target?.plannedStart
        let lockedPlannedEnd = target?.plannedEnd
        let hasExplicitTarget = (target != nil)
        endFailureID = nil
        if !unsavedSessions.isEmpty {
            retrySave()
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
            self.healthURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
            photoHealthURL = h.ok && h.img ? photoEndpoint : nil
        } else if healthURL != url.trimmingCharacters(in: .whitespacesAndNewlines) {
            // 换了中转又没探测到：不能沿用旧中转的能力（如深想），按默认能力上课
            self.health = RelayHealthInfo()
            self.healthURL = nil
        }

        UIDevice.current.isBatteryMonitoringEnabled = true
        resetRuntimeState()

        let now = Date()
        let subject = lockedTitle
        let newSession = ClassSession(
            id: ClassSession.makeSessionId(now: now),
            title: subject,
            startedAt: now,
            plannedStart: lockedPlannedStart,
            plannedEnd: lockedPlannedEnd,
            noPlannedEnd: lockedPlannedEnd == nil
        )
        self.session = newSession
        deepByAt = [:]
        deepTokenByAt = [:]
        deepTasks.values.forEach { $0.cancel() }
        deepTasks = [:]
        deepBodyByAt = [:]
        answerBodyByAt = [:]
        sheetQuestions = [:]
        invalidatedAnswers = []
        answerEvidenceByAt = [:]
        callNameByAt = [:]
        answerPhotoByAt = [:]
        retitleByAt = [:]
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

        if hasExplicitTarget && !subject.isEmpty && !isTempLessonTitle(subject) {
            settings.subject = subject
            markSubjectEditedManually()
        }
        onClassStarted?()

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
        audioInterrupted = false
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

    /// keepOutlineFetch：下课时正在生成的提纲请求不取消，交给课末补记接着用，免得同样内容再付一次费
    private func cancelBackgroundRequests(keepOutlineFetch: Bool = false) {
        notesTask?.cancel()
        notesTask = nil
        outlineTask?.cancel()
        outlineTask = nil
        if !keepOutlineFetch { outlineFlight?.fetch.cancel() }
        outlineFlight = nil
    }

    /// 暂停（裁决方案 B）：作废 gate 和备答 → 关 LiveClient → 关当前 m4a 段写 moov → 停引擎 → 记 pauses[] → 落盘。
    func pauseClass() {
        guard isRunning, !isPaused, session != nil else { return }
        finalizePause(statusLabel: "课间暂停", logEvent: "暂停", toast: "已暂停，课间不计费", haptic: true)
    }

    /// 音频恢复两次失败或切段新建录音文件失败后自动进暂停态（与手动暂停走同一收尾，不震动）。
    private func enterPausedAfterFailure(reason: String, toast: String? = nil) {
        guard session != nil else { return }
        finalizePause(statusLabel: reason, logEvent: "收音中断转暂停", toast: toast, haptic: false)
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
        audioInterrupted = false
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
            audioInterrupted = false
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
        // 正在看答案时到点下课：答案页不突然关掉，改成只读。还在生成的保留已收到的文字并标明没生成完；
        // 回看中的旧答案照常。要在撤照片、取消请求之前先冻结：拍屏答题被作废会把答案换成错误页
        var keptSheet: ActiveSheet?
        var keptLive = false
        if modal == .answer, var sheet = activeSheet {
            let hasText = sheet.kind == .recap
                ? !(sheet.recap.now.isEmpty && sheet.recap.points.isEmpty)
                : !sheet.answer.answer.isEmpty
            if sheet.isHistory {
                keptSheet = sheet
            } else if !sheet.isStreaming || hasText {
                keptLive = true
                if sheet.isStreaming {
                    sheet.isStreaming = false
                    sheet.unfinished = true
                    sheet.status = "已下课，答案没生成完"
                }
                sheet.isHistory = true
                sheet.course = session?.title
                keptSheet = sheet
            }
        }
        setAnswerPhotoEnabled(false)
        cancelGate()
        let flight = outlineFlight
        cancelBackgroundRequests(keepOutlineFetch: true)
        // 课末补记：最后不到一个提纲周期的字幕还没进提纲，下课后补一次（只改本机记录）。
        // 正在生成的那次提纲接着用，不取消重发
        let finalOutline = finalOutlineJob(flight: flight)
        if finalOutline?.flight == nil { flight?.fetch.cancel() }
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
        audioInterrupted = false

        let now = Date()
        closeCurrentAudioPart(at: now)

        var savedSession: ClassSession?
        var savedAudioIntact = true
        if var s = session {
            if let lastIdx = s.pauses.indices.last, s.pauses[lastIdx].until == nil {
                s.pauses[lastIdx].until = now
            }
            s.ended = true
            if let finalOutline {
                // 不补记（离线、没东西可补）就按“补完”的规则标记；要补记的先标“部分未整理”，每批成功再更新
                s.outline = Self.finalOutlineSnapshot(outline: finalOutline.old, pending: finalOutline.pending,
                                                      done: !finalOutline.canFetch, gapped: finalOutline.gapped,
                                                      fixes: finalOutline.fixes)
            }
            if store.save(s) {
                savedSession = s
                savedAudioIntact = audioIntact(for: s)
                audioWriteFailedSessions.remove(s.id)
                endFailureID = nil
                forgetUnsaved(s.id)
            } else {
                unsavedSessions.removeAll { $0.id == s.id }
                unsavedSessions.append(s)
                saveFailures[s.id] = classifySaveFailure(for: s)
                saveFailure = saveFailures[s.id]
                endFailureID = s.id
            }
        }
        // 存上且录音完整才写“已保存”
        if keptLive {
            keptSheet?.classEnded = savedSession != nil && savedAudioIntact
            keptSheet?.classAudioIncomplete = savedSession != nil && !savedAudioIntact
            keptSheet?.classSaveFailed = savedSession == nil
        }

        syncCountersFromAudio()
        appendLog(event: "下课")

        let endedBookID: String? = session.flatMap { s in
            let books = homeBooks(today: todayOccurrences, recording: s)
            return recordingBookID(books, recording: s, today: todayOccurrences)
        }

        session = nil
        isRunning = false
        isPaused = false
        isMovieMode = false
        lastOutlineAttempt = nil
        outlinePending = [:]
        outlineMerged = []
        outlineMergedText = [:]
        outlineFixes = [:]
        outlineLatestMergedAtMs = nil
        outlinePartialOf = [:]
        outlineJournalSeq = 0
        outlineGapped = false
        callWhileOpen = nil
        retitleByAt = [:]
        movieHintVisible = false
        pendingAnswerAt = nil
        activeSheet = keptSheet
        if keptSheet == nil { modal = nil }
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
        if let savedSession, let finalOutline, finalOutline.canFetch {
            runFinalOutline(finalOutline, onDisk: savedSession.outline)
        } else {
            finalOutline?.flight?.fetch.cancel()
        }
        guard let savedSession else {
            showToast("未能保存下课状态。请检查本机空间，暂未上传")
            return
        }
        onClassEnded?(endedBookID, now)
        if !savedAudioIntact {
            showToast("课次已保存，但录音不完整，缺的部分无法补回")
            return
        }
        let mode = study.selection(for: settings.url)
        if mode == .local {
            showToast("已存本机")
            return
        }
        let savedTitle = savedSession.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if savedTitle.isEmpty || isTempLessonTitle(savedTitle) {
            showToast("已存本机")
            return
        }
        if study.activeID != nil {
            showToast("已存本机，上一节传完后再手动上传")
        } else {
            shareWithStudy(savedSession, mode: mode)
            showToast("已存本机，上传完成前请保持前台")
        }
    }

    /// 检查一节课的录音分段是否全部存在、非空、与记录字节数一致，且未发生过写入失败。
    private func audioIntact(for s: ClassSession) -> Bool {
        guard !audioWriteFailedSessions.contains(s.id) else { return false }
        guard !s.parts.contains(where: { $0.writeFailed == true }) else { return false }
        let fm = FileManager.default
        // 空段（停顿、切段时没录到声音）记 0 字节且文件已删，属正常，不算缺
        for part in s.parts where part.bytes > 0 {
            let url = store.audioURL(sessionId: s.id, fileName: part.file)
            guard fm.fileExists(atPath: url.path),
                  let attrs = try? fm.attributesOfItem(atPath: url.path),
                  let size = attrs[.size] as? Int,
                  size > 0 else {
                return false
            }
            if part.bytes > 0 && size != part.bytes {
                return false
            }
        }
        return true
    }

    /// 判断下课保存失败时，音频分段是否全部封存成功且完整（保守：无法确认即视为 .audio）
    private func classifySaveFailure(for s: ClassSession) -> SaveFailure {
        guard s.parts.contains(where: { $0.bytes > 0 }) else { return .audio }
        return audioIntact(for: s) ? .sessionOnly : .audio
    }

    /// 这节已存上：从未存列表里去掉，失败类型跟着换成剩下最近一节的
    private func forgetUnsaved(_ id: String) {
        unsavedSessions.removeAll { $0.id == id }
        saveFailures[id] = nil
        if endFailureID == id { endFailureID = nil }
        saveFailure = unsavedSessions.last.flatMap { saveFailures[$0.id] }
    }

    /// 重试保存内存中暂存的未保存课次，逐节再存一次（不新建课次、不覆盖已有音频）
    func retrySave() {
        guard !unsavedSessions.isEmpty else { return }
        var savedCompleteCount = 0
        var incompleteTitles: [String] = []
        for s in unsavedSessions where store.save(s) {
            if audioIntact(for: s) {
                savedCompleteCount += 1
            } else {
                let cleaned = displayCourseName(s.title.trimmingCharacters(in: .whitespacesAndNewlines))
                incompleteTitles.append(cleaned.isEmpty ? "未命名课程" : cleaned)
            }
            audioWriteFailedSessions.remove(s.id)
            forgetUnsaved(s.id)
        }
        if savedCompleteCount > 0 || !incompleteTitles.isEmpty {
            reloadHistory()
            refreshCourseSuggestions(forceFill: false)
        }
        let remainingCount = unsavedSessions.count
        if !incompleteTitles.isEmpty {
            let names = incompleteTitles.map { "《\($0)》" }.joined(separator: "、")
            var parts = ["\(names)已保存，但录音不完整，缺的部分无法补回"]
            if savedCompleteCount > 0 {
                parts.append("另 \(savedCompleteCount) 节已保存")
            }
            if remainingCount > 0 {
                parts.append("还有 \(remainingCount) 节没能保存，请检查本机空间")
            }
            showToast(parts.joined(separator: "；"))
        } else if remainingCount == 0 {
            showToast("已保存")
        } else if remainingCount == 1 {
            showToast(savedCompleteCount > 0
                ? "已保存 \(savedCompleteCount) 节；还有 1 节没能保存，请检查本机空间"
                : "还是没能保存，请检查本机空间")
        } else {
            showToast(savedCompleteCount > 0
                ? "已保存 \(savedCompleteCount) 节；还有 \(remainingCount) 节没能保存，请检查本机空间"
                : "还有 \(remainingCount) 节没能保存，请检查本机空间")
        }
    }

    /// 演示模式截图用：塞一节没存上的课次
    func demoSaveFailure(_ s: ClassSession, _ failure: SaveFailure) {
        unsavedSessions = [s]
        saveFailures = [s.id: failure]
        saveFailure = failure
        endFailureID = s.id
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
        let (bytes, writeFailed, _) = archive.closePartWithStatus()
        guard var s = session else { return }
        if writeFailed {
            audioWriteFailedSessions.insert(s.id)
        }
        guard let idx = s.parts.indices.last else { return }
        if s.parts[idx].endedAt == nil {
            s.parts[idx].endedAt = now
        }
        if bytes > 0 {
            s.parts[idx].bytes = bytes
        }
        if writeFailed {
            s.parts[idx].writeFailed = true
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
            // 仅在新录音段也成功打开后，才清除打断状态，确保不会提前显示为录音中
            audioInterrupted = false
            appendLog(event: "切段(\(reason))")
        } catch {
            if var s = session {
                audioWriteFailedSessions.insert(s.id)
                if let idx = s.parts.indices.last {
                    s.parts[idx].writeFailed = true
                }
                session = s
                store.save(s)
            }
            errorText = "录音文件没能新建：\(error.localizedDescription)"
            appendLog(event: "切段失败:\(error.localizedDescription)")
            enterPausedAfterFailure(reason: "收音中断", toast: "录音文件没能新建，请检查本机空间后点继续")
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
        audio.onInterruptionChange = { [weak self] interrupted in
            Task { @MainActor in
                guard let self, self.captureEpoch == epoch, self.isRunning else { return }
                // 恢复完成时的 false 由 handleSegmentBoundary 在新录音段打开成功后清除
                if interrupted {
                    self.audioInterrupted = true
                }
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
        self.audioInterrupted = false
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
            restoreOutlinePending(unfinished, restored: [])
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
        // 待整理：存下的那份，加上最后一次提纲之后才有的字幕（按正文去重）
        restoreOutlinePending(unfinished, restored: restoredSentences)
    }

    private func restoreOutlinePending(_ unfinished: ClassSession, restored: [TranscriptSentence]) {
        outlinePending = [:]
        outlineMerged = []
        outlineMergedText = [:]
        outlineFixes = [:]
        outlineLatestMergedAtMs = nil
        outlinePartialOf = [:]
        outlineJournalSeq = 0
        outlineGapped = unfinished.outline?.partial == true
        for f in unfinished.outline?.fixes ?? [] {
            outlineFixes[f.key] = f
            outlineMergedText[f.key] = (f.atMs, f.old)
        }
        // 新格式：从提纲快照出发，按身份重放之后的流水（新增、修订、撤回、已整理、最近合并时间）
        if let ledger = store.readOutlineLedger(sessionId: unfinished.id, base: unfinished.outline) {
            outlinePending = ledger.pending
            outlineMerged = ledger.merged
            outlineLatestMergedAtMs = ledger.latestMergedAtMs
            // 新流水从读到的最大序号之后编号；快照存的是当前完整状态（缺口后完整的记录也已按身份用上）
            outlineJournalSeq = ledger.maxJournalSeq
            nextSeq = max(nextSeq, ledger.maxSeq)
            if !ledger.trusted {
                // 流水中间缺了（写失败）、有坏记录或版本不认识：最后连续可信之后的按字幕文件补（宁可重并，不漏；
                // 同样正文的不重复加），并一直标“部分未整理”
                outlineGapped = true
                let since = ledger.lastAtMs ?? 0
                // 五审 M11：不只看现在还待整理的正文。快照和流水里出现过的句子（含刚重放撤回、改写的）
                // 同样正文或同一时刻（字幕文件按秒记，前后 3 秒内）的都不补，宁可少补（整节已标“部分未整理”）
                let seen = ledger.seen + Array(outlinePending.values)
                let known = Set(seen.map { PreValidity.compact($0.text) })
                func sameMoment(_ s: TranscriptSentence) -> Bool { seen.contains { abs($0.atMs - s.atMs) <= 3000 } }
                for s in restored where s.atMs > since && !known.contains(PreValidity.compact(s.text)) && !sameMoment(s) {
                    let key = "restored:\(s.seq)"
                    outlinePending[key] = OutlineLine(key: key, seq: s.seq, atMs: s.atMs, text: s.text, movie: s.movie)
                }
                nextSeq = max(nextSeq, outlinePending.values.map(\.seq).max() ?? 0)
            }
            if !ledger.trusted || ledger.migratedLegacy {
                // 上一版无序号的流水已按原顺序重放：存一份带序号的快照完成迁移，以后从这里接着重放
                snapshotOutlineLedger(sessionId: unfinished.id, base: unfinished)
            }
            return
        }
        // 旧版本上的课（没有快照序号和流水）：存下的积压，加上最后一次提纲之后的字幕
        for line in unfinished.outline?.pending ?? [] { outlinePending[line.key] = line }
        let sinceMs = unfinished.outline.map { Int64(($0.at.timeIntervalSince1970 * 1000).rounded()) }
        for s in restored {
            let isNew = unfinished.outline == nil || s.atMs > (sinceMs ?? 0)
            if isNew {
                outlinePending["restored:\(s.seq)"] = OutlineLine(key: "restored:\(s.seq)", seq: s.seq, atMs: s.atMs,
                                                                  text: s.text, movie: s.movie)
            }
        }
        nextSeq = max(nextSeq, outlinePending.values.map(\.seq).max() ?? 0)
        // 从这里起按新格式：先存一份带序号的快照
        snapshotOutlineLedger(sessionId: unfinished.id, base: unfinished)
    }

    /// 在途提纲请求只依赖提纲正文（text、upto、at）：待整理、流水序号这些持久化元数据变了不影响它（B04）
    static func sameOutlineBody(_ a: SessionOutline?, _ b: SessionOutline?) -> Bool {
        let zero = Date(timeIntervalSince1970: 0)
        return (a?.text ?? "") == (b?.text ?? "") && (a?.upto ?? 0) == (b?.upto ?? 0) && (a?.at ?? zero) == (b?.at ?? zero)
    }

    /// 把当前待整理写成提纲快照（带流水序号和最近合并时间），以后从这里重放。恢复后、流水出错后用
    private func snapshotOutlineLedger(sessionId: String, base: ClassSession) {
        var s = base
        var o = s.outline ?? SessionOutline(text: "", at: Date(timeIntervalSince1970: 0), upto: 0)
        o.pending = outlinePending.values.sorted { ($0.atMs, $0.seq) < ($1.atMs, $1.seq) }
        o.journalSeq = outlineJournalSeq
        o.latestMergedAtMs = outlineLatestMergedAtMs
        o.fixes = outlineFixList
        if outlineGapped { o.partial = true }
        s.outline = o
        if store.save(s) {
            if session?.id == sessionId { session = s }
        } else {
            appendLog(event: "outline_snapshot_failed(seq=\(outlineJournalSeq))")
        }
    }

    private func journalOutline(_ entries: [OutlineJournalEntry]) {
        guard let id = session?.id, !entries.isEmpty else { return }
        let numbered = entries.map { e -> OutlineJournalEntry in
            var e = e
            outlineJournalSeq += 1
            e.seq = outlineJournalSeq
            return e
        }
        store.appendOutlineJournal(sessionId: id, entries: numbered)
    }

    /// 定稿进待整理；修订更新正文（时间按第一次定稿）；撤回、退回中间稿就拿掉（发出过的旧正文不再算数，等新定稿再记）。
    /// 已并进提纲的迟到修订不再重并。超长句分片的：同一原句再次定稿接着补剩下的，改写了整句重来。每次变化都记流水
    private func noteOutlinePending(key: String) {
        guard let index = sentenceIndexByKey[key], sentences.indices.contains(index) else { return }
        let s = sentences[index]
        if outlineMerged.contains(key) {
            noteOutlineFix(key: key, sentence: s)
            return
        }
        let text = s.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let before = outlinePending[key]
        if text.isEmpty || !s.fin {
            // 分片进度保留（暂停），同一原句再定稿时接着补
            guard before != nil else { return }
            outlinePending[key] = nil
            journalOutline([.del(key)])
            return
        }
        if let progress = outlinePartialOf[key], progress.full != text { outlinePartialOf[key] = nil }
        let body = outlineRemaining(key: key, text: text)
        if body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
        let line = OutlineLine(key: key, seq: s.seq, atMs: before?.atMs ?? s.atMs, text: body, movie: s.movie)
        guard line != before else { return }
        outlinePending[key] = line
        journalOutline([.put(line)])
    }

    /// 已并进提纲的句子后来定稿改了说法或撤回：记成待更正（改回原样就撤掉）。中间稿不算。
    /// 只认本次运行里记下原文的句子；课上不标“待核对”，下课还没更正上才在提纲页总体提示
    private func noteOutlineFix(key: String, sentence s: TranscriptSentence) {
        let text = s.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.fin || text.isEmpty, let base = outlineMergedText[key] else { return }
        let old = outlineFixes[key]?.old ?? base.text
        if PreValidity.compact(text) == PreValidity.compact(old) {
            outlineFixes[key] = nil
        } else if outlineFixes[key]?.new != text {
            // 重复收到同样的定稿不重建（保留“已发送，未确认”）
            outlineFixes[key] = OutlineFix(key: key, atMs: base.atMs, old: old, new: text)
        }
    }

    /// 这次提纲请求要顺带的更正（按时间逐条装入放得下的完整更正，合计不超过约 1500 字，给正文留出空间；
    /// 单条就放不下的不发，留到下课在提纲页提示）。实时和课末共用（五审 M14）
    private func outlineFixesToSend() -> [OutlineFix] {
        let t0Ms = session.map { Int64(($0.startedAt.timeIntervalSince1970 * 1000).rounded()) } ?? 0
        return Self.pickOutlineFixes(Array(outlineFixes.values), t0Ms: t0Ms)
    }

    static let outlineFixRoom = 1500

    static func pickOutlineFixes(_ fixes: [OutlineFix], room: Int = outlineFixRoom, t0Ms: Int64 = 0) -> [OutlineFix] {
        var out: [OutlineFix] = []
        for f in fixes.sorted(by: { ($0.atMs, $0.key) < ($1.atMs, $1.key) }) {
            if outlineFixText(out + [f], t0Ms: t0Ms).unicodeScalars.count > room { continue }
            out.append(f)
        }
        return out
    }

    private var outlineFixList: [OutlineFix]? {
        outlineFixes.isEmpty ? nil : outlineFixes.values.sorted { ($0.atMs, $0.key) < ($1.atMs, $1.key) }
    }

    /// 超长句分片后还没发的部分（按原文 Unicode 标量区间）。正常定稿、退稿后再定稿、下课补入末句都用它（F13）。
    /// text 是去掉首尾空白的整句；原句改写了就整句重来
    private func outlineRemaining(key: String, text: String) -> String {
        guard let progress = outlinePartialOf[key], progress.full == text else { return text }
        return outlineRemainder(full: text, sent: progress.sent)
    }

    /// 提纲成功后：提纲现在按发出的说法（f.new）写了。之后对照的原文换成 f.new；
    /// 回包前老师又改回原样或改成别的（在途更正过期），按实际结果重建一条 f.new → 现在的说法（五审 M13）
    /// 取舍 T01：新提纲里还能原样找到旧说法，不算改好：对照仍是旧说法，标“已发送，未确认”，之后照常顺带
    private func commitOutlineFixes(_ sent: [OutlineFix], outline: String = "") {
        var now: [String: String] = [:]
        for f in sent { now[f.key] = outlineFixes[f.key]?.new ?? outlineMergedText[f.key]?.text ?? f.new }
        for (key, text) in Self.settleOutlineFixes(sent, outline: outline, now: now, fixes: &outlineFixes) {
            outlineMergedText[key] = text
        }
    }

    /// 更正随提纲发出、提纲回来后结算（实时与课末共用，六审 01）。now：这句现在的说法（课末取下课时的快照）。
    /// 新提纲里还能原样找到旧说法：对照仍是旧说法，现在的说法等于发出的标“已发送，未确认”，改回旧说法就删掉；
    /// 找不到旧说法：提纲按发出的说法写了，对照换成它，现在的说法不同（回包前又改回、改成别的）就重建一条。
    /// 返回提纲现在采用的说法（key → (时间, 正文)）
    @discardableResult
    nonisolated static func settleOutlineFixes(_ sent: [OutlineFix], outline: String, now: [String: String],
                                   fixes: inout [String: OutlineFix]) -> [String: (atMs: Int64, text: String)] {
        var adopted: [String: (atMs: Int64, text: String)] = [:]
        for f in sent {
            let cur = now[f.key] ?? fixes[f.key]?.new ?? f.new
            let base = outlineStillHasOld(outline, fix: f) ? f.old : f.new
            if base == f.new { adopted[f.key] = (f.atMs, f.new) }
            if PreValidity.compact(cur) == PreValidity.compact(base) {
                fixes[f.key] = nil
            } else {
                let unconfirmed = base == f.old && PreValidity.compact(cur) == PreValidity.compact(f.new)
                fixes[f.key] = OutlineFix(key: f.key, atMs: f.atMs, old: base, new: cur, sent: unconfirmed ? true : nil)
            }
        }
        return adopted
    }

    /// 提纲确认成功：只把正文和发出时一样的记为已整理。返回要记的流水（提纲存盘后再写）
    private func commitOutline(_ batch: OutlineBatch) -> [OutlineJournalEntry] {
        let merged = outlineCommit(pending: &outlinePending, sent: batch)
        for line in merged {
            outlineMerged.insert(line.key)
            outlineLatestMergedAtMs = max(outlineLatestMergedAtMs ?? line.atMs, line.atMs)
        }
        for line in merged {
            // 分片发过的句子只记得最后一片，不拿它作改口对照
            if outlinePartialOf[line.key] == nil { outlineMergedText[line.key] = (line.atMs, line.text) }
            outlinePartialOf[line.key] = nil
        }
        var entries: [OutlineJournalEntry] = [.merged(merged.map(\.key), latest: outlineLatestMergedAtMs)]
        for line in batch.lines {
            guard let n = batch.parts[line.key] else { continue }
            // 分片进度按原句累计：发出的是上次剩下的那段，就接着原来的计数
            if let index = sentenceIndexByKey[line.key], sentences.indices.contains(index) {
                let full = sentences[index].text.trimmingCharacters(in: .whitespacesAndNewlines)
                let prev = outlinePartialOf[line.key].flatMap { $0.full == full ? $0.sent : nil } ?? 0
                // 发出的是原文 [prev, 末尾) 这段；分批前 trim 掉的开头空白也算已消耗，否则进度对不上会停住
                if let sent = outlinePartialAdvance(full: full, prev: prev, sentText: line.text, n: n) {
                    outlinePartialOf[line.key] = (full, sent)
                }
            }
            if let rest = outlinePending[line.key] { entries.append(.put(rest)) } else { entries.append(.del(line.key)) }
        }
        return entries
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
        if !text.isEmpty { lastVoiceAt = Date() }

        let now = Date()
        let nowMs = Int64((now.timeIntervalSince1970 * 1000).rounded())
        let key = captionKey(gen: gen, sentenceId: sentenceId)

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

        noteOutlinePending(key: key)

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
            if let photo = answerPhoto, photo.policy.isBound {
                // 失效检查给出具体原因：题目变了（含题目编号变化）按改题处理，过期、撤权、重拍按照片失效处理
                let reason = photoUnusable(photo)
                if reason == .question {
                    discardAnswerPhoto(questionChanged: true)
                } else if reason != nil {
                    discardAnswerPhoto(questionChanged: false)
                } else if photo.policy.invalidated(by: text, key: key, names: pinyinMatcher.names, excluded: excluded,
                                                   seq: sentenceIndexByKey[key].map { self.sentences[$0].seq }) {
                    discardAnswerPhoto(questionChanged: true)
                }
            }
            if oldQuestion?.key != episode.current?.key || oldQuestion?.text != episode.current?.text {
                calledPreviewAt = nil
                roundPreview = nil
            }
            // 换题、更正、加限制：旧题还在跑的深想作废（只在确有变化时才动）
            noteAnswerRevision(key: key, text: text, excluded: excluded)
            bindPendingCall()
            dropStaleDeep()
            if let job = preJob, job.questionKey != episode.current?.key ||
                job.source.invalidated(by: text, key: key, names: pinyinMatcher.names,
                                       excluded: excluded) {
                dropPre()
            }
            if (adoptedPre?.source ?? callEvidence)?.invalidated(by: text, key: key, names: pinyinMatcher.names,
                                                               excluded: excluded) == true {
                if isAsking {
                    // 原地标明，不换成新时间的错误页：保留原页的改题关系和已收到的文字
                    let at = activeSheet?.at
                    cancelActiveAsk()
                    chain = []
                    if let at { markInvalid(at, key: !excluded && PreValidity.isCorrectionCue(text) ? key : nil) }
                    if activeSheet?.answer.answer.isEmpty ?? true {
                        activeSheet?.isError = true
                        activeSheet?.status = "题目已变更，请重新提问"
                    } else {
                        activeSheet?.unfinished = true
                        activeSheet?.interrupted = true
                        activeSheet?.status = "题目已变更 · 中断，未完成"
                    }
                }
                callEvidence = nil
                calledPreviewAt = nil
                roundPreview = nil
            }
            if let source = gateSource, source.key == key,
               text.isEmpty || pinyinMatcher.match(in: text) != source.hit {
                retractNameCandidate()
            }
            noteRetitle(key: key, text: text, excluded: excluded)
            dropStaleDeep()
            if start && !excluded, let q = episode.current {
                maybeStartPre(sentence: q.evidence[q.key] ?? q.text, key: q.key)
            }
        } else {
            // 旧连接收尾的修订也会改掉答案用过的字幕：照样判废（只是不再触发点名和备答）
            noteAnswerRevision(key: key, text: text, excluded: false)
            dropStaleDeep()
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
            // 清掉的半句如果被答案用过，这份答案也作废
            for (key, i) in sentenceIndexByKey where sentences.indices.contains(i) && !sentences[i].fin {
                noteAnswerRevision(key: key, text: "", excluded: false)
            }
            dropStaleDeep()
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
        // 五审 M08：答案页收起了也算——同一题目版本的答案在生成中或已成功，不另备一份
        if callCanBeHandledInPlace || sheetProvablyAnswersQuestion {
            // 前台正开着同一题的答案（生成中或已完成）：点名判定照做，不另备一份快答
            ownPre = nil
        } else if available {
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
        // 前台答案页开着：先看能不能在原页处理（同题不抢占、不重答；新题后台备答）
        if UIApplication.shared.applicationState != .background, handleCallWhileOpen(hit: hit) { return }
        // 五审 M08：答案页收起了，但同一题目版本的答案在生成中或已成功：就地升级成点名，不取消、不重问。
        // 点名提醒照常出，点开就是这份
        if UIApplication.shared.applicationState != .background, sheetProvablyAnswersQuestion {
            let now = Date()
            if callHapticEnabled && now.timeIntervalSince(lastCallHapticAt) >= 4 { Haptics.warning() }
            lastCallHapticAt = now
            upgradeSheetToCall(name: hit)
            appendLog(event: "call_same_folded(at_ms=\(nowMs()))")
            return
        }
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
                var gotDone = false
                do {
                    try await askClient.streamAsk(baseURL: baseURL, pass: pass, body: body) { ev in
                        switch ev {
                        case .delta(let piece):
                            out += piece
                        case .error:
                            gotErr = true
                        case .done:
                            gotDone = true
                        default:
                            break
                        }
                    }
                    return gotErr || !gotDone ? .unsure : parseGate(out)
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
        askDeep = false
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
        if leadSentenceComplete(split) || force {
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
        activeSheet?.complete = true
        if askDeep, let sheet = activeSheet { maybeStartDeep(sheet) }
        endAsk(token)
    }

    /// 快答、备答有可用的回答才算成功；没听清题目的那种照常算
    static func answerUsable(_ parsed: ParsedAnswer) -> Bool {
        !parsed.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || parsed.question.hasPrefix("未听到明确提问")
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
            // 六审 10：没收到结束事件就被取消，标未完成（点名提醒不能显示“已备好”）
            if activeSheet?.complete == false { activeSheet?.unfinished = true }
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
        askDeep = true

        activeSheet = ActiveSheet(
            kind: .answer,
            status: usePre ? "提前备答中（锁屏收到）" : "听到「\(hit)」· 锁屏生成中",
            isStreaming: true,
            fromPre: usePre,
            at: t0,
            isNameCall: true,
            // 锁屏建立答案时就记下称呼：直答失败、备答失败回退后重试都能找回姓名（F09）
            callName: hit
        )
        callNameByAt[t0] = hit
        if let job = selectedPre {
            // 五审 M07：接管仍在生成的备答时，立刻按当前页身份（t0）冻存原请求、证据、照片引用（称呼上面已记）。
            // 之后中断（解锁、照片过期或撤权）再点“按原字幕重试”，按这份原请求重试，不落到最新字幕
            noteAnswerBody(job.body, at: t0, evidence: job.usedTexts, photo: job.photo)
        }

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
            if leadSentenceComplete(split) || force {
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
                tryPushLead(from: job.text, force: job.done && job.error == nil)
                if !job.done {
                    job.onUpdate = { [weak self] in
                        guard let self, self.isCurrent(token) else { return }
                        // 接管时请求体还没建好的，建好后补冻
                        if self.answerBodyByAt[t0] == nil, job.body != nil {
                            self.noteAnswerBody(job.body, at: t0, evidence: job.usedTexts, photo: job.photo)
                        }
                        tryPushLead(from: job.text, force: job.done && job.error == nil)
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
                    self.noteAnswerBody(job.body, at: job.t0, evidence: job.usedTexts, photo: job.photo)
                    self.activeSheet = ActiveSheet(
                        kind: .answer,
                        status: "已提前备好（锁屏收到）",
                        isStreaming: false,
                        fromPre: true,
                        at: job.t0,
                        isNameCall: true,
                        callName: hit,
                        answer: parsed
                    )
                    self.callNameByAt[job.t0] = hit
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
                // 改用当前字幕正式提问：换成这次真正发出的请求、证据和照片（不沿用备答的）
                self.answerEvidenceByAt[t0] = nil
                self.answerPhotoByAt[t0] = nil
            }

            // 无可用备答或备答失败：直接请求 answer
            var text = ""
            do {
                let body = self.makeAnswerBody(more: 0, pre: false)
                self.noteAnswerBody(body, at: t0, evidence: self.lastAnswerTexts, photo: self.activePhotoUse)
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
                let parsed = parseAnswer(text)
                guard Self.answerUsable(parsed) else { throw AskHTTPError(status: 0, message: "没有拿到回答") }
                tryPushLead(from: text, force: true)
                self.chain = [QAItem(q: parsed.question, a: parsed.answer)]
                self.recordMark(at: t0, kind: "answer", more: 0, answer: parsed, error: "", pre: false, name: hit)
                self.activeSheet = ActiveSheet(
                    kind: .answer,
                    status: "锁屏收到",
                    isStreaming: false,
                    at: t0,
                    isNameCall: true,
                    callName: hit,
                    answer: parsed
                )
                self.finishAskSuccess(token: token)
            } catch is CancellationError {
                guard self.isCurrent(token) else { return }
                self.activeSheet?.isStreaming = false
                self.activeSheet?.status = "已取消"
                // 六审 10：没收到结束事件就被取消，标未完成（点名提醒不能显示“已备好”）
                if self.activeSheet?.complete == false { self.activeSheet?.unfinished = true }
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
        // 这份预览正是被点名的新题：按点名接管（只消费一次），不当普通问答打开
        if answerPendingCall() { return }
        if preview.called, calledPreviewAt != nil, activeSheet?.isNameCall == true {
            if let use = activePhotoUse, validPhoto(for: use) == nil { return }
            modal = .answer
        } else if !isAsking, !episode.expire(atMs: nowMs()), isPreUsable(), let job = takePre() {
            cancelGate()
            // 只是打开提前备答预览（没被点名）：不跑深想
            adoptPre(job: job, why: "", allowFallback: false, deep: false)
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
              now.timeIntervalSince(lastPreAt) >= ClassroomConstants.preGapSec,
              // 普通成题和点名候选共用：前台开着同一题、还能用的答案，不另备一份（在扣额度、记时间之前判断）
              !callCanBeHandledInPlace
        else { return nil }
        lastPreAt = now
        preCount += 1
        dropPre()

        let atMs = nowMs()
        let (body, used) = answerRequest(more: 0, pre: true, atMs: atMs)
        let job = PreJob(source: evidenceSnapshot(used, key: key, text: sentence),
                         notesHash: notesSync.activeHash, triggerKey: key, questionKey: episode.current?.key)
        job.photo = bindAnswerPhoto(atMs: atMs, used: used, evidence: job.source)
        job.body = body
        job.usedTexts = usedTexts(used)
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
                if !Self.answerUsable(parseAnswer(job.text)) { job.error = "没有拿到回答" }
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
        // 有待处理的点名新题：和预览、提醒走同一个接管入口，不按普通提问取走它的备答（F10）
        if !isPaused, answerPendingCall() { return }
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

    /// 快答失败后重试：用失败那次冻结的字幕，不抓几秒后的新字幕。已认出新题就切到新题（先接管备答）
    func retryAnswer(_ sheet: ActiveSheet) {
        guard sheet.kind == .answer, !sheet.isHistory else { return }
        if newQuestionWhileOpen != nil {
            switchToNewQuestion()
            return
        }
        // 老师正在改题、新题还没听清：不拿旧题重发
        if case .retitled = sheetNotice { return }
        guard let body = answerBodyByAt[sheet.at] else {
            showToast("原题的字幕已经不在，按最新字幕重新提问")
            ask(more: sheet.moreCount, why: "重新提问", fresh: true)
            return
        }
        // 按这份答案的意图重试：只是打开预览的不深想；点名、手动提问的照常深想
        ask(more: sheet.moreCount, why: "重试", frozen: (body, sheet), frozenDeep: sheet.allowDeep)
    }

    func ask(more: Int = 0, why: String = "", fresh: Bool = false, callName requestedCall: String? = nil, playHaptic: Bool = true,
             frozen: (body: AskBody, sheet: ActiveSheet)? = nil, frozenDeep: Bool = true) {
        guard session != nil, !isAsking else { return }
        guard !isPaused else {
            showToast("已暂停，点继续后再提问")
            return
        }
        if more > 0 && frozen == nil {
            guard canStartAsk, linkState == .live, !hasConfigError, !audioInterrupted else {
                showToast("字幕未连接或录音中断，暂时不能多听上下文")
                return
            }
        }
        cancelGate()

        // 重试先从冻结意图恢复称呼（原页、按出题时刻的映射），再决定请求种类、日志和记录（F09）
        let callName = requestedCall ?? frozen.flatMap { $0.sheet.callName ?? callNameByAt[$0.sheet.at] }
        let isCall = callName != nil || frozen?.sheet.isNameCall == true
        if !isCall && fresh && more == 0 && frozen == nil { resetRound() }
        // 前台在原位置显示首句。已打开的答案层仍更新原层，放片时保持原有提醒。
        calledPreviewAt = isCall && !isMovieMode && modal != .answer ? Date() : nil
        // 重试是同一次点名：不再震动
        if isCall && playHaptic && frozen == nil && callHapticEnabled {
            Haptics.warning()
        }

        if more == 0, !fresh, frozen == nil, isPreUsable(), let job = takePre() {
            adoptPre(job: job, why: why, callName: callName)
            return
        }

        dropPre()
        let token = beginAsk(isCall ? .rollcall : .manual, logKind: "answer", pre: false)
        askDeep = frozen == nil ? true : frozenDeep
        if more == 0 { chain = [] }
        let t0 = Date()
        let oldQuestion = frozen.flatMap { sheetQuestions[$0.sheet.at] }
        activeSheet = ActiveSheet(
            kind: .answer,
            status: why.isEmpty ? "处理中" : "\(why) · 处理中",
            isStreaming: true,
            fromPre: frozen?.sheet.fromPre ?? false,
            at: t0,
            isNameCall: isCall,
            allowDeep: frozen == nil ? true : frozenDeep,
            callName: callName,
            moreCount: more
        )
        if let name = activeSheet?.callName { callNameByAt[t0] = name }
        // 重试的还是原来那道题：换题判断沿用原题
        if let q = oldQuestion { sheetQuestions[t0] = q }
        if let f = frozen {
            answerEvidenceByAt[t0] = answerEvidenceByAt[f.sheet.at]
            if invalidatedAnswers.contains(f.sheet.at) { invalidatedAnswers.insert(t0) }
        }
        if calledPreviewAt == nil { modal = .answer }

        // 在当前事件内冻结正式请求的原题和证据，避免异步启动前被同编号的修订替换。
        let body: AskBody
        if let frozen {
            activePhotoUse = nil
            // 原题带了拍屏：这张图还有效（同一张、没过期、没被换题作废）就照样带上；
            // 已失效就明说只按字幕答，不悄悄退化成纯文字
            if let use = answerPhotoByAt[frozen.sheet.at] {
                if validPhoto(for: use) != nil {
                    activePhotoUse = use
                } else {
                    showToast("原来的拍屏已失效，这次只按字幕回答；需要看图可重拍后再问")
                }
            }
            // 主动点重试是正式提问：扣正式额度（三方讨论后按 Neon 的意见），预览原来的备答标记不沿用
            var retried = frozen.body
            retried.pre = nil
            body = retried
        } else {
            body = makeAnswerBody(more: more, pre: false)
        }
        noteAnswerBody(body, at: t0, evidence: frozen == nil ? lastAnswerTexts : nil, photo: activePhotoUse)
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
                // 正常结束但只有问题行、没有回答：不算成功（不记成功、不深想）
                guard Self.answerUsable(parsed) else { throw AskHTTPError(status: 0, message: "没有拿到回答") }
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
                // 六审 10：没收到结束事件就被取消，标未完成（点名提醒不能显示“已备好”）
                if self.activeSheet?.complete == false { self.activeSheet?.unfinished = true }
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

    private func adoptPre(job: PreJob, why: String, callName: String? = nil, allowFallback: Bool = true,
                          deep: Bool = true) {
        let isCall = callName != nil
        let token = beginAsk(isCall ? .rollcall : .manual, logKind: "answer", pre: true)
        askDeep = deep
        chain = []
        let initialParsed = job.text.isEmpty ? ParsedAnswer() : parseAnswer(job.text)
        noteAnswerBody(job.body, at: job.t0, evidence: job.usedTexts, photo: job.photo)
        activeSheet = ActiveSheet(
            kind: .answer,
            status: job.done ? "预备答案" : (why.isEmpty ? "提前备答中" : "\(why) · 提前备答中"),
            isStreaming: !job.done,
            fromPre: true,
            at: job.t0,
            isNameCall: isCall,
            allowDeep: deep,
            callName: callName,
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
                // 六审 10：没收到结束事件就被取消，标未完成（点名提醒不能显示“已备好”）
                if self.activeSheet?.complete == false { self.activeSheet?.unfinished = true }
                self.endAsk(token)
                return
            }
            if job.error != nil || job.text.isEmpty {
                if !allowFallback {
                    // 原地标错：保留答案身份（出题时刻）、预览来源和题目记录，重试才能用原来那份字幕
                    self.activeSheet?.isStreaming = false
                    self.activeSheet?.isError = true
                    self.activeSheet?.status = "备答未完成，可重新问"
                    self.finishAskError(token: token)
                    return
                }
                // 五审 M08：接管后被就地升级成点名的，回退重问用升级后的姓名（闭包里捕获的可能还是 nil）
                let name = self.callNameByAt[job.t0] ?? callName
                self.endAsk(token)
                self.ask(more: 0, why: why, fresh: true, callName: name, playHaptic: false)
                return
            }
            let parsed = parseAnswer(job.text)
            self.noteLeadIfReady(token: token, answerText: parsed.answer, force: true)
            self.activeSheet?.answer = parsed
            self.activeSheet?.isStreaming = false
            self.activeSheet?.status = "预备答案"
            self.chain = [QAItem(q: parsed.question, a: parsed.answer)]
            self.recordMark(at: job.t0, kind: "answer", more: 0, answer: parsed, error: "", pre: true,
                            name: self.callNameByAt[job.t0] ?? callName)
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
                // 正常结束但只有问题行、没有回答：不算成功（不记成功、不深想）
                guard Self.answerUsable(parsed) else { throw AskHTTPError(status: 0, message: "没有拿到回答") }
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
                // 六审 10：没收到结束事件就被取消，标未完成（点名提醒不能显示“已备好”）
                if self.activeSheet?.complete == false { self.activeSheet?.unfinished = true }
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
        cancelGate()
        guard health.kindsOk else {
            showToast("中转不支持「刚讲了啥」")
            return
        }

        // 暂停或录音中断时只总结已录的内容：以最后一句字幕的时间为准往前取 3 分钟
        let lastHeard = sentences.last(where: { !$0.text.isEmpty })?.atMs
        let refMs = isPaused ? (lastHeard.map { $0 + 1000 } ?? nowMs()) : nowMs()
        let tx = askTranscript(sentences: sentences, nowMs: refMs, tailSec: ClassroomConstants.recapSec,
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
                // 六审 10：没收到结束事件就被取消，标未完成（点名提醒不能显示“已备好”）
                if self.activeSheet?.complete == false { self.activeSheet?.unfinished = true }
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

    // MARK: - 深想（第二批）

    /// stale：老师换题或更正后，旧题的深想作废，不再显示
    enum DeepStatus: Equatable { case running, done, failed, stale }

    struct DeepState: Equatable {
        var status: DeepStatus
        var result = ParsedDeep()
        /// 换过的角度，再换时告诉中转避开
        var avoid: [String] = []
        /// 正在换两个角度
        var refreshing = false
    }

    private static let deepTimeoutSec: Double = 20

    /// 每份答案（按出题时刻）各自的深想。旧题、过期的深想不会推到新题上
    @Published var deepByAt: [Date: DeepState] = [:]
    private var deepTokenByAt: [Date: Int] = [:]
    private var deepToken = 0
    private var deepTasks: [Date: Task<Void, Never>] = [:]
    /// 第一次深想时冻结的请求：重试、换角度都用原题当时的字幕，不拿换题后的新字幕
    private var deepBodyByAt: [Date: AskBody] = [:]
    /// 每份答案的快答实际发出的请求（字幕正文和坐标）。深想用这一份，不在快答出完后重新读字幕：
    /// 快答生成期间老师换了题，也不会把新题的字幕和旧题的快答拼在一起
    private var answerBodyByAt: [Date: AskBody] = [:]
    /// 答案出现时老师正在问的题，用来发现答案页开着时换了题或更正了题。
    /// 没识别出题目时记下当时已有的字幕编号：之后新出现的句子成题才算换题
    private var sheetQuestions: [Date: (key: String?, text: String?, corrections: Int, known: [String: String])] = [:]

    /// 请求实际用到的字幕：身份 → 当时的正文
    /// 刚取的回答窗口里每句实际送出的那段（answerRequest 写，紧接着的 usedTexts 读）
    private var lastWindowPieces: [Int: String] = [:]

    /// 证据按实际送出的片段记：最早一句只送了后半段的，只记后半段（五审 S02）
    private func usedTexts(_ used: Set<Int>) -> [String: String] {
        var out: [String: String] = [:]
        for (id, index) in sentenceIndexByKey where sentences.indices.contains(index) {
            let s = sentences[index]
            if used.contains(s.seq) && !s.text.isEmpty { out[id] = lastWindowPieces[s.seq] ?? s.text }
        }
        return out
    }

    /// 每份答案用到的拍屏（只记引用，不存图）：重试时重新检查这张图还能不能用
    private var answerPhotoByAt: [Date: PhotoUse] = [:]

    private func noteAnswerBody(_ body: AskBody?, at: Date, evidence: [String: String]? = nil, photo: PhotoUse? = nil) {
        if let evidence, answerEvidenceByAt[at] == nil { answerEvidenceByAt[at] = evidence }
        if let photo { answerPhotoByAt[at] = photo }
        guard let body else { return }
        answerBodyByAt[at] = body
        // 超过 24 份淘汰最早的，关联数据一起清；正在显示、在途深想、待切换点名的那份不淘汰
        let keep: Set<Date> = Set([activeSheet?.at, callWhileOpen?.sheetAt, unseenAnswerAt, at].compactMap { $0 })
            .union(deepTokenByAt.keys)
        if answerBodyByAt.count > 24, let oldest = answerBodyByAt.keys.filter({ !keep.contains($0) }).min() {
            forgetAnswer(oldest)
        }
    }
    /// 一份答案的冻结请求、题目记录、证据、照片引用、改题计时等一起清掉
    private func forgetAnswer(_ at: Date) {
        answerBodyByAt[at] = nil
        deepBodyByAt[at] = nil
        sheetQuestions[at] = nil
        answerEvidenceByAt[at] = nil
        answerPhotoByAt[at] = nil
        invalidatedAnswers.remove(at)
        retitleByAt[at] = nil
        callNameByAt[at] = nil
    }

    /// 演示截图用：假装老师问了新问题
    var demoNewQuestion: String?
    /// 答案页开着时又被确认点名、题目已变：等学生点切换（只留最新一题）
    @Published private var callWhileOpen: (name: String, key: String, sheetAt: Date, at: Date)?
    /// 点名时新题还没听清：这么久还没听清就作废，不让以后别的题绑定旧点名
    private static let pendingCallBindSec: TimeInterval = 60
    /// 每份答案的改题计时（按出题时刻）
    @Published private var retitleByAt: [Date: (at: Date, corrections: Int, keys: Set<String>)] = [:]
    /// 同题被点名就地转成点名的答案（按出题时刻）：记录、点名筛选都要算它
    private var callNameByAt: [Date: String] = [:]
    /// 答案用过的字幕后来改了数字、否定、限制，或撤回：这份答案作废（按出题时刻）
    private var invalidatedAnswers: Set<Date> = []
    /// 每份答案实际用过的字幕（身份 → 当时的正文）
    private var answerEvidenceByAt: [Date: [String: String]] = [:]
    private var lastAnswerTexts: [String: String] = [:]
    private var lastCallHapticAt: Date = .distantPast

    func deepState(for sheet: ActiveSheet) -> DeepState? { deepByAt[sheet.at] }

    /// 快答出完后自动深想：被点名或手动「帮我答」的答案。追问、回顾、回看、没听清的题不跑；
    /// 提前备答只有在被点名用上时才跑（把已显示的快答当草稿）
    private func maybeStartDeep(_ sheet: ActiveSheet) {
        guard health.deep, session != nil, sheet.kind == .answer, !sheet.isStreaming, !sheet.isError,
              sheet.complete, !sheet.isHistory, !sheet.answer.answer.isEmpty,
              !sheet.answer.question.hasPrefix("未听到明确提问"),
              deepByAt[sheet.at] == nil,
              // 快答生成期间老师已换题、更正：旧题不再花钱深想
              !questionMovedOn(sheet),
              // 快答那份字幕已经不在（被清理、旧数据）：不拿此刻的字幕和旧快答拼在一起
              deepBodyByAt[sheet.at] != nil || answerBodyByAt[sheet.at] != nil else { return }
        runDeep(for: sheet, avoid: [])
    }

    /// 重试、换角度只给当前这道题：已回看、老师已换题或更正了题时不给
    func canActOnDeep(_ sheet: ActiveSheet) -> Bool {
        !sheet.isHistory && !questionMovedOn(sheet)
    }

    /// 深想失败后重试（只重试深想，不重答快答）
    func retryDeep() {
        guard let sheet = activeSheet, sheet.kind == .answer, health.deep, canActOnDeep(sheet),
              deepByAt[sheet.at]?.status == .failed else { return }
        runDeep(for: sheet, avoid: [])
    }

    /// 换两个角度：带上已经给过的角度，让中转避开
    func refreshAngles() {
        guard let sheet = activeSheet, health.deep, canActOnDeep(sheet), var state = deepByAt[sheet.at],
              state.status == .done, !state.refreshing else { return }
        let avoid = Array((state.avoid + state.result.angles.map(\.avoidKey)).suffix(6))
        state.refreshing = true
        deepByAt[sheet.at] = state
        runDeep(for: sheet, avoid: avoid)
    }

    private func runDeep(for sheet: ActiveSheet, avoid: [String]) {
        let at = sheet.at
        let anglesOnly = !avoid.isEmpty
        if !anglesOnly { deepByAt[at] = DeepState(status: .running) }
        deepToken += 1
        let token = deepToken
        deepTokenByAt[at] = token
        guard var body = deepBodyByAt[at] ?? makeDeepBody(sheet: sheet) else {
            deepByAt[at] = nil
            deepTokenByAt[at] = nil
            return
        }
        deepBodyByAt[at] = body
        body.avoid = avoid.isEmpty ? nil : avoid
        let t0 = Date()
        deepTasks[at]?.cancel()
        let task = Task { [weak self] in
            guard let self else { return }
            var text = ""
            var ended = false
            do {
                try await self.streamAskWithNotesRetry(body: body) { ev in
                    switch ev {
                    case .delta(let piece):
                        text += piece
                    case .done:
                        ended = true
                    case .error(let msg, _, _):
                        throw AskHTTPError(status: 500, message: msg)
                    default:
                        break
                    }
                }
                try Task.checkCancellation()
                // 没收到结束标记就是中途断了：算失败，给重试，不当成“没有可补充”
                guard ended else { throw AskHTTPError(status: 0, message: "深想中断") }
                self.finishDeep(at: at, token: token, text: text, anglesOnly: anglesOnly, avoid: avoid, t0: t0)
            } catch {
                self.failDeep(at: at, token: token, anglesOnly: anglesOnly, t0: t0)
            }
        }
        deepTasks[at] = task
        // 约 20 秒还没回来就算失败：到点立刻显示失败、作废这次请求，不再推到答案页，也不自动重试
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.deepTimeoutSec))
            guard let self, self.deepTokenByAt[at] == token else { return }
            self.failDeep(at: at, token: token, anglesOnly: anglesOnly, t0: t0, why: "timeout")
            task.cancel()
        }
    }

    /// 老师换题或更正了题：旧题还在跑的深想作废（已经显示的结果保留）。
    /// 每个深想按自己的出题时刻核对，答案页换成别的页（看旧课、刚讲了啥）时也照样作废
    private func dropStaleDeep() {
        for at in Array(deepTokenByAt.keys) where questionMovedOn(at: at) {
            dropDeep(at: at)
        }
    }

    private func dropDeep(at: Date) {
        guard deepTokenByAt[at] != nil else { return }
        let anglesOnly = deepByAt[at]?.refreshing == true
        deepTokenByAt[at] = nil
        deepTasks[at]?.cancel()
        deepTasks[at] = nil
        if anglesOnly {
            deepByAt[at]?.refreshing = false
        } else {
            deepByAt[at]?.status = .stale
        }
        appendLog(event: "deep_stale(only=\(anglesOnly ? 1 : 0))")
    }

    private func finishDeep(at: Date, token: Int, text: String, anglesOnly: Bool, avoid: [String], t0: Date) {
        guard deepTokenByAt[at] == token else { return }
        // 结果回来时再查一次：这期间老师换了题，旧题的深想不再推到答案页（不管当前显示哪一页）
        if questionMovedOn(at: at) {
            dropDeep(at: at)
            return
        }
        deepTokenByAt[at] = nil
        deepTasks[at] = nil
        let parsed = parseDeep(text)
        var state = deepByAt[at] ?? DeepState(status: .done)
        if anglesOnly {
            state.refreshing = false
            if parsed.angles.isEmpty {
                showToast("暂时没有新的角度")
            } else {
                state.result.angles = parsed.angles
                state.avoid = avoid
            }
        } else {
            state.status = .done
            state.result = parsed
        }
        deepByAt[at] = state
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        appendLog(event: "deep_ok(angles=\(parsed.angles.count),fix=\(parsed.fix.isEmpty ? 0 : 1),only=\(anglesOnly ? 1 : 0),ms=\(ms))")
    }

    private func failDeep(at: Date, token: Int, anglesOnly: Bool, t0: Date, why: String = "err") {
        guard deepTokenByAt[at] == token else { return }
        deepTokenByAt[at] = nil
        deepTasks[at] = nil
        if anglesOnly {
            deepByAt[at]?.refreshing = false
            showToast("暂时没换出新角度")
        } else {
            deepByAt[at]?.status = .failed
        }
        appendLog(event: "deep_\(why)(only=\(anglesOnly ? 1 : 0),ms=\(Int(Date().timeIntervalSince(t0) * 1000)))")
    }

    private func makeDeepBody(sheet: ActiveSheet) -> AskBody? {
        // 只用快答发出时冻结的那份字幕和坐标；找不到就不深想（不拿此刻的字幕拼旧快答）
        guard let answer = answerBodyByAt[sheet.at] else { return nil }
        return AskBody.deep(
            subject: answer.subject,
            front: answer.front ?? "",
            tail: answer.tail ?? "",
            draft: QAItem(q: sheet.answer.question, a: sheet.answer.answer),
            notesHash: answer.notesHash,
            notes: answer.notes,
            recent: answer.recent,
            outline: answer.outline,
            prevOutline: previousOutlineText(),
            focus: answer.focus
        )
    }

    /// 同一门课上一节的提纲（14 天内、录音不少于 15 分钟）
    private func previousOutlineText() -> String? {
        guard let current = session, let prev = previousLesson(historySessions, before: current),
              let text = prev.outline?.text, !text.isEmpty else { return nil }
        return text
    }

    // MARK: 换题

    private func noteSheetQuestion(_ sheet: ActiveSheet) {
        guard !sheet.isHistory, sheet.kind == .answer, sheetQuestions[sheet.at] == nil else { return }
        // 不再记整个字幕索引：哪些句子“看过”只按这份答案实际发出的非空证据算（answerEvidenceByAt），
        // 空占位、超出请求窗口或被裁掉的句子都不算看过（Astra 四审 F06）
        sheetQuestions[sheet.at] = (episode.current?.key, episode.current?.text, episode.corrections, [:])
    }

    /// 这份答案的请求里确实带着这句、且当时有正文
    /// 快答确实看过这句：有证据，且送出的是这句的开头（只送了后半段的，后来这句成了题，题干快答没看到，不算；五审 S02）
    private func answerUsed(_ at: Date, key: String) -> Bool {
        guard let text = answerEvidenceByAt[at]?[key], !text.isEmpty else { return false }
        guard let index = sentenceIndexByKey[key], sentences.indices.contains(index) else { return true }
        let sent = PreValidity.compact(text), now = PreValidity.compact(sentences[index].text)
        return now.isEmpty || now.hasPrefix(sent) || sent.hasPrefix(now)
    }

    /// 答案用过的字幕被修订：数字、否定、限制变了，或撤回，这份答案作废。只补标点、补完后半句不算
    private func noteAnswerRevision(key: String, text: String, excluded: Bool) {
        for (at, evidence) in answerEvidenceByAt {
            guard let old = evidence[key], !invalidatedAnswers.contains(at) else { continue }
            // 和当时送出的原文比（原文不改写）：只补标点、接着说完才算同一题
            if excluded || PreValidity.revisionChangesQuestion(old: old, new: text) {
                // 这一句本身是明确更正才算“已计过的更正”，之后同一句的中间帧不再重新计时
                markInvalid(at, key: !excluded && PreValidity.isCorrectionCue(text) ? key : nil)
            }
        }
    }

    /// 这份答案对应的题已经不是老师当前的题：换了新题（编号不同，或同一句改了说法、数值），
    /// 或者老师更正、加了限制让原题作废，或答案用过的字幕被改了数值。超时过期不算
    private func questionMovedOn(_ sheet: ActiveSheet) -> Bool {
        guard !sheet.isHistory, sheet.kind == .answer else { return false }
        return questionMovedOn(at: sheet.at)
    }

    /// 按出题时刻判断，不依赖当前显示的是哪一页（旧答案的深想也能单独作废）
    private func questionMovedOn(at: Date) -> Bool {
        if invalidatedAnswers.contains(at) { return true }
        guard let rec = sheetQuestions[at] else { return false }
        if episode.corrections > rec.corrections { return true }
        guard let cur = episode.current, !cur.text.isEmpty else { return false }
        if let key = rec.key {
            return cur.key != key || PreValidity.compact(cur.text) != PreValidity.compact(rec.text ?? "")
        }
        // 出答案时还没识别出题目：快答看过的句子后来成了题不算（那就是这道题），之后新出现的句子成题才算换题。
        // 看过的句子改了数值等由 noteAnswerRevision 判
        return !answerUsed(at, key: cur.key)
    }

    /// 答案页顶部唯一提示里来自题目的那几种（优先级：点名新题 > 换题 / 改题）
    enum SheetNotice: Equatable {
        /// 答案页开着时又确认点到你，题目已经变了
        case call(String)
        /// 老师换了新题（没点你）
        case newQuestion(String)
        /// 老师改了题，新题还没听清；since 是这次改题的时刻（再次改题重新计时）
        case retitled(since: Date)
    }

    /// 演示截图用
    var demoNotice: SheetNotice?
    /// 演示截图用：假装已经滑过快答、修正在上方
    var demoFixAbove = false

    var sheetNotice: SheetNotice? {
        if let demoNotice { return demoNotice }
        if let demoNewQuestion { return .newQuestion(demoNewQuestion) }
        // 生成中也立刻提示和压暗（切换时先停掉旧题的生成）
        guard modal == .answer, let sheet = activeSheet, !sheet.isHistory, sheet.kind == .answer,
              questionMovedOn(sheet) else { return nil }
        if let cur = episode.current, !cur.text.isEmpty {
            // 点名时新题还没听清（key 空）的，听清后也按点名提示
            if let call = callWhileOpen, call.sheetAt == sheet.at, call.key == cur.key || call.key.isEmpty {
                return .call(cur.text)
            }
            return .newQuestion(cur.text)
        }
        return .retitled(since: retitleByAt[sheet.at]?.at ?? sheet.at)
    }

    /// 答案页开着时老师问了新问题：返回新问题原文（点名或换题）
    var newQuestionWhileOpen: String? {
        switch sheetNotice {
        case .call(let q), .newQuestion(let q): return q
        default: return nil
        }
    }

    /// 这份答案已经不是老师当前的题：压暗正文、不给「重新回答」「多听 1 分钟」
    var sheetMovedOn: Bool { sheetNotice != nil }

    /// 切到新问题：按老师最新的话回答。新题已经备好答案就直接接管，不另发请求；
    /// 是被点名的新题就按点名答（接着跑深想）
    func switchToNewQuestion() {
        let notice = sheetNotice
        demoNewQuestion = nil
        demoNotice = nil
        let call = callWhileOpen
        callWhileOpen = nil
        if isAsking { cancelActiveAsk() }
        if case .call = notice, let call {
            ask(more: 0, why: "换题", fresh: false, callName: call.name, playHaptic: false)
        } else {
            ask(more: 0, why: "换题", fresh: false)
        }
    }

    /// 老师改了题、新题还没听清，等 5 秒后点「重答」：用点下那一刻的字幕重新回答
    func reanswerAfterRetitle() {
        demoNotice = nil
        // 只清正在重答的这份的计时，别的答案（比如被顶掉的未读页）各自照计
        if let at = activeSheet?.at { retitleByAt[at] = nil }
        // 改题期间被点名（新题还没听清）：这次重答就是答那次点名，消费掉，以后别的题不再绑定它
        let call = livePendingCall
        callWhileOpen = nil
        if isAsking { cancelActiveAsk() }
        ask(more: 0, why: "老师改题", fresh: true, callName: call?.name, playHaptic: false)
    }

    /// 答案页开着时又确认点名（A2）：不换页、不抢走正在念的答案。
    /// 题目没变：不重答、不收费，只震一次（几秒内不重复震）；只是提前备答预览的就地转成点名答案并补跑一次深想。
    /// 题目变了：后台只备快答，顶部出蓝条，点切换才答（才跑深想）。返回 true 表示已处理
    /// 前台答案页开着同一题的答案，且这份答案在生成中或已经明确成功：点名可以在原页处理
    private var callCanBeHandledInPlace: Bool {
        guard UIApplication.shared.applicationState != .background, modal == .answer else { return false }
        return currentSheetAnswersQuestion
    }

    /// 当前这份答案就是老师现在这道题（同一题目版本），且在生成中或已经明确成功：
    /// 点名、主按钮、提醒、预览都直接接管它，不另发请求（F10）
    private var currentSheetAnswersQuestion: Bool {
        guard let sheet = activeSheet, !sheet.isHistory, sheet.kind == .answer, !sheet.isError,
              !questionMovedOn(sheet) else { return false }
        return (isAsking && sheet.isStreaming) || sheet.complete
    }

    /// 答案页收起时用：除了 currentSheetAnswersQuestion，还要确有同题证据——当前有听清的题，
    /// 且这份答案出题时记的就是它，或快答真的用到了这句（双方都没有题不算同题）（五审 M08）
    private var sheetProvablyAnswersQuestion: Bool {
        guard currentSheetAnswersQuestion, let sheet = activeSheet,
              let cur = episode.current, !cur.text.isEmpty else { return false }
        if let key = sheetQuestions[sheet.at]?.key { return key == cur.key }
        return answerUsed(sheet.at, key: cur.key)
    }

    /// 把当前这份答案就地升级成点名答案：记名、补跑深想（只一次），不重答
    private func upgradeSheetToCall(name: String) {
        guard let sheet = activeSheet else { return }
        callNameByAt[sheet.at] = name
        if !sheet.isNameCall { activeSheet?.isNameCall = true }
        // 升级成点名：意图一起改，之后失败重试也按点名（深想、记名）
        activeSheet?.allowDeep = true
        activeSheet?.callName = name
        markCalled(at: sheet.at, name: name)
        if isAsking {
            // 还在出的快答（含正在生成的备答）不打断：出完且成功才深想，出错则不深想
            askDeep = true
            askKind = .rollcall
        } else if let latest = activeSheet {
            maybeStartDeep(latest)
        }
    }

    private func handleCallWhileOpen(hit: String) -> Bool {
        guard modal == .answer, let sheet = activeSheet, !sheet.isHistory, sheet.kind == .answer, !sheet.isError
        else { return false }
        if !questionMovedOn(sheet) {
            // 已取消、半截的页不算可用答案：照常点名作答
            guard callCanBeHandledInPlace else { return false }
            let now = Date()
            if callHapticEnabled && now.timeIntervalSince(lastCallHapticAt) >= 4 {
                Haptics.warning()
            }
            lastCallHapticAt = now
            // 记成点名答案（同一条记录，不另记一次问答）
            upgradeSheetToCall(name: hit)
            appendLog(event: "call_same(at_ms=\(nowMs()))")
            return true
        }
        guard let cur = episode.current, !cur.text.isEmpty else {
            // 老师改了题、新题还没听清：琥珀条照常，第一次听清新题时绑定
            callWhileOpen = (hit, "", sheet.at, Date())
            callWhileOpenHit = nameHits
            return true
        }
        if callHapticEnabled { Haptics.warning() }
        lastCallHapticAt = Date()
        callWhileOpen = (hit, cur.key, sheet.at, Date())
        callWhileOpenHit = nameHits
        if preJob?.questionKey != cur.key || preJob?.error != nil {
            _ = startPre(key: cur.key, sentence: cur.text, allowWhileAsking: true)
        }
        appendLog(event: "call_new(at_ms=\(nowMs()))")
        return true
    }

    /// 已记下的那条问答补上点名
    private func markCalled(at: Date, name: String) {
        guard var s = session, let i = s.marks.lastIndex(where: { $0.at == at && $0.kind == "answer" }),
              (s.marks[i].name ?? "").isEmpty else { return }
        s.marks[i].name = name
        session = s
        store.save(s)
    }

    /// 答案页开着时被点了新题，学生先关了页、再点课堂里的点名提醒：接管后台备好的新题，不另发请求
    /// 主按钮、预览卡、点名提醒、切换都先走这里：已有同一题目版本的答案就直接展示或就地升级成点名，
    /// 只有确实没有可用任务才提交（有备答就接管）（F10）
    func answerPendingCall() -> Bool {
        expirePendingCall()
        guard let call = livePendingCall, episode.current?.text.isEmpty == false else { return false }
        callWhileOpen = nil
        if currentSheetAnswersQuestion {
            upgradeSheetToCall(name: call.name)
            modal = .answer
            appendLog(event: "call_takeover(at_ms=\(nowMs()))")
            return true
        }
        if isAsking { cancelActiveAsk() }
        modal = .answer
        ask(more: 0, why: "换题", fresh: false, callName: call.name, playHaptic: false)
        return true
    }

    /// 点名时新题还没听清、还在等（空键未超时）
    var pendingCallWaitingQuestion: Bool {
        guard let call = livePendingCall else { return false }
        return call.key.isEmpty || (episode.current?.text.isEmpty ?? true)
    }

    /// 待切换的点名新题的准备情况（点名提醒条用）
    var pendingCallState: RollcallAnswerState? {
        guard let call = livePendingCall else { return nil }
        // 点名时新题还没听清（空键、未超时）：明确是等待态，不拿无关旧答案的就绪状态兜底（B03）
        guard !call.key.isEmpty, let cur = episode.current, !cur.text.isEmpty else { return .preparing }
        guard let job = preJob, job.questionKey == cur.key else { return .preparing }
        if job.error != nil { return .failed }
        return job.done ? .ready : .preparing
    }

    /// 答案作废：记下作废时刻，以及引起作废的明确更正句（改题计时的起点，视图读取时不生成时间）。
    /// 换链撤回、拍屏失效等没有具体字幕的，keys 为空；之后老师明确更正是另一个事件，重新计时（F07）
    private func markInvalid(_ at: Date, key: String? = nil) {
        guard invalidatedAnswers.insert(at).inserted else { return }
        if retitleByAt[at] == nil { retitleByAt[at] = (Date(), episode.corrections, key.map { [$0] } ?? []) }
    }

    /// 改题计时：按答案和“这次改题”的事件记，不管当前显示哪一页（看旧课、刚讲了啥时也照记）。
    /// 同一字幕的中间帧去重；另一句明确更正重新计时；听清新题就清掉。影片、音乐等排除的句子不算更正
    private func noteRetitle(key: String, text: String, excluded: Bool) {
        let cue = !excluded && !text.isEmpty && PreValidity.isCorrectionCue(text)
        for (at, rec) in sheetQuestions {
            // 没有当前题可作废（比如重答后），答案出来后的新句子里又说“说错了、改一下”：这份答案作废
            if cue, episode.current == nil, rec.key == nil, !answerUsed(at, key: key) {
                markInvalid(at, key: key)
            }
            guard questionMovedOn(at: at), episode.current?.text.isEmpty ?? true else {
                if retitleByAt[at] != nil { retitleByAt[at] = nil }
                continue
            }
            if let r = retitleByAt[at], r.corrections == episode.corrections {
                if cue, !r.keys.contains(key) {
                    // 第 0 秒“刚才说错了”（或换链撤回、没有具体句子），第 4 秒又“我再更正一下”：
                    // 是另一个事件，从第二次重新计 5 秒；同一句的中间帧不重计
                    retitleByAt[at] = (Date(), r.corrections, r.keys.union([key]))
                }
            } else {
                // keys 只记已经算过一次“明确更正”的句子：普通句子的中间帧不占位，
                // 否则同一句后来说出“刚才说错了”就不会重新计时
                retitleByAt[at] = (Date(), episode.corrections, cue ? [key] : [])
            }
        }
    }

    /// 点名时新题还没听清：第一次听清就绑定到那道题，以后普通换题不再显示“又点到你”
    private func bindPendingCall() {
        guard let call = callWhileOpen, call.key.isEmpty, let cur = episode.current, !cur.text.isEmpty else { return }
        // 超时后才听清新题（暂停期间、或先于下一拍计时器）：同样作废并通知界面撤提醒（五审 M09）
        if expirePendingCall() { return }
        callWhileOpen = (call.name, cur.key, call.sheetAt, call.at)
    }

    /// 空键点名等新题超时：作废，记下是哪一次点名（只撤那一次的提醒），通知界面。
    /// 计时器、绑定、点击提醒、主按钮都走这里（五审 M09）。返回 true 表示刚作废
    /// 点名提醒被点时先查是否已超时（别的文件里的界面入口用）
    func expirePendingCallOnTap() -> Bool { expirePendingCall() }

    @discardableResult
    private func expirePendingCall() -> Bool {
        guard let call = callWhileOpen, call.key.isEmpty,
              Date().timeIntervalSince(call.at) >= Self.pendingCallBindSec else { return false }
        callWhileOpen = nil
        expiredCallHit = callWhileOpenHit
        expiredCalls += 1
        appendLog(event: "call_expired(hit=\(callWhileOpenHit))")
        return true
    }

    /// 还有效的待处理点名：题目已绑定且就是当前题；空键的还在等新题、没超时
    private var livePendingCall: (name: String, key: String, sheetAt: Date, at: Date)? {
        guard let call = callWhileOpen else { return nil }
        if call.key.isEmpty { return Date().timeIntervalSince(call.at) < Self.pendingCallBindSec ? call : nil }
        guard let cur = episode.current, !cur.text.isEmpty, call.key == cur.key else { return nil }
        return call
    }

    // MARK: - 滚动提纲（每 3 分钟）

    /// 正在生成的提纲请求：下课时交给课末补记接着用
    struct OutlineFlight {
        let sessionId: String
        let old: SessionOutline?
        /// 实际发出的那几句（正文快照）
        let batch: OutlineBatch
        /// 顺带发出的更正
        let fixes: [OutlineFix]
        /// 模型输出；失败、中断、没正常结束都是空
        let fetch: Task<String, Never>
    }
    private var outlineFlight: OutlineFlight?

    struct FinalOutlineJob {
        let sessionId: String
        let subject: String
        let old: SessionOutline?
        /// 下课那一刻还没整理的句子；最后一句还没定稿也算进去
        let pending: [String: OutlineLine]
        /// 下课那一刻还有效的定稿待整理（不含补进来的未定稿末句）：在途那次提纲按它校验，
        /// 退回中间稿的句子即使正文一样也不能让旧结果通过
        let finPending: [String: OutlineLine]
        /// 要不要启动补记任务（接在途结果，或允许新发且有东西可补）。不能也照样把剩余正文和未完成标记存下
        let canFetch: Bool
        /// 允许新发补记请求：中转支持提纲，且下课时没有明确离线（B06）。在途那次的结果不受它限制
        let allowNew: Bool
        /// 本节流水有缺口、按字幕补过：提纲一直标“部分未整理”（F12）
        let gapped: Bool
        /// 还没改进提纲的更正：补记请求顺带；补完还剩着就在提纲页总体提示
        let fixes: [OutlineFix]
        /// 下课时这些句子现在的说法（更正、在途请求带的更正都算）：结算时按它重建（六审 01）
        let fixNow: [String: String]
        let latestMergedAtMs: Int64?
        let t0Ms: Int64
        let focus: Bool
        let flight: OutlineFlight?
        let url: String
        let pass: String
    }

    /// 下课前取下还没并进提纲的字幕；正在生成的那次提纲一并交过去。什么新内容都没有就不补
    private func finalOutlineJob(flight: OutlineFlight?) -> FinalOutlineJob? {
        guard let s = session else { return nil }
        let old = s.outline
        // 能不能联网补记另算；离线恢复后直接下课也要先把剩余正文存下（网络请求 0 次）
        let usable = health.outline ? flight.flatMap { $0.sessionId == s.id && Self.sameOutlineBody($0.old, old) ? $0 : nil } : nil
        // 支持提纲不等于当前联网：下课前明确收到离线就不新发，只存本地快照（B06）。
        // 先暂停再下课时字幕连接已是 stopped，按设备网络的最后可靠状态判断（五审 S04）
        let allowNew = health.outline && linkState != .offline && !NetReach.shared.offline
        let t0Ms = Int64((s.startedAt.timeIntervalSince1970 * 1000).rounded())
        var pending = outlinePending
        for (key, index) in sentenceIndexByKey where sentences.indices.contains(index) && !outlineMerged.contains(key) {
            let line = sentences[index]
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            // 退回中间稿的分片句：只补还没发过的部分，不把已并入的前缀再发一遍（F13）
            let rest = outlineRemaining(key: key, text: text)
            if !line.fin, !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, pending[key] == nil {
                pending[key] = OutlineLine(key: key, seq: line.seq, atMs: line.atMs, text: rest, movie: line.movie)
            }
        }
        // 短结论也补：按去掉前缀后的字数算，不受分钟数字位数影响
        let rest = outlineBatch(pending: Array(pending.values), t0Ms: t0Ms, newestFirst: false)
        var fixNow: [String: String] = [:]
        for key in Set(outlineFixes.keys).union((usable?.fixes ?? []).map(\.key)) {
            if let text = outlineFixes[key]?.new ?? outlineMergedText[key]?.text { fixNow[key] = text }
        }
        // 五审 M12：只剩更正（或要把存着的更正清掉）也要出 job，下课时同步更正集合；这时请求数为 0
        guard usable != nil || !pending.isEmpty || outlineFixList != nil || old?.fixes != nil else { return nil }
        return FinalOutlineJob(sessionId: s.id, subject: s.title, old: old, pending: pending, finPending: outlinePending,
                               canFetch: usable != nil || (allowNew && rest.content >= 1),
                               allowNew: allowNew, gapped: outlineGapped, fixes: outlineFixList ?? [],
                               fixNow: fixNow,
                               latestMergedAtMs: outlineLatestMergedAtMs, t0Ms: t0Ms,
                               focus: textFocusEnabled, flight: usable, url: settings.url, pass: settings.pass)
    }

    /// 课末补记的提纲状态：剩下的正文随提纲一起存。done=false 是还在补（有剩余就标“部分未整理”，
    /// 中途退出也看得到）；done=true 是补完或放弃，剩不到 2 个字就不标
    static func finalOutlineSnapshot(outline: SessionOutline?, pending: [String: OutlineLine], done: Bool,
                                     gapped: Bool = false, fixes: [OutlineFix] = []) -> SessionOutline? {
        let left = pending.values.sorted { ($0.atMs, $0.seq) < ($1.atMs, $1.seq) }
        // 剩一个有意义的字也算没整理完；只有单独的语气词（嗯、啊、哦）不算
        let content = left.reduce(0) { $0 + outlineMeaningful($1.text) }
        // 流水缺口按字幕补过的：补完也不能声称完整
        let partial = gapped || (done ? content >= 1 : !left.isEmpty)
        if var o = outline {
            o.pending = left.isEmpty ? nil : left
            o.partial = partial ? true : nil
            o.fixes = fixes.isEmpty ? nil : fixes
            return o
        }
        // 一份提纲都没出来：也记下没整理的内容
        return partial ? SessionOutline(text: "", at: Date(timeIntervalSince1970: 0), upto: 0,
                                        pending: left, partial: true) : nil
    }

    /// 下课后补最后一段提纲：先等正在生成的那次，再按时间顺序把剩下的分批补上（最多 3 次）。
    /// 发出后又被修订的句子使整份结果作废。每批成功就写盘（剩余正文和未完成标记一起），中途退出不丢进度；
    /// 补不完、失败就留着待整理并标“部分未整理”。只改本机这节课的提纲；期间提纲被别处改过就放弃
    private func runFinalOutline(_ job: FinalOutlineJob, onDisk: SessionOutline?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            var outline = job.old
            var pending = job.pending
            var latest = job.latestMergedAtMs
            var disk = onDisk
            var fixMap = Dictionary(job.fixes.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
            func fixList() -> [OutlineFix] { fixMap.values.sorted { ($0.atMs, $0.key) < ($1.atMs, $1.key) } }
            // 补记成功后按下课时的说法结算（和实时同一规则，取舍 T01、六审 01）
            func settle(_ sent: [OutlineFix], _ text: String) {
                Self.settleOutlineFixes(sent, outline: text, now: job.fixNow, fixes: &fixMap)
            }
            // 新版编译器不把闭包里的局部函数当成主线程隔离：显式标上（存盘、刷新列表都要在主线程）
            @MainActor func persist(done: Bool) -> Bool {
                let next = Self.finalOutlineSnapshot(outline: outline, pending: pending, done: done, gapped: job.gapped,
                                                     fixes: fixList())
                guard next != disk else { return true }
                guard var saved = self.store.loadAll().first(where: { $0.id == job.sessionId }),
                      saved.ended, saved.outline == disk
                else { return false }
                saved.outline = next
                guard self.store.save(saved) else { return false }
                disk = next
                self.reloadHistory()
                return true
            }
            func commit(_ batch: OutlineBatch, _ text: String, against: [String: OutlineLine]? = nil) -> Bool {
                guard outlineBatchValid(pending: against ?? pending, sent: batch) else { return false }
                for line in outlineCommit(pending: &pending, sent: batch) {
                    latest = max(latest ?? line.atMs, line.atMs)
                }
                let upto = max(outline?.upto ?? 0, batch.lines.map(\.seq).max() ?? 0)
                outline = SessionOutline(text: text, at: Date(), upto: upto, latestMergedAtMs: latest)
                return true
            }
            if let flight = job.flight {
                let out = await flight.fetch.value
                if !out.isEmpty, let parsed = parseOutline(out), commit(flight.batch, parsed.text, against: job.finPending) {
                    settle(flight.fixes, parsed.text)
                    guard persist(done: false) else { return }
                }
            }
            for _ in 0..<(job.allowNew ? 3 : 0) {
                // 每批新发前再查网络：断了就停，剩下的留着待整理（在途那次的结果照常接收）（五审 S04）
                if NetReach.shared.offline { break }
                // 更正顺带在补记请求里（只剩更正、没有新字幕时不为它单独发）
                let sendFixes = Self.pickOutlineFixes(fixList(), t0Ms: job.t0Ms)
                let fixText = outlineFixText(sendFixes, t0Ms: job.t0Ms)
                let batch = outlineBatch(pending: Array(pending.values), t0Ms: job.t0Ms, newestFirst: false,
                                         latestMergedAtMs: latest,
                                         maxChars: ClassroomConstants.outlineFeedMaxChars
                                             - (fixText.isEmpty ? 0 : fixText.unicodeScalars.count + 1))
                guard !batch.lines.isEmpty, batch.content >= 1 else { break }
                let body = AskBody.outline(subject: job.subject, oldOutline: outline?.text ?? "",
                                           tail: fixText.isEmpty ? batch.text : fixText + "\n" + batch.text,
                                           movie: batch.movie, focus: job.focus ? [:] : nil)
                guard let out = await self.fetchOutline(body, url: job.url, pass: job.pass),
                      let parsed = parseOutline(out), commit(batch, parsed.text) else { break }
                settle(sendFixes, parsed.text)
                guard persist(done: false) else { return }
            }
            _ = persist(done: true)
        }
    }

    /// 要一次提纲。出错、中断、没收到结束标记都算失败，不用半截提纲覆盖旧的
    private func fetchOutline(_ body: AskBody, url: String, pass: String) async -> String? {
        var out = ""
        var ended = false
        var failed = false
        do {
            try await askClient.streamAsk(baseURL: url, pass: pass, body: body) { ev in
                switch ev {
                case .delta(let piece):
                    await MainActor.run { out += piece }
                case .done:
                    await MainActor.run { ended = true }
                case .error:
                    await MainActor.run { failed = true }
                default:
                    break
                }
            }
        } catch {
            return nil
        }
        return ended && !failed && !out.isEmpty ? out : nil
    }

    private func runOutlineIfNeeded() {
        guard isRunning, !isPaused, outlineTask == nil, health.outline, let s = session else { return }
        let old = s.outline
        let t0Ms = Int64((s.startedAt.timeIntervalSince1970 * 1000).rounded())
        // 上课中优先最新：超长时最早的几句留在待整理里，下课再按时间补
        // 五审 M14：先按纯新字幕判断要不要发（门槛不受更正影响），再给更正留位置；
        // 带上更正后正文不够门槛，这次就不带更正
        let plain = outlineBatch(pending: Array(outlinePending.values), t0Ms: t0Ms, newestFirst: true,
                                 latestMergedAtMs: outlineLatestMergedAtMs)
        // 门槛按正文字数（不含插补说明、前缀、换行），传输预算仍按完整标量算（B05）
        // 原来按含前缀的 40 字；一句 “[12] ” 前缀约 5 字、标点约一成，正文 30 字与原灵敏度相当
        guard plain.content >= 30 else { return }
        let wanted = outlineFixesToSend()
        let wantedText = outlineFixText(wanted, t0Ms: t0Ms)
        let withFixes = wantedText.isEmpty ? plain : outlineBatch(
            pending: Array(outlinePending.values), t0Ms: t0Ms, newestFirst: true,
            latestMergedAtMs: outlineLatestMergedAtMs,
            maxChars: ClassroomConstants.outlineFeedMaxChars - wantedText.unicodeScalars.count - 1)
        let keepFixes = withFixes.content >= 30
        let fixes = keepFixes ? wanted : []
        let fixText = keepFixes ? wantedText : ""
        let batch = keepFixes ? withFixes : plain

        // 相同输入最多在下个周期重试一次。新字幕或修订后的定稿可重新合并。
        let retry = lastOutlineAttempt?.feed == batch
        if retry && lastOutlineAttempt?.retried == true { return }
        lastOutlineAttempt = (batch, retry)
        let sessionId = s.id
        let body = AskBody.outline(
            subject: s.title,
            oldOutline: old?.text ?? "",
            // 更正只顺带在本来就要发的请求里（门槛按新字幕算），不为它单独多发
            tail: fixText.isEmpty ? batch.text : fixText + "\n" + batch.text,
            movie: batch.movie,
            focus: textFocusEnabled ? [:] : nil
        )

        let url = settings.url, pass = settings.pass
        let fetch = Task { [weak self] () -> String in
            guard let self else { return "" }
            return await self.fetchOutline(body, url: url, pass: pass) ?? ""
        }
        outlineFlight = OutlineFlight(sessionId: sessionId, old: old, batch: batch, fixes: fixes, fetch: fetch)
        outlineTask = Task { [weak self] in
            guard !Task.isCancelled, let self else { return }
            // 暂停或换课同步清除任务。旧请求的收尾不能清除继续上课后的新请求。
            defer { if !Task.isCancelled { self.outlineTask = nil; self.outlineFlight = nil } }
            // 取消这个任务不会取消 fetch：下课时请求交给课末补记；暂停时另行取消 fetch
            let out = await fetch.value
            // 失败时保留旧提纲和待整理的字幕，由下一个周期决定是否重试。
            // 发出后被修订、撤回的句子不记为已整理（commitOutline 按正文核对），下一批再并
            guard !Task.isCancelled, self.isRunning, !self.isPaused, !out.isEmpty,
                  let parsed = parseOutline(out),
                  var current = self.session,
                  current.id == sessionId, Self.sameOutlineBody(current.outline, old)
            else { return }
            // 发出的句子有被撤回、改写或退回中间稿的：整份提纲是按旧输入写的，不写入、不推进 upto，
            // 保留上一份有效提纲和待整理，下个周期按新正文重来
            guard outlineBatchValid(pending: self.outlinePending, sent: batch) else {
                self.lastOutlineAttempt = nil
                return
            }
            // 先在副本上试算，正文、剩余待整理、流水序号一起存盘；存不上就退回原状、下个周期再试，不记“已整理”
            let snap = (self.outlinePending, self.outlineMerged, self.outlineLatestMergedAtMs, self.outlinePartialOf)
            let fixSnap = (self.outlineFixes, self.outlineMergedText)
            let entries = self.commitOutline(batch)
            self.commitOutlineFixes(fixes, outline: parsed.text)
            let upto = max(old?.upto ?? 0, batch.lines.map(\.seq).max() ?? 0)
            let left = self.outlinePending.values.sorted { ($0.atMs, $0.seq) < ($1.atMs, $1.seq) }
            current.outline = SessionOutline(text: parsed.text, at: Date(), upto: upto, pending: left,
                                             partial: self.outlineGapped ? true : nil,
                                             journalSeq: self.outlineJournalSeq,
                                             latestMergedAtMs: self.outlineLatestMergedAtMs,
                                             fixes: self.outlineFixList)
            guard self.store.save(current) else {
                (self.outlinePending, self.outlineMerged, self.outlineLatestMergedAtMs, self.outlinePartialOf) = snap
                (self.outlineFixes, self.outlineMergedText) = fixSnap
                self.lastOutlineAttempt = nil
                self.appendLog(event: "outline_save_failed")
                return
            }
            if old?.text != parsed.text { self.dropPre() }
            self.lastOutlineAttempt = nil
            self.session = current
            self.updateNowTopic(from: parsed.text)
            // 快照已含这次结果；流水在快照序号之后，重放时只是重复删除，不会漏
            self.journalOutline(entries)
        }
    }

    // MARK: - 请求体构造与 409 补传资料

    /// 只看当前原题、最新的可信定稿。前文或课件资料里的旧指代不能触发附图。
    private func screenReference(atMs: Int64) -> (anchor: String?, latest: String?, seq: Int?)? {
        let anchor = episode.current.flatMap { $0.evidence[$0.key] }
        var latest: TranscriptSentence?
        if let index = sentences.lastIndex(where: { !$0.text.isEmpty }),
           sentenceIndexByKey.contains(where: { $0.value == index && $0.key.hasPrefix(captionPrefix(gen: nameGeneration)) }) {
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

    private func photoIsCurrent(_ photo: PreparedPhoto) -> Bool { photoUnusable(photo) == nil }

    private func photoUnusable(_ photo: PreparedPhoto) -> AnswerPhotoPolicy.Unusable? {
        guard photo.created.duration(to: ContinuousClock().now) < .seconds(600) else { return .expired }
        return photo.policy.unusableReason(in: photoScope, now: Date(), question: episode.current?.key)
    }

    private func validPhoto(for use: PhotoUse) -> PreparedPhoto? {
        guard let photo = answerPhoto, photo.id == use.id else { return nil }
        guard photoIsCurrent(photo) else {
            discardAnswerPhoto(questionChanged: photoUnusable(photo) == .question)
            return nil
        }
        return photo
    }

    private func bindAnswerPhoto(atMs: Int64, used: Set<Int>, evidence: PreValidity) -> PhotoUse? {
        guard let photo = answerPhoto else { return nil }
        guard photoIsCurrent(photo) else { discardAnswerPhoto(questionChanged: photoUnusable(photo) == .question); return nil }
        guard let cue = screenReference(atMs: atMs) else { return nil }
        let latest = cue.seq.flatMap { used.contains($0) ? cue.latest : nil }
        guard photo.policy.bind(in: photoScope, now: Date(), question: episode.current?.key,
                                anchor: cue.anchor, latest: latest, latestSeq: cue.seq,
                                evidence: evidence) else { return nil }
        return PhotoUse(photo)
    }

    /// 只撤销带这张图的请求，不删除课程原件和既有问答，也不自动重发。
    /// questionChanged：老师改了题让照片失效（走改题等待或切题）；否则是过期、撤权（提示重拍或按原字幕重试）。
    /// 撤图和取消发图任务立即执行；在出的答案原地标明，保留答案身份、已收到的文字、题目记录和冻结请求
    private func discardAnswerPhoto(questionChanged: Bool = false) {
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
            let at = activeSheet?.at
            cancelActiveAsk()
            chain = []
            if questionChanged, let at { markInvalid(at) }
            let noText = activeSheet?.answer.answer.isEmpty ?? true
            if noText {
                activeSheet?.isError = true
            } else {
                // 已收到半截：保留文字，明确标“中断，未完成”，不能看起来像完整答案，也不能被播报
                activeSheet?.unfinished = true
                activeSheet?.interrupted = true
            }
            activeSheet?.status = questionChanged ? (noText ? "题目已变更，请重新提问" : "题目已变更 · 中断，未完成")
                                                  : (noText ? "拍屏已失效，可重拍后再问，或按原字幕重试"
                                                            : "拍屏已失效 · 中断，未完成")
        }
    }

    private func makeAnswerBody(more: Int, pre: Bool) -> AskBody {
        let atMs = nowMs()
        let (body, used) = answerRequest(more: more, pre: pre, atMs: atMs)
        lastAnswerTexts = usedTexts(used)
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
        // 跨节：老师提到上节课、对比两段，或上一节末尾放过片，快答才带一小段上一节提纲
        let prevText = previousOutlineText() ?? ""
        let clueQuery = (question?.text ?? "") + " " + String(tx.tail.suffix(120))
        let clue = !prevText.isEmpty && wantsPreviousClue(question: clueQuery, previousOutline: prevText)
            ? previousClue(prevText) : nil
        let body = AskBody.answer(
            subject: subject,
            front: tx.front,
            tail: tx.tail,
            notesHash: hashOK ? notesSync.activeHash : nil,
            notes: hashOK ? nil : fallbackNotes,
            recent: formattedRecentRecap(),
            outline: ol,
            pre: pre,
            focus: tx.focus,
            prevOutline: clue
        )
        lastWindowPieces = tx.evidenceTexts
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
            // 所有经这里的请求（快答、备答、锁屏、追问、回顾、深想）都要收到结束事件且中途没有出错事件才算成功：
            // 中转出错后仍会补发结束事件；半截快答不能记成功、当备答，也不能触发深想。
            var sawDone = false
            var upstreamErr: String?
            try await askClient.streamAsk(baseURL: baseURL, pass: pass, body: b) { ev in
                let failed = await MainActor.run { () -> Bool in
                    switch ev {
                    case .done: sawDone = true
                    case .error(let msg, _, _): if upstreamErr == nil { upstreamErr = msg }
                    default: break
                    }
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
            if let upstreamErr { throw AskHTTPError(status: 500, message: upstreamErr) }
            if !sawDone { throw AskHTTPError(status: 0, message: "云端回复中断，稍后再试") }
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
        let name = name ?? (kind == "answer" ? callNameByAt[t0] : nil)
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
        outlinePending = [:]
        outlineMerged = []
        outlineMergedText = [:]
        outlineFixes = [:]
        outlineLatestMergedAtMs = nil
        outlinePartialOf = [:]
        outlineJournalSeq = 0
        outlineGapped = false
        callWhileOpen = nil
        retitleByAt = [:]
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
        audioInterrupted = false
    }

    private func startTimers() {
        stopTimers()

        let tick = DispatchSource.makeTimerSource(queue: .main)
        tick.schedule(deadline: .now() + 1, repeating: 1)
        tick.setEventHandler { [weak self] in
            guard let self, self.isRunning, !self.isPaused else { return }
            if self.episode.expire(atMs: self.nowMs()) { self.dropPre() }
            if let photo = self.answerPhoto, let reason = self.photoUnusable(photo) {
                self.discardAnswerPhoto(questionChanged: reason == .question)
            }
            // 空键点名等新题超时：作废，并通知界面撤掉对应的点名提醒（B03、五审 M09）
            self.expirePendingCall()
            if let since = self.calledPreviewAt, Date().timeIntervalSince(since) >= 60 {
                self.calledPreviewAt = nil
                self.refreshRoundPreview()
            }
            if self.preJob != nil { _ = self.isPreUsable() }
            if let s = self.session, !self.audioInterrupted {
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
