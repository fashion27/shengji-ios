import Foundation

// 课程名只在显示时清理：去掉末尾的班级、专业括号，保留（上）（下）这类分册标记。
// 匹配课表、匹配资料、保存文件仍然用原名，避免两个班的同名课混在一起。
//
//   美国历史（xx班）            → 美国历史
//   美国历史（xx班/xx专业）     → 美国历史
//   美国历史（上）（xx班）      → 美国历史（上）
//   高等数学（上）              → 高等数学（上）
//   （xx班）                    → （xx班）   去掉后什么都不剩，就显示原名
//   C++（面向对象）程序设计     → 不变        中间的括号保留

func displayCourseName(_ raw: String) -> String {
    let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return raw }

    var out = name
    while let range = trailingBracketRange(in: out) {
        let inner = out[range].dropFirst().dropLast()
            .trimmingCharacters(in: .whitespaces)
        if isVolumeMark(inner) { break }
        let rest = out[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
        if rest.isEmpty { break }
        out = rest
    }
    return out
}

private let closingBrackets: Set<Character> = ["）", ")", "】", "]"]
private let openingBrackets: Set<Character> = ["（", "(", "【", "["]

private func trailingBracketRange(in s: String) -> Range<String.Index>? {
    guard let last = s.last, closingBrackets.contains(last) else { return nil }
    let closeIdx = s.index(before: s.endIndex)
    guard let openIdx = s[..<closeIdx].lastIndex(where: { openingBrackets.contains($0) }) else { return nil }
    // 括号里再套括号的不处理，原样显示
    if s[s.index(after: openIdx)..<closeIdx].contains(where: { closingBrackets.contains($0) }) { return nil }
    return openIdx..<s.endIndex
}

private let volumeMark = try! NSRegularExpression(
    pattern: #"^(上|中|下|[一二三四五六七八九十]+|\d+|[ⅠⅡⅢⅣⅤⅥⅦⅧⅨⅩ]+|[IVX]+)(册|部分)?$"#
)

private func isVolumeMark(_ s: String) -> Bool {
    let ns = s as NSString
    return volumeMark.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) != nil
}
