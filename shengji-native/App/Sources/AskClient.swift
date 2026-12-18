import Foundation
import SJCore

struct AskHTTPError: LocalizedError {
    let status: Int
    let message: String

    var errorDescription: String? {
        message.isEmpty ? "请求失败（HTTP \(status)）" : message
    }
}

struct RelayHealthInfo: Equatable {
    var ok = false
    var version = ""
    var notes = false
    var notesHash = false
    var img = false
    var kindsOk = false
    var gate = false
    var outline = false
    var schedule = false
    var sync = false
}

/// 负责与中转 /health、/ask（NDJSON 流式）通信。
final class AskClient {
    private let session: URLSession

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 90
        self.session = URLSession(configuration: cfg)
    }

    func health(baseURL: String, pass: String) async throws -> RelayHealthInfo {
        guard let url = RelayHTTPURL.endpoint(baseURL, path: "/health") else {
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
        let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard http.statusCode == 200 else {
            let msg = (dict["error"] as? String) ?? "HTTP \(http.statusCode)"
            throw AskHTTPError(status: http.statusCode, message: msg)
        }
        let kinds = (dict["kinds"] as? [String]) ?? []
        return RelayHealthInfo(
            ok: (dict["ok"] as? Bool) ?? true,
            version: (dict["version"] as? String) ?? "",
            notes: (dict["notes"] as? Bool) ?? false,
            notesHash: (dict["notesHash"] as? Bool) ?? false,
            img: (dict["img"] as? Bool) ?? false,
            kindsOk: kinds.contains("followup") && kinds.contains("recap"),
            gate: (dict["gate"] as? Bool) ?? false,
            outline: (dict["outline"] as? Bool) ?? false,
            schedule: (dict["schedule"] as? Bool) ?? false,
            sync: (dict["sync"] as? Bool) ?? false
        )
    }

    /// POST /ask 并逐行消费 NDJSON（经过 SJCore.NDJSONLineDecoder 按 0x0A 切分，防半个汉字截断）。
    func streamAsk(
        baseURL: String,
        pass: String,
        body: AskBody,
        onEvent: @escaping (AskStreamEvent) async -> Void
    ) async throws {
        guard let url = RelayHTTPURL.endpoint(baseURL, path: "/ask") else {
            throw AskHTTPError(status: 0, message: "中转地址格式不对")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue(pass, forHTTPHeaderField: "X-SJ-Pass")
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(body)

        let (bytes, resp) = try await session.bytes(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw AskHTTPError(status: 0, message: "连不上中转")
        }

        if http.statusCode != 200 {
            var errData = Data()
            for try await b in bytes {
                errData.append(b)
                if errData.count >= 8192 { break }
            }
            let dict = (try? JSONSerialization.jsonObject(with: errData)) as? [String: Any]
            let msg = (dict?["error"] as? String) ?? "HTTP \(http.statusCode)"
            throw AskHTTPError(status: http.statusCode, message: msg)
        }

        var decoder = NDJSONLineDecoder()
        var chunk = Data()
        chunk.reserveCapacity(256)

        for try await b in bytes {
            try Task.checkCancellation()
            chunk.append(b)
            if b == 0x0A || chunk.count >= 256 {
                let lines = decoder.push(chunk)
                chunk.removeAll(keepingCapacity: true)
                for line in lines {
                    await onEvent(AskStreamEvent.parse(line: line))
                }
            }
        }
        if !chunk.isEmpty {
            for line in decoder.push(chunk) {
                await onEvent(AskStreamEvent.parse(line: line))
            }
        }
        for line in decoder.finish() {
            await onEvent(AskStreamEvent.parse(line: line))
        }
    }
}
