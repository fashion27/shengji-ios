import Foundation

/// 按字节 0x0A（\n）切分的 NDJSON 流解码器：
/// 跨 TCP 分包的残余字节保留在缓冲区中，集齐完整一行后再做 UTF-8 解码，避免多字节汉字被截断。
public struct NDJSONLineDecoder {
    private var buffer = Data()

    public init() {}

    /// 喂入一段新收到的字节，返回其中已经完整的非空行（不含换行符）。
    public mutating func push(_ chunk: Data) -> [String] {
        guard !chunk.isEmpty else { return [] }
        buffer.append(chunk)

        var lines: [String] = []
        var searchStart = buffer.startIndex

        while let nl = buffer[searchStart...].firstIndex(of: 0x0A) {
            var lineEnd = nl
            if lineEnd > searchStart, buffer[buffer.index(before: lineEnd)] == 0x0D {
                lineEnd = buffer.index(before: lineEnd)
            }
            if lineEnd > searchStart {
                let slice = buffer[searchStart..<lineEnd]
                let text = Self.decode(slice)
                if !text.isEmpty {
                    lines.append(text)
                }
            }
            searchStart = buffer.index(after: nl)
        }

        if searchStart > buffer.startIndex {
            if searchStart == buffer.endIndex {
                buffer.removeAll(keepingCapacity: true)
            } else {
                buffer = Data(buffer[searchStart...])
            }
        }
        return lines
    }

    /// 流结束时吐出最后一行（即使末尾没有换行符）。
    public mutating func finish() -> [String] {
        guard !buffer.isEmpty else { return [] }
        defer { buffer.removeAll(keepingCapacity: false) }
        var end = buffer.endIndex
        if end > buffer.startIndex, buffer[buffer.index(before: end)] == 0x0D {
            end = buffer.index(before: end)
        }
        guard end > buffer.startIndex else { return [] }
        let text = Self.decode(buffer[buffer.startIndex..<end])
        return text.isEmpty ? [] : [text]
    }

    /// 非法 UTF-8 的行不替换成 �：交给 AskStreamEvent 当损坏记录，整次请求失败
    public static let corruptLine = "\u{0}corrupt"

    private static func decode(_ slice: Data) -> String {
        guard let s = String(data: Data(slice), encoding: .utf8) else { return corruptLine }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: false)
    }
}
