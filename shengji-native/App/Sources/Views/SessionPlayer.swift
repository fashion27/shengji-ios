import AVFoundation
import AVKit
import SJCore
import SwiftUI

// 设计稿 7 顶部的内嵌播放器。
// 波形（课间几乎是平的）、已播部分蓝色、播放指针；下面标出被点名（橙色举手）和照片（灰点）的位置；
// 当前时间 / 剩余时间；1×、后退 15 秒、播放、前进 15 秒、输出设备。
// 课堂录音优先：开课 / 继续上课前收到 sjStopPlayback 立即暂停；录音中只允许从耳机播放，
// 耳机一断开就暂停；仅录音模式（.record）下不能回放；录音中绝不改动音频会话。

@MainActor
final class SessionPlayer: ObservableObject {
    /// 录音期间不能播放的原因
    /// 一台还没确认是耳机的蓝牙输出
    struct BluetoothOutput: Equatable {
        let uid: String
        let name: String
    }

    enum Block: Equatable {
        case none
        /// 正在准备开课或恢复录音：一律不播
        case preparing
        case needHeadphones
        case recordOnly
        /// 蓝牙设备分不清是耳机还是音箱，用户逐台确认过才放行
        case confirmBluetooth(BluetoothOutput)
    }

    @Published private(set) var duration: Double = 0
    @Published private(set) var current: Double = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var rate: Float = 1
    @Published private(set) var levels: [Float] = []
    @Published private(set) var headphonesConnected = false
    @Published private(set) var isLoading = false
    @Published private(set) var loadFailed = false
    /// 读不出来、被跳过的录音段数
    @Published private(set) var missingParts = 0
    /// 正在录音（含准备中、恢复中），由详情页同步进来
    @Published private(set) var recording = false
    /// 录音用的是 .record，系统不出声
    @Published private(set) var recordOnly = false
    /// 正在准备开课或恢复录音
    @Published private(set) var preparing = false
    /// 当前蓝牙输出里还没确认过是耳机的设备名
    @Published private(set) var unconfirmedBluetooth: BluetoothOutput?
    /// 读不出来、没拼进播放器的录音文件名；提纲和问答定位要跳过它们
    @Published private(set) var skippedFiles: Set<String> = []

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var routeObserver: NSObjectProtocol?
    private var stopObserver: NSObjectProtocol?
    private var loadedFor: String?
    private var loadToken = 0
    private var waveTask: Task<[Float]?, Never>?
    private var loadTask: Task<Void, Never>?
    private var pendingSeek: Double?
    private let defaults = UserDefaults.standard
    private static let confirmedKey = "player.confirmedHeadphoneUIDs"

    static let barCount = 96
    static let rates: [Float] = [1, 1.25, 1.5, 2]

