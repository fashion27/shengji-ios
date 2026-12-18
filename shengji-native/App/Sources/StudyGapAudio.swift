import AVFoundation
import Foundation
import SJCore

/// 仅描述两次 iPhone 收音之间的空档，不向原始 session.parts 写入内容。
struct StudyGap: Identifiable, Equatable {
    let afterPart: Int
    let start: Date
    let end: Date

    var id: Int { afterPart }
    var lengthMS: Int {
        let startMS = Int64((start.timeIntervalSince1970 * 1000).rounded())
        let endMS = Int64((end.timeIntervalSince1970 * 1000).rounded())
        return max(0, Int(endMS - startMS))
    }
}

struct StudyGapClip: Codable, Equatable, Identifiable {
    let afterPart: Int
    let source: String
    let sourceStartMS: Int
    let durationMS: Int
    let fileName: String

    var id: Int { afterPart }
    var seconds: Double { Double(durationMS) / 1000 }
    var sourceLabel: String { source == "watch" ? "Apple Watch" : "iPad" }

    func fileURL(in session: ClassSession, store: SessionStore) -> URL {
        StudyGapAudio.folder(session, store: store).appendingPathComponent(fileName)
    }
}

struct GapAudioError: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

/// 文件选择权限仅在编辑期间持有。不会保存书签、上传视频或覆盖来源文件。
final class StudyGapSource {
    let url: URL
    let firstMS: Int
    let endMS: Int
    private let scoped: Bool

    private init(url: URL, firstMS: Int, endMS: Int, scoped: Bool) {
        self.url = url
        self.firstMS = firstMS
        self.endMS = endMS
        self.scoped = scoped
    }

    static func open(_ url: URL) async throws -> StudyGapSource {
        guard url.isFileURL else { throw GapAudioError("请选择本机或“文件”中的录音或录屏。") }
        let scoped = url.startAccessingSecurityScopedResource()
        do {
            let audio = try await StudyGapAudio.track(url)
            let lower = Int(ceil(max(0, audio.range.start.seconds) * 1000))
            let upper = Int(floor(audio.range.end.seconds * 1000))
            guard upper > lower else { throw GapAudioError("这份素材没有可用的声音。") }
            return StudyGapSource(url: url, firstMS: lower, endMS: upper, scoped: scoped)
        } catch {
            if scoped { url.stopAccessingSecurityScopedResource() }
            throw error
        }
    }

    deinit {
        if scoped { url.stopAccessingSecurityScopedResource() }
    }
}

enum StudyGapAudio {
    private static let fm = FileManager.default

    static func gaps(in session: ClassSession) -> [StudyGap] {
        guard session.ended else { return [] }
        var result: [StudyGap] = []
        for (i, part) in session.parts.enumerated() {
            guard let start = part.endedAt, start >= part.startedAt else { continue }
            let end: Date
            if i + 1 < session.parts.count {
                end = session.parts[i + 1].startedAt
            } else if let pause = session.pauses.last, pause.at >= start,
                      let until = pause.until, until > pause.at {
                // 暂停状态直接下课。没有明确终点时不以当前时间推断。
                end = until
            } else {
                continue
            }
            let gap = StudyGap(afterPart: part.idx, start: start, end: end)
            if gap.lengthMS > 0 { result.append(gap) }
        }
        return result
    }

    static func folder(_ session: ClassSession, store: SessionStore) -> URL {
        store.sessionDir(id: session.id).appendingPathComponent("StudyGaps", isDirectory: true)
    }

