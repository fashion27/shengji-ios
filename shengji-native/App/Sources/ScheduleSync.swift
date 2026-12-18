import Foundation
import SJCore

/// 电脑下发课表的拉取缓存（GET /sync/schedule）与当前课名推荐。
final class ScheduleSync {
    private struct CacheDoc: Codable {
        var etag: String
        var updatedAt: Double
        var slots: [ScheduleSlot]
    }

    private let session: URLSession
    private let cacheURL: URL
    private var cache: CacheDoc

    var slots: [ScheduleSlot] { cache.slots }
    var courseNames: [String] { slotCourses(cache.slots) }

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false
        cfg.timeoutIntervalForRequest = 15
        self.session = URLSession(configuration: cfg)

        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ShengjiKetang", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        self.cacheURL = support.appendingPathComponent("schedule.json")
        if let data = try? Data(contentsOf: cacheURL),
           let loaded = try? JSONDecoder().decode(CacheDoc.self, from: data) {
            self.cache = loaded
        } else {
            self.cache = CacheDoc(etag: "", updatedAt: 0, slots: [])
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
        cache = CacheDoc(
            etag: decoded.etag ?? "",
            updatedAt: decoded.updated_at ?? 0,
            slots: decoded.slots ?? []
        )
        if let encoded = try? JSONEncoder().encode(cache) {
            try? encoded.write(to: cacheURL, options: .atomic)
        }
        return true
    }

    func todayOccurrences(now: Date = Date()) -> [CourseOccurrence] {
        slotsToday(cache.slots, now: now)
    }

    func suggestedOccurrence(now: Date = Date()) -> CourseOccurrence? {
        currentOccurrence(todayOccurrences(now: now), now: now, aheadMinutes: 15)
    }
}
