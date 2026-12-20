import Foundation
import SJCore

/// 电脑下发课表与手机导入课表的独立存储与合并读取。
final class ScheduleSync {
    private struct CacheDoc: Codable {
        var etag: String
        var updatedAt: Double
        var slots: [ScheduleSlot]
        var effectiveFrom: String?
    }

    private struct PhoneDoc: Codable {
        var effectiveFrom: String
        var deskEtagSeen: String
        var slots: [ScheduleSlot]
    }

    private let session: URLSession
    private let cacheURL: URL
    private let phoneURL: URL
    private let phoneOldURL: URL
    private var cache: CacheDoc
    private var phone: PhoneDoc?

    var slots: [ScheduleSlot] { phone?.slots ?? cache.slots }
    var deskSlotCount: Int { cache.slots.count }
    var courseNames: [String] { slotCourses(slots) }
    var effectiveFrom: Date? { Self.parseDay(phone?.effectiveFrom ?? cache.effectiveFrom) }
    var deskHasNew: Bool {
        guard let phone else { return false }
        return !cache.etag.isEmpty && !cache.slots.isEmpty && cache.etag != phone.deskEtagSeen
    }

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false
        cfg.timeoutIntervalForRequest = 15
        self.session = URLSession(configuration: cfg)

        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ShengjiKetang", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        self.cacheURL = support.appendingPathComponent("schedule.json")
        self.phoneURL = support.appendingPathComponent("schedule-phone.json")
        self.phoneOldURL = support.appendingPathComponent("schedule-phone.old.json")

        if let data = try? Data(contentsOf: cacheURL),
           let loaded = try? JSONDecoder().decode(CacheDoc.self, from: data) {
            self.cache = loaded
        } else {
            self.cache = CacheDoc(etag: "", updatedAt: 0, slots: [], effectiveFrom: nil)
        }
        // 启动时电脑那份有 slots 没有 effectiveFrom：写成今天并存盘
        if !cache.slots.isEmpty && (cache.effectiveFrom ?? "").isEmpty {
            cache.effectiveFrom = Self.dayString(Date())
            if let encoded = try? JSONEncoder().encode(cache) {
                try? encoded.write(to: cacheURL, options: .atomic)
            }
        }

        // 解码失败当作没有手机课表，不删文件
        if let data = try? Data(contentsOf: phoneURL),
           let loaded = try? JSONDecoder().decode(PhoneDoc.self, from: data) {
            self.phone = loaded
        } else {
            self.phone = nil
        }
    }

    @discardableResult
    func refresh(baseURL: String, pass: String) async throws -> Bool {
        let query = cache.etag.isEmpty ? [] : [URLQueryItem(name: "have", value: cache.etag)]
        guard let url = RelayHTTPURL.endpoint(baseURL, path: "/sync/schedule", query: query) else {
            throw AskHTTPError(status: 0, message: "中转地址格式不对")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue(pass, forHTTPHeaderField: "X-SJ-Pass")

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw AskHTTPError(status: 0, message: "连不上中转")
        }
        guard http.statusCode == 200 else {
            let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let msg = (dict?["error"] as? String) ?? "HTTP \(http.statusCode)"
            throw AskHTTPError(status: http.statusCode, message: msg)
        }

        struct RespDoc: Decodable {
            let ok: Bool?
            let changed: Bool?
            let etag: String?
            let updated_at: Double?
            let slots: [ScheduleSlot]?
        }
        let decoded = try JSONDecoder().decode(RespDoc.self, from: data)
        if decoded.changed == false {
            return false
        }
        let newEtag = decoded.etag ?? ""
        let newSlots = decoded.slots ?? []
        let eff: String? = (newEtag != cache.etag)
            ? Self.dayString(Date())
            : (cache.effectiveFrom ?? (newSlots.isEmpty ? nil : Self.dayString(Date())))
        cache = CacheDoc(
            etag: newEtag,
            updatedAt: decoded.updated_at ?? 0,
            slots: newSlots,
            effectiveFrom: eff
        )
        if let encoded = try? JSONEncoder().encode(cache) {
            try? encoded.write(to: cacheURL, options: .atomic)
        }
        return true
    }

    func importPhone(_ slots: [ScheduleSlot], now: Date) throws {
        let doc = PhoneDoc(
            effectiveFrom: Self.dayString(now),
            deskEtagSeen: cache.etag,
            slots: slots
        )
        let encoded = try JSONEncoder().encode(doc)
        try encoded.write(to: phoneURL, options: .atomic)
        self.phone = doc
    }

    func useDesk() throws {
        let encoded = try JSONEncoder().encode(cache)
        try encoded.write(to: cacheURL, options: .atomic)
        let fm = FileManager.default
        if fm.fileExists(atPath: phoneURL.path) {
            if fm.fileExists(atPath: phoneOldURL.path) {
                try fm.removeItem(at: phoneOldURL)
            }
            try fm.moveItem(at: phoneURL, to: phoneOldURL)
        }
        self.phone = nil
    }

    func dismissDeskNew() {
        guard var doc = phone else { return }
        doc.deskEtagSeen = cache.etag
        if let encoded = try? JSONEncoder().encode(doc) {
            try? encoded.write(to: phoneURL, options: .atomic)
            self.phone = doc
        }
    }

    func todayOccurrences(now: Date = Date()) -> [CourseOccurrence] {
        slotsToday(slots, now: now)
    }

    func suggestedOccurrence(now: Date = Date()) -> CourseOccurrence? {
        currentOccurrence(todayOccurrences(now: now), now: now, aheadMinutes: 15)
    }

    private static func dayString(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    private static func parseDay(_ raw: String?, calendar: Calendar = .current) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let parts = raw.split(separator: "-")
        guard parts.count == 3,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              (1...12).contains(m), (1...31).contains(d) else {
            return nil
        }
        return calendar.date(from: DateComponents(year: y, month: m, day: d))
    }
}