    static func clips(for session: ClassSession, store: SessionStore) throws -> [StudyGapClip] {
        let url = folder(session, store: store).appendingPathComponent("clips.json")
        guard fm.fileExists(atPath: url.path) else { return [] }
        let items = try JSONDecoder().decode([StudyGapClip].self, from: Data(contentsOf: url))
        let gaps = Self.gaps(in: session)
        var used = Set<Int>()
        var usedFiles = Set<String>()
        for clip in items {
            let name = String(clip.fileName.dropLast(4))
            guard clip.fileName.hasSuffix(".m4a"), UUID(uuidString: name) != nil,
                  usedFiles.insert(clip.fileName).inserted,
                  let gap = gaps.first(where: { $0.afterPart == clip.afterPart }),
                  used.insert(clip.afterPart).inserted, clip.sourceStartMS >= 0,
                  clip.source == "watch" || clip.source == "ipad",
                  clip.durationMS > 0, clip.durationMS <= gap.lengthMS else {
                throw GapAudioError("补录清单与当前课次不匹配，已保留原件。")
            }
            let file = clip.fileURL(in: session, store: store)
            let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) > 0 else {
                throw GapAudioError("本机补录文件缺失，请先检查存储空间。")
            }
        }
        return items.sorted { $0.afterPart < $1.afterPart }
    }

    /// 先放置新文件，再原子更新索引；任一步失败，原文件及上次草稿仍可用。
    @MainActor
    static func update(_ session: ClassSession, store: SessionStore, gap: StudyGap,
                       replacement: (file: URL, source: String, start: Int, duration: Int)?) throws -> [StudyGapClip] {
        let directory = folder(session, store: store)
        guard gaps(in: session).contains(gap),
              fm.fileExists(atPath: directory.deletingLastPathComponent().appendingPathComponent("session.json").path)
        else { throw GapAudioError("课次已更改，请重新打开。") }
        var items = try clips(for: session, store: store)
        let old = items.first { $0.afterPart == gap.afterPart }
        items.removeAll { $0.afterPart == gap.afterPart }
        var placed: URL?
        if let replacement {
            guard replacement.duration > 0, replacement.duration <= gap.lengthMS, replacement.start >= 0,
                  ["watch", "ipad"].contains(replacement.source) else {
                throw GapAudioError("选定范围超出了本次暂停。")
            }
            let entry = StudyGapClip(afterPart: gap.afterPart, source: replacement.source,
                                     sourceStartMS: replacement.start, durationMS: replacement.duration,
                                     fileName: UUID().uuidString + ".m4a")
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let target = entry.fileURL(in: session, store: store)
            try fm.moveItem(at: replacement.file, to: target)
            placed = target
            items.append(entry)
            items.sort { $0.afterPart < $1.afterPart }
        }
        do {
            try JSONEncoder().encode(items).write(to: directory.appendingPathComponent("clips.json"), options: .atomic)
        } catch {
            if let placed { try? fm.removeItem(at: placed) }
            throw error
        }
        if let old { try? fm.removeItem(at: old.fileURL(in: session, store: store)) }
        return items
    }

    struct AudioTrack {
        let asset: AVURLAsset
        let track: AVAssetTrack
        let range: CMTimeRange
    }

    static func track(_ url: URL) async throws -> AudioTrack {
        try Task.checkCancellation()
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let first = tracks.first else {
            throw GapAudioError("没有找到音轨。请检查录屏是否录到了声音。")
        }
        let range = try await first.load(.timeRange)
        guard range.start.seconds.isFinite, range.duration.seconds.isFinite, range.end.seconds.isFinite,
              range.duration.seconds > 0, range.end.seconds > 0, range.end.seconds < Double(Int.max / 1000)
        else { throw GapAudioError("无法确定音轨的实际时长。") }
        return AudioTrack(asset: asset, track: first, range: range)
    }

    private static func time(_ ms: Int) -> CMTime {
        CMTime(value: CMTimeValue(ms), timescale: 1000)
    }

    private static func export(_ composition: AVMutableComposition, to output: URL) async throws {
        try Task.checkCancellation()
        guard let writer = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A)
        else { throw GapAudioError("无法创建音频导出任务。") }
        writer.metadata = []
        try await writer.export(to: output, as: .m4a)
        try Task.checkCancellation()
    }

    /// 检测实际导出的音频样本，避免把无声录屏当成课堂声音送去计费。
    private static func verifySignal(_ file: URL) throws {
        let audio = try AVAudioFile(forReading: file, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 8192)
        else { throw GapAudioError("无法检查录音音量。") }
        while audio.framePosition < audio.length {
            try Task.checkCancellation()
            try audio.read(into: buffer, frameCount: buffer.frameCapacity)
            guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { break }
            for c in 0..<Int(audio.processingFormat.channelCount) {
                let samples = UnsafeBufferPointer(start: channels[c], count: Int(buffer.frameLength))
                if samples.contains(where: { abs($0) > 0.0001 }) { return }
            }
        }
        throw GapAudioError("所选范围没有检测到声音。请调整素材起点或选择其他录音。")
    }

    static func extract(_ source: StudyGapSource, startMS: Int, durationMS: Int,
                        gap: StudyGap) async throws -> (file: URL, duration: Int) {
        guard startMS >= source.firstMS, startMS < source.endMS,
              durationMS > 0, durationMS <= min(source.endMS - startMS, gap.lengthMS)
        else { throw GapAudioError("请选择暂停时长以内的有效片段。") }
        defer { withExtendedLifetime(source) {} }
        let input = try await track(source.url)
        guard startMS >= Int(ceil(max(0, input.range.start.seconds) * 1000)),
              startMS + durationMS <= Int(floor(input.range.end.seconds * 1000)) else {
            throw GapAudioError("文件音轨已变化，请重新选择。")
        }
        var length = durationMS
        for _ in 0..<2 {
            let mix = AVMutableComposition()
            guard let audio = mix.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw GapAudioError("无法创建音轨。") }
            let span = CMTimeRange(start: time(startMS), duration: time(length))
            try audio.insertTimeRange(span, of: input.track, at: .zero)
            let output = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
            var keep = false
            defer { if !keep { try? fm.removeItem(at: output) } }
            try await export(mix, to: output)
            let saved = try await track(output)
            let actualMS = Int((saved.range.duration.seconds * 1000).rounded())
            guard actualMS > 0 else { throw GapAudioError("选择的片段过短。") }
            guard length - actualMS < 150 else { throw GapAudioError("截取的声音不完整，请检查素材。") }
            if actualMS > durationMS {
                // AAC 容器可能有帧对齐尾差。缩短后复查，绝不越过暂停上限。
                length -= actualMS - durationMS + 2
                guard length > 0 else { break }
                continue
            }
            try verifySignal(output)
            keep = true
            return (output, actualMS)
        }
        throw GapAudioError("导出长度与选择不符，请缩短后再试。")
    }

    static func merged(_ session: ClassSession, store: SessionStore, clips selected: [StudyGapClip]) async throws -> ExportPayload {
        guard session.ended, !selected.isEmpty, try Self.clips(for: session, store: store) == selected else {
            throw GapAudioError("补录清单已更新，请重新打开。")
        }
        let mix = AVMutableComposition()
        guard let audio = mix.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw GapAudioError("无法创建合并音轨。") }
        var cursor = CMTime.zero
        for part in session.parts {
            guard part.file.hasSuffix(".m4a"), !part.file.contains("/") else {
                throw GapAudioError("原始录音文件名异常。")
            }
            let main = store.audioURL(sessionId: session.id, fileName: part.file)
            guard fm.fileExists(atPath: main.path) else {
                throw GapAudioError("第 \(part.idx + 1) 段 iPhone 录音缺失，已停止合并。")
            }
            var sources = [main]
            if let clip = selected.first(where: { $0.afterPart == part.idx }) {
                sources.append(clip.fileURL(in: session, store: store))
            }
            for url in sources {
                let segment = try await track(url)
                try audio.insertTimeRange(segment.range, of: segment.track, at: cursor)
                cursor = CMTimeAdd(cursor, segment.range.duration)
            }
        }
        let directory = fm.temporaryDirectory.appendingPathComponent("study-mix-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let output = directory.appendingPathComponent("声记_补录版.m4a")
        do {
            try await export(mix, to: output)
            let saved = try await track(output)
            guard abs(saved.range.duration.seconds - cursor.seconds) < 0.15 else {
                throw GapAudioError("合并后时长异常，已停止导出。")
            }
            return ExportPayload(items: [output], cleanupURLs: [directory])
        } catch {
            try? fm.removeItem(at: directory)
            throw error
        }
    }
}
