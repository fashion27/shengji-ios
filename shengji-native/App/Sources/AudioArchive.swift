import AVFAudio
import Foundation

/// 将 AudioCapture 已重采样好的 16 kHz 单声道 Int16 样本固定写成 16 kHz / 单声道 / 48 kbps AAC .m4a：
/// - 换线路不改规格，电脑端多段合并稳定走 -c copy；
/// - 关段时释放 AVAudioFile 立即落盘 moov（不用分片 mp4）；
/// - 没写到任何样本的空段自动清理并返回 0 字节。
final class AudioArchive {
    private let queue = DispatchQueue(label: "shengji.ketang.archive")
    private var file: AVAudioFile?
    private var currentURL: URL?
    private var samplesWritten: Int = 0
    private var receivedSamples = false
    private var lastWriteError: String?

    private static let outputSettings: [String: Any] = [
        AVFormatIDKey: kAudioFormatMPEG4AAC,
        AVSampleRateKey: 16_000.0,
        AVNumberOfChannelsKey: 1,
        AVEncoderBitRateKey: 48_000,
    ]

    var isOpen: Bool {
        queue.sync { file != nil }
    }

    func openPart(at url: URL) throws {
        try queue.sync {
            _ = closePartLocked()
            let dir = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.removeItem(at: url)
            }
            let audioFile = try AVAudioFile(
                forWriting: url,
                settings: Self.outputSettings,
                commonFormat: .pcmFormatInt16,
                interleaved: true
            )
            self.file = audioFile
            self.currentURL = url
            self.samplesWritten = 0
            self.receivedSamples = false
            self.lastWriteError = nil
        }
    }

    /// 异步写入样本，不阻塞音频 tap 回调线程。
    func append(samples: [Int16]) {
        guard !samples.isEmpty else { return }
        queue.async { [weak self] in
            self?.writeLocked(samples)
        }
    }

    /// 同步排空缓冲、关闭文件写 moov，返回最终落盘字节数（空段返回 0 并删空文件）。
    @discardableResult
    func closePart() -> Int {
        closePartWithStatus().bytes
    }

    /// 同步排空缓冲并关段，同时返回本段是否发生过写入失败、是否收到过样本。
    func closePartWithStatus() -> (bytes: Int, writeFailed: Bool, receivedSamples: Bool) {
        queue.sync {
            closePartLocked()
        }
    }

    private func writeLocked(_ samples: [Int16]) {
        guard let file else { return }
        receivedSamples = true
        let format = file.processingFormat
        let count = samples.count
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else {
            return
        }
        buf.frameLength = AVAudioFrameCount(count)

        switch format.commonFormat {
        case .pcmFormatInt16:
            if let dst = buf.int16ChannelData?[0] {
                samples.withUnsafeBufferPointer { src in
                    if let base = src.baseAddress {
                        dst.update(from: base, count: count)
                    }
                }
            }
        case .pcmFormatFloat32:
            if let dst = buf.floatChannelData?[0] {
                let scale: Float = 1.0 / 32768.0
                for i in 0..<count {
                    dst[i] = Float(samples[i]) * scale
                }
            }
        default:
            return
        }

        do {
            try file.write(from: buf)
            samplesWritten += count
        } catch {
            lastWriteError = error.localizedDescription
        }
    }

    private func closePartLocked() -> (bytes: Int, writeFailed: Bool, receivedSamples: Bool) {
        let hadError = lastWriteError != nil
        guard let url = currentURL else {
            file = nil
            samplesWritten = 0
            receivedSamples = false
            lastWriteError = nil
            return (0, hadError, false)
        }
        let written = samplesWritten
        let hadSamples = receivedSamples
        // 必须在 autoreleasepool 内清空引用以立即触发 ExtAudioFileDispose 写入 moov atom
        autoreleasepool {
            self.file = nil
        }
        self.currentURL = nil
        self.samplesWritten = 0
        self.receivedSamples = false
        self.lastWriteError = nil

        // 只有“一个样本都没收到”的段，才是可以跳过的正常空段
        if !hadSamples {
            try? FileManager.default.removeItem(at: url)
            return (0, hadError, false)
        }
        if written == 0 {
            try? FileManager.default.removeItem(at: url)
            return (0, true, true)
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let bytes = (attrs?[.size] as? Int) ?? 0
        let failed = hadError || bytes == 0
        return (bytes, failed, true)
    }
}
