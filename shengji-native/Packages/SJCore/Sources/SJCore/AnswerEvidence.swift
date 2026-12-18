import Foundation

/// 只解读最终一行的来源标签，不修改 ParsedAnswer、Mark 或导出文件。
/// 摘录用于回看输入材料。它不能证明发言者身份或结论的真实性。
public struct AnswerEvidence: Equatable {
    public let title: String
    public let excerpt: String?
    public let kind: BasisKind

    private static let labels: [String: (title: String, kind: BasisKind)] = [
        "字幕原句": ("字幕原句", .ok),
        "资料原句": ("资料原句", .doc),
        "首句见字幕": ("仅首句见字幕", .ok),
        "首句见资料": ("仅首句见资料", .doc),
        "⚠ 相关字幕": ("相关字幕 · 待核对", .warn),
        "⚠ 相关资料": ("相关资料 · 待核对", .warn)
    ]

    public init(_ basis: String, answer: String? = nil) {
        let raw = basis.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = raw.split(separator: "｜", maxSplits: 1, omittingEmptySubsequences: false)
        if parts.count == 2, let label = Self.labels[String(parts[0])],
           raw.rangeOfCharacter(from: CharacterSet.controlCharacters.union(.newlines)) == nil {
            let quote = String(parts[1]).trimmingCharacters(in: .whitespaces)
            if !quote.isEmpty, quote.unicodeScalars.count <= 96 {
                // 旧记录或传输异常时，标签与实际回答不符就降级，不把相似句当原句。
                if let answer, label.kind != .warn,
                   !Self.corresponds(quote, to: answer, leadOnly: parts[0].hasPrefix("首句")) {
                    self.init("依据待核对", .warn)
                    return
                }
                self.init(label.title, label.kind, quote)
                return
            }
        }
        switch raw {
        case "", "待核实", "待核对", "⚠ 待核对": self.init("依据待核对", .warn)
        case "⚠ 画面待核对": self.init("画面待核对", .warn)
        case "⚠ 未附图": self.init("未附图 · 待核对", .warn)
        case "⚠ 更正待核对": self.init("更正待核对", .warn)
        case "⚠ 仅见摘要": self.init("仅见摘要 · 待核对", .warn)
        case "⚠ 来源冲突": self.init("来源冲突 · 待核对", .warn)
        case "⚠ 与历史回答重合": self.init("与历史回答重合 · 待核对", .warn)
        case "⚠ 一般知识", "课上没讲到，以下是一般知识", "一般知识":
            self.init("一般知识 · 待核对", .warn)
        default:
            // 旧版曾由模型直接给出「课上讲过」等标签，没有可对照的原文。
            self.init("模型标注 · 待核对", .warn)
        }
    }

    private static func corresponds(_ quote: String, to answer: String, leadOnly: Bool) -> Bool {
        var text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        if leadOnly, let end = text.range(of: #"[。！？!?\r\n]+|\.(?=\s|$)"#, options: .regularExpression) {
            text = String(text[..<end.upperBound])
        }
        func key(_ s: String) -> String {
            s.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: #"[。.!！]+$"#, with: "", options: .regularExpression)
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        let source = key(quote)
        return !source.isEmpty && source == key(text)
    }

    private init(_ title: String, _ kind: BasisKind, _ excerpt: String? = nil) {
        self.title = title
        self.kind = kind
        self.excerpt = excerpt
    }
}
