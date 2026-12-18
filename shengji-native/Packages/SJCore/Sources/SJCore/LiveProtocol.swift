import Foundation

/// 把用户输入的中转地址规范成可直接建连的 /live WebSocket 地址。
public enum LiveURL {
    public static func make(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }

        let lower = trimmed.lowercased()
        let normalized: String
        if lower.hasPrefix("wss://") || lower.hasPrefix("ws://") {
            normalized = trimmed
        } else if lower.hasPrefix("https://") {
            normalized = "wss://" + trimmed.dropFirst("https://".count)
        } else if lower.hasPrefix("http://") {
            normalized = "ws://" + trimmed.dropFirst("http://".count)
        } else if trimmed.contains("://") {
            return nil
        } else {
            normalized = "wss://" + trimmed
        }

        guard var comps = URLComponents(string: normalized),
              let host = comps.host, !host.isEmpty
        else {
            return nil
        }

        var path = comps.path
        while path.hasSuffix("/") {
            path.removeLast()
        }
        if path.isEmpty {
            path = "/live"
        } else if !path.hasSuffix("/live") {
            path += "/live"
        }
        comps.path = path
        comps.fragment = nil
        return comps.url
    }
}

/// 手机连上 /live 后发给中转的第一条 JSON 消息。
public struct LiveHello: Encodable, Equatable {
    public let pass: String
    public let names: [String]
    public let subject: String

    public init(pass: String, names: [String] = [], subject: String = "") {
        self.pass = pass
        self.names = names
        self.subject = String(subject.prefix(60))
    }

    public func encodedText() throws -> String {
        let data = try JSONEncoder().encode(self)
        return String(decoding: data, as: UTF8.self)
    }
}

/// 中转推给手机的 /live 消息。
public enum LiveMessage: Equatable {
    case ok
    case hb(every: Int?)
    case sentence(id: Int, text: String, fin: Bool)
    case err(msg: String, code: String?, fatal: Bool)
    case bye(reason: String, fatal: Bool)
    case unknown

    public static func parse(_ text: String) -> LiveMessage {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data, options: []),
              let dict = obj as? [String: Any],
              let t = dict["t"] as? String
        else {
            return .unknown
        }

        switch t {
        case "ok":
            return .ok
        case "hb":
            return .hb(every: strictInt(dict["every"]))
        case "s":
            guard let id = strictInt(dict["id"]) else { return .unknown }
            let body = (dict["text"] as? String) ?? ""
            let fin = strictBool(dict["fin"])
            return .sentence(id: id, text: body, fin: fin)
        case "err":
            let msg = (dict["msg"] as? String) ?? ""
            let code = dict["code"] as? String
            let fatal = strictBool(dict["fatal"])
            return .err(msg: msg, code: code, fatal: fatal)
        case "bye":
            let reason = (dict["reason"] as? String) ?? ""
            let fatal = strictBool(dict["fatal"])
            return .bye(reason: reason, fatal: fatal)
        default:
            return .unknown
        }
    }

    private static func strictInt(_ raw: Any?) -> Int? {
        guard let raw else { return nil }
        if let num = raw as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() {
            return nil
        }
        return raw as? Int
    }

    private static func strictBool(_ raw: Any?) -> Bool {
        guard let raw else { return false }
        if let num = raw as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() {
            return num.boolValue
        }
        return (raw as? Bool) ?? false
    }
}
