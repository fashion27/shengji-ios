#if canImport(SoundAnalysis) && canImport(AVFAudio) && canImport(CoreMedia)
import AVFAudio
import CoreMedia
import Foundation
import SoundAnalysis

/// 每次开启时新建。仅供附加提示，原件、点名和实时语音必须继续使用原始流。
final class LiveSoundHints {
    private static let rate = 16_000.0
    private static let lifetime = 0.85
    private let origin = ContinuousClock().now
    private let queue = DispatchQueue(label: "shengji.live.sound-hints", qos: .utility)
    private let format: AVAudioFormat
    private let observer = Observer()
    private var analyzer: SNAudioStreamAnalyzer? // 仅在 queue 上访问

    // 音频 tap 只尝试取锁。锁内只更新计数和提示状态，绝不调用分析器。
    private let lock = NSLock()
    private var ready = false
    private var stopped = false
    private var pending = 0
    private var queuedFrames = 0
    private var submitted: AVAudioFramePosition = 0
    private var receivedThrough = 0.0
    private var validFrom = 0.0
    private var lastInputAt = 0.0
    private var lastMusicAt = 0.0
    private var streak = 0

    init?() {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Self.rate, channels: 1) else {
            return nil
        }
        self.format = format
        observer.owner = self
        queue.async { [weak self] in
            guard let self else { return }
            autoreleasepool { self.prepare() }
        }
    }

    // 包含设备休眠时间，调系统时钟也不会令旧提示重新生效。
    private func elapsed() -> TimeInterval {
        let delta = origin.duration(to: ContinuousClock().now).components
        return Double(delta.seconds) + Double(delta.attoseconds) / 1e18
    }

    private func prepare() {
        lock.lock()
        let cancelled = stopped
        lock.unlock()
        guard !cancelled else { return }
        do {
            let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
            request.windowDuration = CMTime(seconds: 1, preferredTimescale: 16_000)
            request.overlapFactor = 0.5
            let stream = SNAudioStreamAnalyzer(format: format)
            try stream.add(request, withObserver: observer)
            analyzer = stream
            lock.lock()
            ready = !stopped
            lock.unlock()
        } catch {
            stop()
        }
    }

    func feed(_ samples: [Int16]) {
        guard !samples.isEmpty, lock.try() else { return }
        defer { lock.unlock() }
        guard ready else { return }
        guard pending < 6, samples.count <= 8192 - queuedFrames else {
            // 丢弃本次提示输入。旧窗口不能跨越缺口继续判定为音乐。
            validFrom = Double(submitted + AVAudioFramePosition(queuedFrames)) / Self.rate
            streak = 0
            return
        }
        let captured = elapsed()
        pending += 1
        queuedFrames += samples.count
        queue.async { [weak self] in
            guard let self else { return }
            autoreleasepool { self.consume(samples, captured: captured) }
        }
    }

    private func consume(_ samples: [Int16], captured: TimeInterval) {
        lock.lock()
        pending -= 1
        queuedFrames -= samples.count
        guard ready else { lock.unlock(); return }
        let position = submitted
        let next = position + AVAudioFramePosition(samples.count)
        // analyze 返回不代表模型已经完成。最多允许约 3 秒未确认的分析输入。
        guard Double(next) / Self.rate - receivedThrough <= 3 else {
            lock.unlock()
            stop()
            return
        }
        if captured - lastInputAt > Double(samples.count) / Self.rate + 0.15 {
            validFrom = max(validFrom, Double(position) / Self.rate)
            streak = 0
        }
        submitted = next
        lastInputAt = captured
        lock.unlock()

        let count = AVAudioFrameCount(samples.count)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
              let channel = buffer.floatChannelData?[0], let analyzer else {
            stop()
            return
        }
        buffer.frameLength = count
        for i in samples.indices { channel[i] = Float(samples[i]) / 32768 }
        analyzer.analyze(buffer, atAudioFramePosition: position)
    }

    private func observe(_ result: SNClassificationResult) {
        let start = result.timeRange.start.seconds
        let end = CMTimeRangeGetEnd(result.timeRange).seconds
        var music = false
        var speech = false
        for label in result.classifications {
            let id = label.identifier
            if id == "music" && label.confidence >= 0.93 { music = true }
            if label.confidence >= 0.02 && Self.voiceLabels.contains(where: { id.contains($0) }) {
                speech = true
                break
            }
        }
        let now = elapsed()
        lock.lock()
        defer { lock.unlock() }
        let submittedSeconds = Double(submitted) / Self.rate
        guard ready, start.isFinite, end.isFinite, start < end, end > receivedThrough,
              end <= submittedSeconds + 0.05 else {
            streak = 0
            return
        }
        receivedThrough = end
        // 按录入时刻计算有效期，延迟送达的旧回调不能令提示重新生效。
        let captured = lastInputAt - max(0, submittedSeconds - end)
        guard music, !speech, start >= validFrom, now - captured <= Self.lifetime else {
            streak = 0
            return
        }
        streak = captured - lastMusicAt <= Self.lifetime ? min(streak + 1, 2) : 1
        lastMusicAt = captured
    }

    private static let voiceLabels = [
        "speech", "conversation", "talk", "narrat", "whisper", "voice", "shout",
        "yell", "scream", "babbl", "singing", "chant", "crowd"
    ]

    func musicLikely() -> Bool {
        guard lock.try() else { return false }
        defer { lock.unlock() }
        return ready && streak >= 2 && elapsed() - lastMusicAt <= Self.lifetime
    }

    func stop() {
        lock.lock()
        guard !stopped else { lock.unlock(); return }
        stopped = true
        ready = false
        streak = 0
        lock.unlock()
        queue.async { [self] in
            autoreleasepool {
                self.analyzer?.removeAllRequests()
                self.analyzer = nil
            }
        }
    }

    private final class Observer: NSObject, SNResultsObserving {
        weak var owner: LiveSoundHints?
        func request(_ request: SNRequest, didProduce result: SNResult) {
            autoreleasepool {
                guard let classification = result as? SNClassificationResult else {
                    owner?.stop()
                    return
                }
                owner?.observe(classification)
            }
        }
        func request(_ request: SNRequest, didFailWithError error: Error) { owner?.stop() }
        func requestDidComplete(_ request: SNRequest) { owner?.stop() }
    }
}
#else
final class LiveSoundHints {
    init?() { return nil }
    func feed(_ samples: [Int16]) {}
    func musicLikely() -> Bool { false }
    func stop() {}
}
#endif
