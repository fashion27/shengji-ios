import Foundation

/// 每分钟及关键事件的运行日志行。
/// 禁止写入中转地址、口令、字幕正文，字幕仅记条数、字数和命中次数。
public struct MinuteLog: Codable, Equatable {
    public let at: Date
    public let battery: Float
    public let batteryState: String
    public let thermal: String
    public let appState: String
    public let net: String
    public let ws: String
    public let framesSent: Int
    public let captions: Int
    public let captionChars: Int
    public let nameHits: Int
    public let event: String?

    public init(
        at: Date,
        battery: Float,
        batteryState: String,
        thermal: String,
        appState: String,
        net: String,
        ws: String,
        framesSent: Int,
        captions: Int,
        captionChars: Int,
        nameHits: Int,
        event: String? = nil
    ) {
        self.at = at
        self.battery = battery
        self.batteryState = batteryState
        self.thermal = thermal
        self.appState = appState
        self.net = net
        self.ws = ws
        self.framesSent = framesSent
        self.captions = captions
        self.captionChars = captionChars
        self.nameHits = nameHits
        self.event = event
    }
}

/// 按节存储的 JSONL 日志工具：每次「开始」一个文件，最多保留最新 keep 个（默认 10）。
public enum SessionLogStore {
    public static func encodeLine(_ log: MinuteLog) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        var data = try encoder.encode(log)
        data.append(0x0A)
        return data
    }

    public static func decodeLine(_ data: Data) throws -> MinuteLog {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(MinuteLog.self, from: data)
    }

    public static func makeFileURL(in directory: URL, now: Date = Date(), suffix: String? = nil) -> URL {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone.current
        fmt.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = fmt.string(from: now)
        let tag = suffix ?? String(UUID().uuidString.prefix(4)).lowercased()
        return directory.appendingPathComponent("session-\(stamp)-\(tag).jsonl")
    }

    public static func append(_ log: MinuteLog, to fileURL: URL) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let line = try encodeLine(log)
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            try line.write(to: fileURL, options: .atomic)
            return
        }
        let handle = try FileHandle(forWritingTo: fileURL)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
    }

    /// 清理目录内旧的 .jsonl 日志文件，按文件名倒序保留最新 keep 个，返回剩余文件列表（新到旧）。
    @discardableResult
    public static func prune(in directory: URL, keep: Int = 10) throws -> [URL] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        let items = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        let logs = items
            .filter { $0.pathExtension == "jsonl" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }

        let limit = max(0, keep)
        if logs.count > limit {
            for old in logs[limit...] {
                try? FileManager.default.removeItem(at: old)
            }
        }
        return Array(logs.prefix(limit))
    }
}