    init() {
        updateRoute()
        // 路由变化由系统在后台线程发出，这里切回主线程处理
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            MainActor.assumeIsolated { self?.handleRouteChange(reasonRaw: raw) }
        }
        // 开课广播在主线程发出；queue 为 nil 时同步执行，发送方返回前这里已经暂停
        stopObserver = NotificationCenter.default.addObserver(
            forName: .sjStopPlayback, object: nil, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pause()
                // 开课后不再解码旧课录音，免得和收音、实时处理抢资源
                self?.waveTask?.cancel()
            }
        }
    }

    deinit {
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        if let stopObserver { NotificationCenter.default.removeObserver(stopObserver) }
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        player?.pause()
        waveTask?.cancel()
        loadTask?.cancel()
    }

    // MARK: 加载

    /// 开始加载这节课。加载在播放器自己的任务里跑，不随页面的 .task 取消：
    /// 进出子页时同一节课不会被打断，也不会出现「旧任务取消、新任务又以为已在加载」的空窗
    func load(sessionId: String, urls: [URL]) {
        guard loadedFor != sessionId else { return }
        // 换课前在提纲里点过的位置仍要跳过去
        let keepSeek = pendingSeek
        unload()
        pendingSeek = keepSeek
        loadedFor = sessionId
        loadToken &+= 1
        let token = loadToken
        isLoading = true
        // 拼接录音时不持有播放器：退出详情页后播放器立即释放（释放时取消这个任务）
        loadTask = Task { [weak self] in
            let built = await SessionPlayer.compose(urls: urls)
            guard !Task.isCancelled, let self, token == self.loadToken else { return }
            self.apply(built, sessionId: sessionId, urls: urls, token: token)
        }
    }

    private struct Composed {
        let composition: AVMutableComposition
        let cursor: CMTime
        let skipped: Set<String>
    }

    /// 把各段录音按顺序拼起来；读不出的段记下文件名后跳过。被取消就返回 nil
    private static func compose(urls: [URL]) async -> Composed? {
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            return Composed(composition: composition, cursor: .zero, skipped: [])
        }
        var cursor = CMTime.zero
        var skipped: Set<String> = []
        for url in urls {
            if Task.isCancelled { return nil }
            let asset = AVURLAsset(url: url)
            guard let src = try? await asset.loadTracks(withMediaType: .audio).first,
                  let range = try? await src.load(.timeRange) else {
                if Task.isCancelled { return nil }
                skipped.insert(url.lastPathComponent)
                continue
            }
            do {
                try track.insertTimeRange(range, of: src, at: cursor)
                cursor = cursor + range.duration   // 只有插入成功才推进，时长和声音才对得上
            } catch {
                skipped.insert(url.lastPathComponent)
            }
        }
        return Composed(composition: composition, cursor: cursor, skipped: skipped)
    }

    private func apply(_ built: Composed?, sessionId: String, urls: [URL], token: Int) {
        guard let built else { return }
        let composition = built.composition
        let cursor = built.cursor
        let skipped = built.skipped

        missingParts = skipped.count
        skippedFiles = skipped
        let seconds = cursor.seconds.isFinite ? cursor.seconds : 0
        guard seconds > 0 else {
            finishFailed(token)
            return
        }
        duration = seconds

        let p = AVPlayer(playerItem: AVPlayerItem(asset: composition))
        timeObserver = p.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.current = t.seconds.isFinite ? t.seconds : 0
                self.isPlaying = self.player?.timeControlStatus == .playing
            }
        }
        player = p
        isLoading = false
        if let target = pendingSeek {
            pendingSeek = nil
            seek(to: target)
        }

        // 波形：录音中没有缓存就先不算，免得和收音抢资源
        let allowCompute = !recording && !preparing
        let bars = Self.barCount
        let task = Task.detached(priority: .utility) {
            SessionPlayer.waveform(sessionId: sessionId, urls: urls, bars: bars, allowCompute: allowCompute)
        }
        waveTask = task
        // 等波形时只弱引用播放器：退出详情页后播放器可以立即释放（释放时会取消解码）
        Task { [weak self] in
            let result = await task.value
            guard let self, token == self.loadToken, let result else { return }
            self.levels = result
        }
    }

    /// 读取失败后点「重新加载」
    func reload(sessionId: String, urls: [URL]) {
        loadedFor = nil
        load(sessionId: sessionId, urls: urls)
    }

    /// 彻底释放：离开详情页、删除这节课时调用
    func unload() {
        pause()
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        player = nil
        loadedFor = nil
        loadToken &+= 1
        loadTask?.cancel()
        loadTask = nil
        waveTask?.cancel()
        waveTask = nil
        pendingSeek = nil
        skippedFiles = []
        duration = 0
        current = 0
        levels = []
        missingParts = 0
        loadFailed = false
        isLoading = false
    }

    private func finishFailed(_ token: Int) {
        guard token == loadToken else { return }
        isLoading = false
        loadFailed = true
    }

    // MARK: 播放

    /// 录音状态变化时由详情页调用；录音中不满足条件就立即暂停
    func setRecording(_ recording: Bool, recordOnly: Bool, preparing: Bool) {
        self.recording = recording
        self.recordOnly = recordOnly
        self.preparing = preparing
        if recording || preparing { waveTask?.cancel() }
        if isPlaying && block != .none { pause() }
    }

    var block: Block {
        if preparing { return .preparing }
        guard recording else { return .none }
        if recordOnly { return .recordOnly }
        if headphonesConnected { return .none }
        if let device = unconfirmedBluetooth { return .confirmBluetooth(device) }
        return .needHeadphones
    }

    /// 用户确认提示里那一台是耳机。只记这一台，且确认时它必须还在当前输出里；
    /// 同时连着别的蓝牙设备时，会接着逐台提示
    func confirmBluetoothHeadphones(_ device: BluetoothOutput) {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        guard outputs.contains(where: { $0.uid == device.uid && Self.bluetoothPorts.contains($0.portType) }) else {
            updateRoute()
            return
        }
        var uids = Set(defaults.stringArray(forKey: Self.confirmedKey) ?? [])
        uids.insert(device.uid)
        defaults.set(Array(uids), forKey: Self.confirmedKey)
        updateRoute()
    }

    var canPlay: Bool { player != nil && block == .none }

    func togglePlay() {
        guard let player else { return }
        if isPlaying {
            pause()
            return
        }
        guard block == .none else { return }
        if !recording && !preparing {
            // 没在录音时才切到播放模式；录音时沿用录音的会话，声音只走耳机
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try? AVAudioSession.sharedInstance().setActive(true)
        }
        if duration > 0, current >= duration - 0.5 { seek(to: 0) }
        player.playImmediately(atRate: rate)
        isPlaying = true
    }

    func pause() {
        player?.pause()
        isPlaying = false
    }

    /// 播放器还没准备好时先记下目标，加载完再跳
    func seek(to seconds: Double) {
        guard let player else {
            pendingSeek = max(0, seconds)
            return
        }
        let t = min(max(0, seconds), duration)
        current = t
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func skip(_ delta: Double) { seek(to: current + delta) }

    func cycleRate() {
        let idx = Self.rates.firstIndex(of: rate) ?? 0
        rate = Self.rates[(idx + 1) % Self.rates.count]
        if isPlaying { player?.rate = rate }
    }

    // MARK: 输出设备

    private func handleRouteChange(reasonRaw: UInt?) {
        updateRoute()
        let reason = reasonRaw.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
        // 耳机断开一律暂停；录音中只要不再是耳机输出也暂停
        if isPlaying && (reason == .oldDeviceUnavailable || block != .none) {
            pause()
        }
    }

    private static let bluetoothPorts: Set<AVAudioSession.Port> = [.bluetoothA2DP, .bluetoothLE, .bluetoothHFP]

    private func updateRoute() {
        // 有线耳机直接算；蓝牙分不清耳机和音箱，用户确认过这台设备才算；USB、AirPlay、扬声器一律不算
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        let confirmed = Set(defaults.stringArray(forKey: Self.confirmedKey) ?? [])
        var allOK = !outputs.isEmpty
        var unconfirmed: BluetoothOutput?
        for output in outputs {
            if output.portType == .headphones { continue }
            if Self.bluetoothPorts.contains(output.portType) {
                if confirmed.contains(output.uid) { continue }
                unconfirmed = unconfirmed ?? BluetoothOutput(uid: output.uid, name: output.portName)
            }
            allOK = false
        }
        headphonesConnected = allOK
        unconfirmedBluetooth = allOK ? nil : unconfirmed
        if isPlaying && block != .none { pause() }
    }

    // MARK: 波形

    /// 每段时间取一个音量值。结果存在 Caches 里，同一节课只算一次；被取消时返回 nil 且不写缓存。
    nonisolated private static func waveform(sessionId: String, urls: [URL], bars: Int, allowCompute: Bool) -> [Float]? {
        let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("waveform-\(sessionId)-\(bars).json")
        if let data = try? Data(contentsOf: cache), let saved = try? JSONDecoder().decode([Float].self, from: data) {
            return saved
        }
        guard allowCompute else { return nil }
        var peaks: [Float] = []
        var totalFrames: AVAudioFramePosition = 0
        let files = urls.compactMap { try? AVAudioFile(forReading: $0) }
        for f in files { totalFrames += f.length }
        guard totalFrames > 0 else { return [] }
        let perBar = max(1, Int(totalFrames) / bars)
        let chunk: AVAudioFrameCount = 4096
        var acc: Float = 0
        var n = 0
        for f in files {
            guard let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: chunk) else { continue }
            while f.framePosition < f.length {
                if Task.isCancelled { return nil }
                do { try f.read(into: buf, frameCount: chunk) } catch { break }
                guard buf.frameLength > 0, let ch = buf.floatChannelData?[0] else { break }
                for i in stride(from: 0, to: Int(buf.frameLength), by: 8) {
                    acc += ch[i] * ch[i]
                    n += 8
                    if n >= perBar {
                        peaks.append(sqrt(acc / Float(n / 8)))
                        acc = 0
                        n = 0
                    }
                }
            }
        }
        let top = max(peaks.max() ?? 1, 0.0001)
        let result = peaks.prefix(bars).map { min(1, $0 / top) }
        if let data = try? JSONEncoder().encode(result) { try? data.write(to: cache) }
        return result
    }
}

struct PlayerMarker: Identifiable {
    enum Kind { case rollcall, photo }
    let id: String
    let seconds: Int
    let kind: Kind
}

/// 系统的输出设备选择（AirPods、扬声器……）
struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.prioritizesVideoDevices = false
        v.tintColor = UIColor(red: 0x1D / 255.0, green: 0x1F / 255.0, blue: 0x23 / 255.0, alpha: 1.0)
        v.activeTintColor = .tintColor
        return v
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
