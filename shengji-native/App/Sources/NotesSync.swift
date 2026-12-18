import CryptoKit
import Foundation
import SJCore

/// 电脑同步课程资料的拉取缓存（GET /sync/notes）与开课预热（POST /notes）。
@MainActor
final class NotesSync {
    enum PrewarmState: Equatable {
        case idle
        case succeeded
        case failed
    }

    struct NoteSummary: Identifiable, Equatable {
        let id: String        // 科目名
        let chars: Int
        let syncedAt: Date?
    }

    struct DeskNote: Codable, Equatable {
        let text: String
        let at: Double?
    }

    private struct CacheDoc: Codable {
        var etag: String
        var courses: [String: DeskNote]
    }

    private let session: URLSession
    private let cacheURL: URL
    private var cache: CacheDoc
    private var activeRevision = 0

    private(set) var activeCourse: String = ""
    private(set) var activeHash: String = ""
    private(set) var activeText: String = ""
    private(set) var prewarmState: PrewarmState = .idle

    var courseCount: Int { cache.courses.count }
    var courseNames: [String] { Array(cache.courses.keys).sorted() }
    var summaries: [NoteSummary] {
        cache.courses.keys.sorted().map { name in
            let note = cache.courses[name]
            let trimmed = note?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let syncedDate: Date? = note?.at.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
            return NoteSummary(id: name, chars: trimmed.count, syncedAt: syncedDate)
        }
    }

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false
        cfg.timeoutIntervalForRequest = 20
        self.session = URLSession(configuration: cfg)

        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ShengjiKetang", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        self.cacheURL = support.appendingPathComponent("desk_notes.json")
        if let data = try? Data(contentsOf: cacheURL),
           let loaded = try? JSONDecoder().decode(CacheDoc.self, from: data) {
            self.cache = loaded
        } else {
            self.cache = CacheDoc(etag: "", courses: [:])
        }
    }

    func clearActive() {
        activeRevision += 1
        activeCourse = ""
        activeHash = ""
        activeText = ""
        prewarmState = .idle
    }

    /// GET /sync/notes?have=<etag>，成功时更新本地缓存并返回是否有变动。
    @discardableResult
    func refresh(baseURL: String, pass: String) async throws -> Bool {
        let query = cache.etag.isEmpty ? [] : [URLQueryItem(name: "have", value: cache.etag)]
        guard let url = RelayHTTPURL.endpoint(baseURL, path: "/sync/notes", query: query) else {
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
            let courses: [String: DeskNote]?
        }
        let decoded = try JSONDecoder().decode(RespDoc.self, from: data)
        if decoded.changed == false {
            return false
        }
        cache = CacheDoc(etag: decoded.etag ?? "", courses: decoded.courses ?? [:])
        if let encoded = try? JSONEncoder().encode(cache) {
            try? encoded.write(to: cacheURL, options: .atomic)
        }
        return true
    }

    /// 根据课程名按 courseKey / matchDeskCourses 匹配本课的电脑资料（原生无手写资料，hand 为空）。
    func textForCourse(_ subject: String) -> String {
        let trimmed = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !cache.courses.isEmpty else { return "" }

        let deskNames = Array(cache.courses.keys)
        let mapping = matchDeskCourses(local: [trimmed], desk: deskNames)
        if let matchedDesk = deskNames.first(where: { mapping[$0] == trimmed }),
           let raw = cache.courses[matchedDesk]?.text {
            return noteJoin(hand: "", desk: raw, maxChars: ClassroomConstants.notesStoreMaxChars)
        }
        let targetKey = courseKey(trimmed)
        if !targetKey.isEmpty,
           let matchedDesk = deskNames.first(where: { courseKey($0) == targetKey }),
           let raw = cache.courses[matchedDesk]?.text {
            return noteJoin(hand: "", desk: raw, maxChars: ClassroomConstants.notesStoreMaxChars)
        }
        return ""
    }

    /// 供 NoteTextView 使用，与 textForCourse 等价。
    func text(for course: String) -> String {
        textForCourse(course)
    }

    /// 按课名查匹配到的缓存摘要（用于开课前与资料页「这节课」）。
    func matchedSummary(for subject: String) -> NoteSummary? {
        let trimmed = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !cache.courses.isEmpty else { return nil }

        let deskNames = Array(cache.courses.keys)
        let mapping = matchDeskCourses(local: [trimmed], desk: deskNames)
        let matchedKey: String? =
            deskNames.first(where: { mapping[$0] == trimmed })
            ?? {
                let targetKey = courseKey(trimmed)
                guard !targetKey.isEmpty else { return nil }
                return deskNames.first(where: { courseKey($0) == targetKey })
            }()
        guard let key = matchedKey, let note = cache.courses[key] else { return nil }
        let body = noteJoin(hand: "", desk: note.text, maxChars: ClassroomConstants.notesStoreMaxChars)
        let syncedDate: Date? = note.at.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
        return NoteSummary(id: key, chars: body.count, syncedAt: syncedDate)
    }

    /// 开课时把本课资料预热到中转 POST /notes，记录 activeHash。
    func prepare(course: String, baseURL: String, pass: String, hashSupported: Bool) async {
        guard !Task.isCancelled else { return }
        clearActive()
        let revision = activeRevision
        let text = textForCourse(course)
        guard !text.isEmpty else { return }
        activeCourse = course
        activeText = text
        guard hashSupported else { return }

        let localHash = Self.sha256Hex(text)
        activeHash = localHash
        let uploaded = (try? await uploadActive(baseURL: baseURL, pass: pass)) ?? false
        guard !Task.isCancelled, revision == activeRevision else { return }
        prewarmState = uploaded ? .succeeded : .failed
    }

    /// 供预热或 /ask 收到 409 need_notes 时补传一次 POST /notes。
    @discardableResult
    func uploadActive(baseURL: String, pass: String) async throws -> Bool {
        try Task.checkCancellation()
        let revision = activeRevision
        guard !activeText.isEmpty else { return false }
        guard let url = RelayHTTPURL.endpoint(baseURL, path: "/notes") else {
            throw AskHTTPError(status: 0, message: "中转地址格式不对")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue(pass, forHTTPHeaderField: "X-SJ-Pass")
        req.setValue("text/plain; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(activeText.utf8)

        let (data, resp) = try await session.data(for: req)
        try Task.checkCancellation()
        guard revision == activeRevision else { throw CancellationError() }
        guard let http = resp as? HTTPURLResponse else {
            throw AskHTTPError(status: 0, message: "连不上中转")
        }
        let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard http.statusCode == 200 else {
            let msg = (dict["error"] as? String) ?? "HTTP \(http.statusCode)"
            throw AskHTTPError(status: http.statusCode, message: msg)
        }
        let serverHash = (dict["hash"] as? String) ?? ""
        if serverHash != Self.sha256Hex(activeText) {
            activeHash = ""
            return false
        }
        activeHash = serverHash
        prewarmState = .succeeded
        return true
    }

    func fallbackPickedNotes(for subject: String, query: String) -> String {
        let text = (subject == activeCourse && !activeText.isEmpty) ? activeText : textForCourse(subject)
        guard !text.isEmpty else { return "" }
        return pickNotes(text, query: query, maxChars: ClassroomConstants.notesMaxChars)
    }

    private static func sha256Hex(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
