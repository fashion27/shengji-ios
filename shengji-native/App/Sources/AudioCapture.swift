import AVFAudio
import Foundation
import UIKit

enum AudioCaptureError: LocalizedError {
    case permissionDenied
    case invalidInputFormat(sampleRate: Double, channels: AVAudioChannelCount)
    case converterUnavailable

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "没有麦克风权限：到 设置 › 声记·课堂 里打开"
        case .invalidInputFormat(let sr, let ch):
            return "音频输入格式无效（\(Int(sr))Hz / \(ch)声道）"
        case .converterUnavailable:
            return "无法创建 16kHz 音频转换器"
        }
    }
}

/// 独立于 WebSocket 生命周期的后台收音引擎：
/// - 断线时绝不停引擎，保证锁屏后台保活；
/// - 监听打断、换线路、媒体服务重置、引擎配置变化和回前台事件，按序重建转换器和 tap。
final class AudioCapture {
    var onEvent: ((String) -> Void)?
    var onRecoveryFailure: ((String) -> Void)?
    /// 打断结束、换线路或媒体重置恢复前回调，供上层关闭旧 m4a 段并切新段。
    var onSegmentBoundary: ((String) -> Void)?
    /// 音频引擎运行状态变化回调（供界面判断「本地录音正常」是否展示）。
    var onRunningChange: ((Bool) -> Void)?

    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16,
        sampleRate: 16_000,
        channels: 1,
        interleaved: true
    )!

    private let controlQueue = DispatchQueue(label: "shengji.verify.audio.control")
    private let converterLock = NSLock()

    private var engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private var converterInputFormat: AVAudioFormat?
    private var sampleHandler: (([Int16]) -> Void)?

    private var useRecordCategory = false
    private var isActive = false
    private var isRebuilding = false
    private var pendingRebuildWork: DispatchWorkItem?
    private var observers: [NSObjectProtocol] = []

    static func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    var isRunning: Bool {
        controlQueue.sync { isActive && engine.isRunning }
    }

    func start(useRecordCategory: Bool = false, onSamples: @escaping ([Int16]) -> Void) throws {
        try controlQueue.sync {
            self.useRecordCategory = useRecordCategory
            self.sampleHandler = onSamples
            self.isActive = true
            self.installObserversLocked()
            do {
                try self.configureAndStartLocked(recreateEngine: false)
                self.onRunningChange?(true)
            } catch {
                self.isActive = false
                self.removeObserversLocked()
                self.sampleHandler = nil
                self.onRunningChange?(false)
                throw error
            }
        }
    }

    func rebuild() throws {
        try controlQueue.sync {
            guard isActive else { return }
            try configureAndStartLocked(recreateEngine: false)
        }
    }

    func stop() {
        controlQueue.sync {
            isActive = false
            pendingRebuildWork?.cancel()
            pendingRebuildWork = nil
            removeObserversLocked()
            teardownEngineLocked()
            sampleHandler = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            onRunningChange?(false)
        }
    }

    // MARK: - 引擎与会话配置

    private func configureAndStartLocked(recreateEngine: Bool) throws {
        isRebuilding = true
        defer { isRebuilding = false }

        teardownEngineLocked()
        if recreateEngine {
            engine = AVAudioEngine()
        }

        let session = AVAudioSession.sharedInstance()
        if useRecordCategory {
            // 裁决规定：切到 .record 时 options 必须传空
            try session.setCategory(.record, mode: .measurement, options: [])
        } else {
            try session.setCategory(
                .playAndRecord,
                mode: .measurement,
                options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP]
            )
        }
        try? session.setPrefersNoInterruptionsFromSystemAlerts(true)
        // 必须在 setActive(true) 之前打开，否则录音期间系统会屏蔽所有触感反馈
        try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
        try session.setActive(true)

        let inputNode = engine.inputNode
        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            throw AudioCaptureError.invalidInputFormat(sampleRate: hwFormat.sampleRate, channels: hwFormat.channelCount)
        }
        guard let initialConverter = AVAudioConverter(from: hwFormat, to: targetFormat) else {
            throw AudioCaptureError.converterUnavailable
        }

        converterLock.lock()
        converter = initialConverter
        converterInputFormat = hwFormat
        converterLock.unlock()

        inputNode.removeTap(onBus: 0)
        // 传 format: nil 自动跟随硬件当前格式，防采样率瞬变触发 ObjC 异常
        inputNode.installTap(onBus: 0, bufferSize: 4096, format: nil) { [weak self] buffer, _ in
            self?.processTapBuffer(buffer)
        }

        engine.prepare()
        try engine.start()
    }

    private func teardownEngineLocked() {
        engine.inputNode.removeTap(onBus: 0)
        if engine.isRunning {
            engine.stop()
        }
        engine.reset()
        converterLock.lock()
        converter = nil
        converterInputFormat = nil
        converterLock.unlock()
    }

    private func processTapBuffer(_ buffer: AVAudioPCMBuffer) {
        let inFormat = buffer.format
        guard buffer.frameLength > 0, inFormat.sampleRate > 0, inFormat.channelCount > 0 else { return }

        converterLock.lock()
        if converter == nil || converterInputFormat != inFormat {
            converter = AVAudioConverter(from: inFormat, to: targetFormat)
            converterInputFormat = inFormat
        }
        guard let activeConverter = converter else {
            converterLock.unlock()
            return
        }

        let ratio = targetFormat.sampleRate / inFormat.sampleRate
        let outCapacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else {
            converterLock.unlock()
            return
        }

        var fed = false
        var convError: NSError?
        let status = activeConverter.convert(to: outBuffer, error: &convError) { _, outStatus in
            if fed {
                outStatus.pointee = .noDataNow
                return nil
            }
            fed = true
            outStatus.pointee = .haveData
            return buffer
        }
        converterLock.unlock()

        guard status != .error,
              outBuffer.frameLength > 0,
              let ptr = outBuffer.int16ChannelData?[0]
        else { return }

        let samples = Array(UnsafeBufferPointer(start: ptr, count: Int(outBuffer.frameLength)))
        sampleHandler?(samples)
    }

    // MARK: - 打断、换线路与媒体重置监听

    private func installObserversLocked() {
        removeObserversLocked()
        let nc = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()

        observers.append(nc.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session,
            queue: nil
        ) { [weak self] note in
            self?.handleInterruption(note)
        })

        observers.append(nc.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: nil
        ) { [weak self] note in
            self?.handleRouteChange(note)
        })

        observers.append(nc.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: session,
            queue: nil
        ) { [weak self] _ in
            self?.scheduleRecovery(reason: "媒体服务重置", delay: 0.3, recreateEngine: true, allowRetry: true)
        })

        observers.append(nc.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: nil,
            queue: nil
        ) { [weak self] note in
            self?.controlQueue.async {
                guard let self, self.isActive, !self.isRebuilding else { return }
                if let obj = note.object as AnyObject?, obj !== self.engine { return }
                self.scheduleRecoveryLocked(reason: "音频引擎配置变化", delay: 0.2, recreateEngine: false, allowRetry: true)
            }
        })

        observers.append(nc.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.controlQueue.async {
                guard let self, self.isActive, !self.engine.isRunning else { return }
                self.scheduleRecoveryLocked(reason: "回前台自检恢复", delay: 0.1, recreateEngine: false, allowRetry: false)
            }
        })
    }

    private func removeObserversLocked() {
        let nc = NotificationCenter.default
        for token in observers {
            nc.removeObserver(token)
        }
        observers.removeAll()
    }

    private func handleInterruption(_ note: Notification) {
        guard let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType)
        else { return }

        switch type {
        case .began:
            onRunningChange?(false)
            onEvent?("打断")
            onSegmentBoundary?("打断暂停")
        case .ended:
            // 不论系统是否带 .shouldResume 标志，上课时一律尝试自动恢复
            scheduleRecovery(reason: "打断结束恢复", delay: 0.3, recreateEngine: false, allowRetry: true)
        @unknown default:
            break
        }
    }

    private func handleRouteChange(_ note: Notification) {
        guard let rawReason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason)
        else { return }

        switch reason {
        case .newDeviceAvailable, .oldDeviceUnavailable, .override, .routeConfigurationChange:
            scheduleRecovery(reason: "换线路恢复", delay: 0.25, recreateEngine: false, allowRetry: true)
        default:
            break
        }
    }

    private func scheduleRecovery(reason: String, delay: TimeInterval, recreateEngine: Bool, allowRetry: Bool) {
        controlQueue.async { [weak self] in
            self?.scheduleRecoveryLocked(reason: reason, delay: delay, recreateEngine: recreateEngine, allowRetry: allowRetry)
        }
    }

    private func scheduleRecoveryLocked(reason: String, delay: TimeInterval, recreateEngine: Bool, allowRetry: Bool) {
        guard isActive else { return }
        pendingRebuildWork?.cancel()

        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isActive else { return }
            do {
                try self.configureAndStartLocked(recreateEngine: recreateEngine)
                self.onRunningChange?(true)
                self.onSegmentBoundary?(reason)
                self.onEvent?("恢复(\(reason))")
            } catch {
                if allowRetry {
                    // 通话刚挂断时 setActive 可能瞬态失败，延迟 0.6 秒再试一次
                    self.scheduleRecoveryLocked(reason: "\(reason)-重试", delay: 0.6, recreateEngine: recreateEngine, allowRetry: false)
                } else {
                    self.onRunningChange?(false)
                    let ns = error as NSError
                    self.onRecoveryFailure?("\(reason)失败(\(ns.domain):\(ns.code))")
                }
            }
        }
        pendingRebuildWork = work
        controlQueue.asyncAfter(deadline: .now() + delay, execute: work)
    }
}
