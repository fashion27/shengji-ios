import Foundation

/// 短句只作提示。明确称呼、引用、例题及带数字的内容均继续按通常的课堂文本处理。
public enum ContextHints {
    private static let separators = try! NSRegularExpression(pattern: #"[\s，,]+|[。.!！?？]+$"#)
    private static let example = try! NSRegularExpression(
        pattern: #"举例|例子|比如|例如|引用|台词|下一句|这句话|这段话|对话|翻译|转述|分析|原话|老师说|老师问|听一下|请听|跟我读|朗读|假设|提问是|问题是|问的是|我问你|怎么说"#
    )
    private static let checks = try! NSRegularExpression(
        pattern: #"^(?:这个|这里|刚才|这一步|这一点)?(?:同学们|大家|你们)?(?:都|现在)?(?:明白了吗|清楚了吗|知道了吗|听清了吗|能听清吗|能听见吗|听得见吗|能看到吗|看得见吗|看清了吗|看明白了吗)$"#
    )
    private static let meals = try! NSRegularExpression(
        pattern: #"^(?=今天|等会|待会|下课|中午|晚上|午饭|晚饭|午餐|晚餐|咱们|我们|你们|你)(?:今天|等会儿?|待会儿?|下课后?)?(?:中午|晚上|午饭|晚饭|午餐|晚餐)?(?:咱们|我们|你们|你)?(?:一起)?(?:去)?(?:吃什么|吃啥|去哪吃饭?|去哪里吃饭?|点什么外卖|要不要一起吃饭|要不要点外卖|去食堂吗)(?:呢|啊|呀)?$"#
    )
    private static let delivery = try! NSRegularExpression(pattern: #"^(?:你的外卖到了吗|要不要帮你拿外卖|帮我拿一下外卖)$"#)

    public static func isAside(_ text: String, seq: Int, atMs: Int64,
                               sentences: [TranscriptSentence], nameHit: @autoclosure () -> Bool) -> Bool {
        guard !text.isEmpty, text.utf16.count <= 48 else { return false }
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let line = separators.stringByReplacingMatches(
            in: input, range: NSRange(input.startIndex..., in: input), withTemplate: ""
        )
        guard !line.isEmpty, line.utf16.count <= 24,
              line.unicodeScalars.allSatisfy({ (0x4E00...0x9FA5).contains($0.value) }),
              [checks, meals, delivery].contains(where: {
                  $0.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
              }), !nameHit() else { return false }
        if let prev = sentences.last(where: { $0.seq != seq && $0.fin && !$0.text.isEmpty }),
           !prev.movie, atMs - prev.atMs <= 15_000 {
            let tail = String(decoding: prev.text.utf16.suffix(48), as: UTF16.self)
            if example.firstMatch(in: tail, range: NSRange(tail.startIndex..., in: tail)) != nil { return false }
        }
        return true
    }

    /// 仅给本机资料检索构造副本。若全句都是提示区、偏移异常或多听未给区间，使用原文。
    public static func notesQuery(front: String, tail: String, focus: [String: [[Int]]]?) -> String {
        let raw = front + tail
        guard let focus, !focus.isEmpty else { return raw }
        var words: [String] = []
        for (key, text) in [("front", front), ("tail", tail)] {
            let units = text.utf16
            let length = units.count
            var start = text.startIndex
            var offset = 0
            // Foundation can round a range starting inside a surrogate pair.
            // Reject that offset before slicing so a bad hint never corrupts the query.
            func validBoundary(_ index: Int) -> Bool {
                index == length || !(0xDC00...0xDFFF).contains(units[units.index(units.startIndex, offsetBy: index)])
            }
            for span in focus[key] ?? [] {
                guard span.count == 3, [1, 2, 4].contains(span[2]), span[0] >= offset,
                      span[0] <= length, span[1] > 0, span[1] <= length - span[0],
                      validBoundary(span[0]), validBoundary(span[0] + span[1]),
                      let range = Range(NSRange(location: span[0], length: span[1]), in: text),
                      range.lowerBound >= start else { return raw }
                if range.lowerBound > start { words.append(String(text[start..<range.lowerBound])) }
                start = range.upperBound
                offset = span[0] + span[1]
            }
            if start < text.endIndex { words.append(String(text[start...])) }
        }
        let result = words.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? raw : result
    }
}
