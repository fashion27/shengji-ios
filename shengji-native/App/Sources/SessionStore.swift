import Foundation
import SJCore

enum SessionExportError: LocalizedError {
    case nothingToExport
    case zipFailed(String)

    var errorDescription: String? {
        switch self {
        case .nothingToExport:
            return "没有可导出的内容"
        case .zipFailed(let msg):
            return "打包失败：\(msg)"
        }
    }
}

/// 导出载荷：items 交给系统分享面板，cleanupURLs 在分享结束后统一删除（绝不触碰原课程目录）。
struct ExportPayload: Identifiable {
    let id = UUID()
    let items: [URL]
    let cleanupURLs: [URL]

    func cleanup() {
        for url in cleanupURLs {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

/// 每节课独立存放在 Application Support/ShengjiKetang/Sessions/<sid>/，
/// 含 session.json、分段 m4a、photos/、实时字幕参考.txt。
final class SessionStore {
    private let rootURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let transcriptQueue = DispatchQueue(label: "shengji.ketang.transcript.io")

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.rootURL = support
            .appendingPathComponent("ShengjiKetang", isDirectory: true)
            .appendingPathComponent("Sessions", isDirectory: true)
        try? FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)

        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .millisecondsSince1970
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .millisecondsSince1970
        self.decoder = dec
    }

    func sessionDir(id: String) -> URL {
        let dir = rootURL.appendingPathComponent(id, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func audioURL(sessionId: String, fileName: String) -> URL {
        sessionDir(id: sessionId).appendingPathComponent(fileName)
    }

    @discardableResult
    func save(_ session: ClassSession) -> Bool {
        let url = sessionDir(id: session.id).appendingPathComponent("session.json")
        do {
            try encoder.encode(session).write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    func loadAll() -> [ClassSession] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: nil,
            options: .skipsHiddenFiles
        ) else { return [] }

        var sessions: [ClassSession] = []
        for dir in entries {
            let jsonURL = dir.appendingPathComponent("session.json")
            guard let data = try? Data(contentsOf: jsonURL),
                  var s = try? decoder.decode(ClassSession.self, from: data)
            else { continue }
            // 重新核对磁盘上各段真实字节数，避免异常强杀后 bytes 过期
            for i in s.parts.indices {
                let pURL = dir.appendingPathComponent(s.parts[i].file)
                if let attrs = try? FileManager.default.attributesOfItem(atPath: pURL.path),
                   let size = attrs[.size] as? Int {
                    s.parts[i].bytes = size
                }
            }
            sessions.append(s)
        }
        return sessions.sorted { $0.startedAt > $1.startedAt }
    }

    func loadUnfinished() -> ClassSession? {
        loadAll().first { !$0.ended }
    }

    func delete(sessionId: String) {
        transcriptQueue.sync {}
        let dir = rootURL.appendingPathComponent(sessionId, isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: - 拍屏幕照片存储（Sessions/<sid>/photos/phone_YYYYMMDD_HHMMSS.jpg）

    func photosDir(sessionId: String) -> URL {
        let dir = sessionDir(id: sessionId).appendingPathComponent("photos", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func photoURLs(sessionId: String) -> [URL] {
        let dir = rootURL
            .appendingPathComponent(sessionId, isDirectory: true)
            .appendingPathComponent("photos", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: .skipsHiddenFiles
        ) else { return [] }
        return files
            .filter { $0.pathExtension.lowercased() == "jpg" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func photoURL(sessionId: String, relativePath: String) -> URL {
        rootURL
            .appendingPathComponent(sessionId, isDirectory: true)
            .appendingPathComponent(relativePath)
    }

    /// 原子保存 JPEG 至 `Sessions/<sid>/photos/`，文件名严格对齐电脑端 `PHONE_SHOT_NAME` 正则：
    /// `phone_YYYYMMDD_HHMMSS.jpg`，同秒多张用空格 + 半角括号：`phone_YYYYMMDD_HHMMSS (2).jpg`。
    func savePhotoJPEG(_ data: Data, sessionId: String, capturedAt: Date, calendar: Calendar = .current) throws -> String {
        let dir = photosDir(sessionId: sessionId)
        let base = "phone_\(Self.localStamp(capturedAt, calendar: calendar))"
        var fileName = "\(base).jpg"
        var url = dir.appendingPathComponent(fileName)
        var seq = 2
        while FileManager.default.fileExists(atPath: url.path) {
            fileName = "\(base) (\(seq)).jpg"
            url = dir.appendingPathComponent(fileName)
            seq += 1
        }
        try data.write(to: url, options: .atomic)
        return "photos/\(fileName)"
    }

    // MARK: - 实时字幕文件（Sessions/<sid>/实时字幕参考.txt）

    func transcriptURL(sessionId: String) -> URL {
        sessionDir(id: sessionId).appendingPathComponent("实时字幕参考.txt")
    }

    func hasTranscript(sessionId: String) -> Bool {
        let url = rootURL
            .appendingPathComponent(sessionId, isDirectory: true)
            .appendingPathComponent("实时字幕参考.txt")
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int
        else { return false }
        return size > 0
    }

    func appendTranscriptLine(sessionId: String, line: String) {
        let dir = rootURL.appendingPathComponent(sessionId, isDirectory: true)
        let url = dir.appendingPathComponent("实时字幕参考.txt")
        guard let data = (line + "\n").data(using: .utf8) else { return }
        transcriptQueue.async {
            let fm = FileManager.default
            guard fm.fileExists(atPath: dir.path) else { return }
            if !fm.fileExists(atPath: url.path) {
                fm.createFile(atPath: url.path, contents: nil)
            }
            guard let fh = try? FileHandle(forWritingTo: url) else { return }
            defer { try? fh.close() }
            _ = try? fh.seekToEnd()
            try? fh.write(contentsOf: data)
        }
    }

    /// 提纲待整理的流水（只在本机用于崩溃恢复，不进导出包）
    private func outlineJournalURL(sessionId: String) -> URL {
        rootURL.appendingPathComponent(sessionId, isDirectory: true).appendingPathComponent("outline-pending.jsonl")
    }

    /// 流水写失败时回调（主线程）：控制器记日志，并在下次提纲存盘时把完整快照写进课程记录
    /// 参数：课程、这次写的第一条流水序号、原因
    var onOutlineJournalError: (@MainActor (String, Int?, String) -> Void)?

    func appendOutlineJournal(sessionId: String, entries: [OutlineJournalEntry]) {
        guard !entries.isEmpty else { return }
        let dir = rootURL.appendingPathComponent(sessionId, isDirectory: true)
        let url = outlineJournalURL(sessionId: sessionId)
        let encoder = JSONEncoder()
        var data = Data()
        for e in entries {
            guard let line = try? encoder.encode(e) else { continue }
            data.append(line)
            data.append(0x0A)
        }
        let report = onOutlineJournalError
        let firstSeq = entries.first?.seq
        transcriptQueue.async {
            func fail(_ why: String) {
                Task { @MainActor in report?(sessionId, firstSeq, why) }
            }
            guard FileManager.default.fileExists(atPath: dir.path) else { return fail("课程目录不在") }
            do {
                try JournalFile.append(data, to: url)
            } catch {
                fail(error.localizedDescription)
            }
        }
    }

    /// 从提纲快照出发重放流水；既没有快照也没有流水（旧版本上的课）返回 nil
    func readOutlineLedger(sessionId: String, base: SessionOutline?) -> OutlineLedger? {
        transcriptQueue.sync {}
        return OutlineLedger.replay(JournalFile.lines(at: outlineJournalURL(sessionId: sessionId)), base: base)
    }

    /// 读取字幕文件末尾最多 maxLines 行（从文件尾回读，避免大文件整读）。
    func readTranscriptTail(sessionId: String, maxLines: Int) -> [String] {
        guard maxLines > 0 else { return [] }
        transcriptQueue.sync {}
        let url = rootURL
            .appendingPathComponent(sessionId, isDirectory: true)
            .appendingPathComponent("实时字幕参考.txt")
        guard let fh = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? fh.close() }

        let fileSize: UInt64
        do {
            fileSize = try fh.seekToEnd()
        } catch {
            return []
        }
        guard fileSize > 0 else { return [] }

        let chunkSize: UInt64 = 32 * 1024
        var offset = fileSize
        var collected = Data()
        var newlineCount = 0

        while offset > 0 && newlineCount <= maxLines + 2 {
            let readLen = min(chunkSize, offset)
            offset -= readLen
            do {
                try fh.seek(toOffset: offset)
                guard let chunk = try fh.read(upToCount: Int(readLen)), !chunk.isEmpty else { break }
                for b in chunk where b == 0x0A {
                    newlineCount += 1
                }
                collected.insert(contentsOf: chunk, at: 0)
            } catch {
                break
            }
        }

        // 若从文件中间开始读，丢弃首段可能截断的半行 UTF-8
        if offset > 0, let firstNL = collected.firstIndex(of: 0x0A) {
            collected.removeSubrange(...firstNL)
        }

        let text = String(decoding: collected, as: UTF8.self)
        let lines = text
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if lines.count <= maxLines {
            return lines
        }
        return Array(lines.suffix(maxLines))
    }

    func readTranscriptAll(sessionId: String) -> String {
        transcriptQueue.sync {}
        let url = rootURL
            .appendingPathComponent(sessionId, isDirectory: true)
            .appendingPathComponent("实时字幕参考.txt")
        guard let data = try? Data(contentsOf: url) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// 读全部已落盘定稿，保留原有 [累计净分钟:秒]，读取失败不将缺稿当成空课。
    func transcriptForStudy(sessionID: String) throws -> String {
        let url = rootURL
            .appendingPathComponent(sessionID, isDirectory: true)
            .appendingPathComponent("实时字幕参考.txt")
        return try transcriptQueue.sync {
            guard FileManager.default.fileExists(atPath: url.path) else { return "" }
            return try String(contentsOf: url, encoding: .utf8)
        }
    }

    // MARK: - 按需导出（资料包 zip / 单独录音和标记）

    func packageBaseName(for session: ClassSession, calendar: Calendar = .current) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|\r\n")
        let cleaned = session.title
            .components(separatedBy: forbidden)
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let name = cleaned.isEmpty ? "未命名" : cleaned
        return "声记_\(name)_\(Self.localStamp(session.startedAt, calendar: calendar))"
    }

    /// 组装干净 staging 目录并由系统 NSFileCoordinator 压成 `<baseName>.zip` 供分享。
    func buildArchivePackage(for session: ClassSession, appVersion: String) throws -> ExportPayload {
        transcriptQueue.sync {}
        let fm = FileManager.default
        let srcDir = rootURL.appendingPathComponent(session.id, isDirectory: true)
        let baseName = packageBaseName(for: session)

        let workContainer = fm.temporaryDirectory.appendingPathComponent("sj_pkg_\(UUID().uuidString)", isDirectory: true)
        let stagingDir = workContainer.appendingPathComponent(baseName, isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workContainer) }

        var copiedAny = false

        // 1. 非空录音段
        for part in session.parts where part.bytes > 0 {
            let srcAudio = srcDir.appendingPathComponent(part.file)
            if fm.fileExists(atPath: srcAudio.path) {
                let dstAudio = stagingDir.appendingPathComponent(part.file)
                try fm.copyItem(at: srcAudio, to: dstAudio)
                copiedAny = true
            }
        }

        // 2. 当场生成标记 JSON
        let hasMarksOrOutline = !session.marks.isEmpty || (session.outline.map { !$0.text.isEmpty } ?? false)
        if hasMarksOrOutline || copiedAny {
            let marksName = ExportNamer.marksFileName(sessionStartedAt: session.startedAt)
            let data = try MarksExporter.encodeJSON(session: session, appVersion: appVersion)
            try data.write(to: stagingDir.appendingPathComponent(marksName), options: .atomic)
            copiedAny = true
        }

        // 3. 照片目录（有才复制）
        let photos = photoURLs(sessionId: session.id)
        if !photos.isEmpty {
            let dstPhotos = stagingDir.appendingPathComponent("photos", isDirectory: true)
            try fm.createDirectory(at: dstPhotos, withIntermediateDirectories: true)
            for p in photos {
                try fm.copyItem(at: p, to: dstPhotos.appendingPathComponent(p.lastPathComponent))
            }
            copiedAny = true
        }

        // 4. 实时字幕参考.txt（存在且非空才复制）
        if hasTranscript(sessionId: session.id) {
            let srcTx = srcDir.appendingPathComponent("实时字幕参考.txt")
            try fm.copyItem(at: srcTx, to: stagingDir.appendingPathComponent("实时字幕参考.txt"))
            copiedAny = true
        }

        guard copiedAny else {
            throw SessionExportError.nothingToExport
        }

        // 5. 系统文件协调压成 zip，并在回调内复制到独立临时目录
        let zipContainer = fm.temporaryDirectory.appendingPathComponent("sj_zip_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: zipContainer, withIntermediateDirectories: true)
        let finalZipURL = zipContainer.appendingPathComponent("\(baseName).zip")

        var coordError: NSError?
        var copyError: Error?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: stagingDir, options: [.forUploading], error: &coordError) { tempZip in
            do {
                if fm.fileExists(atPath: finalZipURL.path) {
                    try fm.removeItem(at: finalZipURL)
                }
                try fm.copyItem(at: tempZip, to: finalZipURL)
            } catch {
                copyError = error
            }
        }

        if let err = coordError ?? copyError {
            try? fm.removeItem(at: zipContainer)
            throw SessionExportError.zipFailed(err.localizedDescription)
        }

        return ExportPayload(items: [finalZipURL], cleanupURLs: [zipContainer])
    }

    /// 单独导出非空录音段 + 当场生成的标记 JSON（全部放在临时子目录，分享结束后清理副本，不碰原文件）。
    func buildRawExport(for session: ClassSession, appVersion: String) throws -> ExportPayload {
        let fm = FileManager.default
        let srcDir = rootURL.appendingPathComponent(session.id, isDirectory: true)
        let rawContainer = fm.temporaryDirectory.appendingPathComponent("sj_raw_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: rawContainer, withIntermediateDirectories: true)

        var urls: [URL] = []
        do {
            for part in session.parts where part.bytes > 0 {
                let src = srcDir.appendingPathComponent(part.file)
                guard fm.fileExists(atPath: src.path) else { continue }
                let dst = rawContainer.appendingPathComponent(part.file)
                do {
                    try fm.linkItem(at: src, to: dst)
                } catch {
                    try fm.copyItem(at: src, to: dst)
                }
                urls.append(dst)
            }

            let hasMarksOrOutline = !session.marks.isEmpty || (session.outline.map { !$0.text.isEmpty } ?? false)
            if hasMarksOrOutline || !urls.isEmpty {
                let marksName = ExportNamer.marksFileName(sessionStartedAt: session.startedAt)
                let marksURL = rawContainer.appendingPathComponent(marksName)
                let data = try MarksExporter.encodeJSON(session: session, appVersion: appVersion)
                try data.write(to: marksURL, options: .atomic)
                urls.append(marksURL)
            }
        } catch {
            try? fm.removeItem(at: rawContainer)
            throw error
        }

        guard !urls.isEmpty else {
            try? fm.removeItem(at: rawContainer)
            throw SessionExportError.nothingToExport
        }
        return ExportPayload(items: urls, cleanupURLs: [rawContainer])
    }

    private static func localStamp(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04d%02d%02d_%02d%02d%02d",
            c.year ?? 1970, c.month ?? 1, c.day ?? 1,
            c.hour ?? 0, c.minute ?? 0, c.second ?? 0
        )
    }
}
