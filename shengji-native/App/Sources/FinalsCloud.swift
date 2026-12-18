import Foundation

struct FinalsRecord: Codable, Equatable {
    let rev: Int
    let value: FinalsValue
}

extension FinalsValue {
    // A star-only update is a patch. The server echoes any earlier grade along
    // with the star. Accept that merged record without discarding the grade.
    func matches(_ remote: FinalsValue) -> Bool {
        if let star, self == FinalsValue(star: star) { return remote.star == star }
        return self == remote
    }
}

private final class FinalsRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

// Reuse one memory-only login session for the current site. No lesson writes,
// transcription, media uploads, arbitrary URLs or forwarding of redirects.
actor FinalsCloud {
    private let site: StudySite
    private let session: URLSession
    private var signedIn = false

    init(site: StudySite) {
        self.site = site
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.urlCredentialStorage = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpShouldSetCookies = true
        cfg.httpCookieAcceptPolicy = .always
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 60
        cfg.waitsForConnectivity = false
        session = URLSession(configuration: cfg, delegate: FinalsRedirectPolicy(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    private func request(_ path: String, id: String? = nil, body: Data? = nil) async throws -> Data {
        try Task.checkCancellation()
        var parts = URLComponents(url: site.root, resolvingAgainstBaseURL: false)
        parts?.path = "/sync/study/" + path
        if let id { parts?.queryItems = [.init(name: "id", value: id)] }
        guard let url = parts?.url else { throw FinalsError.response }
        var req = URLRequest(url: url)
        req.mainDocumentURL = site.root
        if let body {
            req.httpMethod = "POST"
            req.httpBody = body
            req.setValue("1", forHTTPHeaderField: "X-Study")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, raw) = try await session.data(for: req)
        guard let http = raw as? HTTPURLResponse, http.url == url else { throw FinalsError.response }
        if http.statusCode == 401 { signedIn = false }
        guard http.statusCode == 200 else { throw FinalsError.http(http.statusCode) }
        return data
    }

    func connect() async throws {
        guard !signedIn else { return }
        let (settings, code) = RelaySettings.load()
        guard code == 0, !settings.pass.isEmpty, StudySite(settings.url)?.key == site.key
        else { throw FinalsError.http(401) }
        let data = try await request("login", body: JSONEncoder().encode(["pass": settings.pass]))
        struct Receipt: Decodable { let ok: Int }
        guard try JSONDecoder().decode(Receipt.self, from: data).ok == 1 else { throw FinalsError.response }
        signedIn = true
    }

    func records() async throws -> [String: FinalsRecord] {
        struct Snapshot: Decodable { let records: [String: FinalsRecord] }
        let data = try await request("finals")
        return try JSONDecoder().decode(Snapshot.self, from: data).records
    }

    func save(_ key: String, rev: Int, value: FinalsValue) async throws -> FinalsRecord {
        struct Change: Encodable {
            let key: String
            let rev: Int
            let value: FinalsValue
        }
        let data = try await request("finals", body: JSONEncoder().encode(Change(key: key, rev: rev, value: value)))
        let ack = try JSONDecoder().decode(FinalsRecord.self, from: data)
        guard ack.rev >= rev, value.matches(ack.value) else { throw FinalsError.response }
        return ack
    }

    private struct Summary: Decodable {
        let id, status: String
        let has_text, has_summary: Bool
        let count: Int
        var ready: Bool { status == "ready" || has_text || has_summary || count > 0 }
    }

    private func read(_ id: String) async throws -> Data? {
        do { return try await request("course", id: id) }
        catch FinalsError.http(401) { throw FinalsError.http(401) }
        catch FinalsError.http { return nil }
    }

    // Two requests at most. Preserve /state ordering even on out-of-order replies.
    func loadDeck(fallback: FinalsDeck) async throws -> (FinalsDeck, Int) {
        struct Catalog: Decodable { let courses: [Summary]; let finalsPack: String? }
        let index = try await request("state")
        let catalog = try JSONDecoder().decode(Catalog.self, from: index)
        let rows = catalog.courses.filter(\.ready)
        let engine = try FinalsEngine()
        var missing = 0
        var deck = FinalsDeck()
        if catalog.finalsPack != nil {
            let data = try await request("finals-pack")
            deck = try FinalsEngine.personalData(data)
        }
        var seen = Set(deck.items.map(\.id))
        for offset in stride(from: 0, to: rows.count, by: 2) {
            try Task.checkCancellation()
            let first = rows[offset].id
            async let a = read(first)
            let second = offset + 1 < rows.count ? rows[offset+1].id : nil
            let b: Data?
            if let second { b = try await read(second) } else { b = nil }
            let pair: [(String?, Data?)] = [(first, try await a), (second, b)]
            for (courseID, data) in pair {
                guard let id = courseID else { continue }
                let cards: [FinalsItem]
                if let data, let group = try? engine.course(data, id: id) {
                    cards = group
                } else {
                    missing += 1
                    cards = fallback.items.filter { $0.source.courseId == id }
                }
                deck.items.append(contentsOf: cards.filter { seen.insert($0.id).inserted })
            }
        }
        return (deck, missing)
    }
}
