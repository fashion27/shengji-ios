import SwiftUI

// 课程笔记的 Markdown 渲染（方案第 7 节）。
// 支持：1–3 级标题（更深的按 3 级排）、段落、无序和有序列表（含一层嵌套）、加粗、斜体、行内代码、
// 引用、表格、分隔线、代码块。行内格式交给系统 AttributedString(markdown:)，块级元素在这里拆。
// 宽表格和代码块可以横向滑动。同一个组件也用在答案的补充说明上。

struct MDListItem: Hashable {
    var marker: String          // "•" 或 "1."
    var text: String
    var children: [String] = []
}

enum MDBlock: Hashable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case list([MDListItem])
    case quote(String)
    case code(String)
    case table(header: [String], rows: [[String]])
    case rule
}

enum MarkdownParser {
    static func parse(_ source: String) -> [MDBlock] {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [MDBlock] = []
        var para: [String] = []
        var quote: [String] = []
        var items: [MDListItem] = []
        var i = 0

        func flush() {
            if !para.isEmpty { blocks.append(.paragraph(para.joined(separator: "\n"))); para = [] }
            if !quote.isEmpty { blocks.append(.quote(quote.joined(separator: "\n"))); quote = [] }
            if !items.isEmpty { blocks.append(.list(items)); items = [] }
        }

        while i < lines.count {
            let raw = lines[i]
            let line = raw.trimmingCharacters(in: .whitespaces)

            // 代码块
            if line.hasPrefix("```") {
                flush()
                var code: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    code.append(lines[i])
                    i += 1
                }
                blocks.append(.code(code.joined(separator: "\n")))
                i += 1
                continue
            }

            if line.isEmpty { flush(); i += 1; continue }

            // 标题
            if let m = line.firstMatch(of: #/^(#{1,6})\s+(.+?)\s*#*$/#) {
                flush()
                blocks.append(.heading(level: min(3, m.1.count), text: String(m.2)))
                i += 1
                continue
            }

            // 分隔线
            let compact = line.replacingOccurrences(of: " ", with: "")
            if compact.count >= 3, Set(compact).count == 1, let c = compact.first, "-*_".contains(c) {
                flush()
                blocks.append(.rule)
                i += 1
                continue
            }

            // 表格：这一行有 |，下一行是 |---|
            if line.contains("|"), i + 1 < lines.count,
               lines[i + 1].trimmingCharacters(in: .whitespaces).wholeMatch(of: #/\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)*\|?/#) != nil {
                flush()
                let header = cells(line)
                var rows: [[String]] = []
                i += 2
                while i < lines.count, lines[i].contains("|"), !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                    rows.append(cells(lines[i]))
                    i += 1
                }
                blocks.append(.table(header: header, rows: rows))
                continue
            }

            // 引用
            if line.hasPrefix(">") {
                if !para.isEmpty || !items.isEmpty { let q = quote; quote = []; flush(); quote = q }
                quote.append(String(line.dropFirst()).trimmingCharacters(in: .whitespaces))
                i += 1
                continue
            }

            // 列表（缩进 2 格以上算上一项的子项）
            if let m = raw.firstMatch(of: #/^(\s*)([-*+]|\d+[.)、])\s+(.*)$/#) {
                if !para.isEmpty || !quote.isEmpty { let keep = items; items = []; flush(); items = keep }
                let indent = m.1.count
                let marker = String(m.2)
                let text = String(m.3)
                if indent >= 2, !items.isEmpty {
                    items[items.count - 1].children.append(text)
                } else {
                    let isOrdered = marker.first?.isNumber == true
                    let shown = isOrdered ? String(marker.dropLast()) + "." : "•"
                    items.append(MDListItem(marker: shown, text: text))
                }
                i += 1
                continue
            }

            // 普通段落
            if !items.isEmpty || !quote.isEmpty { flush() }
            para.append(line)
            i += 1
        }
        flush()
        return blocks
    }

    private static func cells(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") { s.removeLast() }
        return s.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// 行内格式：加粗、斜体、行内代码、链接
    static func inline(_ s: String) -> AttributedString {
        (try? AttributedString(
            markdown: s,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        )) ?? AttributedString(s)
    }

    /// 去掉行内标记后的纯文字，用于目录和匹配
    static func plain(_ s: String) -> String {
        String(inline(s).characters)
    }
}

struct MarkdownView: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(MarkdownParser.parse(text).enumerated()), id: \.offset) { _, block in
                MarkdownBlockView(block: block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MarkdownBlockView: View {
    let block: MDBlock
    var highlight: String = ""

    var body: some View {
        switch block {
        case let .heading(level, text):
            Text(inline(text))
                .font(level == 1 ? .title2.bold() : level == 2 ? .title3.weight(.semibold) : .headline)
                .padding(.top, level == 1 ? 8 : 6)
                .accessibilityAddTraits(.isHeader)

        case let .paragraph(text):
            Text(inline(text))
                .lineSpacing(6)
                .textSelection(.enabled)

        case let .list(items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    bullet(item.marker, item.text)
                    ForEach(Array(item.children.enumerated()), id: \.offset) { _, child in
                        bullet("◦", child).padding(.leading, 22)
                    }
                }
            }

        case let .quote(text):
            HStack(alignment: .top, spacing: 12) {
                Capsule().fill(.tertiary).frame(width: 3)
                Text(inline(text))
                    .lineSpacing(6)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .fixedSize(horizontal: false, vertical: true)

        case let .code(text):
            ScrollView(.horizontal) {
                Text(text)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
                    .padding(12)
            }
            .background(.fill.tertiary, in: .rect(cornerRadius: 12))

        case let .table(header, rows):
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    GridRow {
                        ForEach(Array(header.enumerated()), id: \.offset) { _, h in
                            Text(inline(h)).font(.subheadline.weight(.semibold))
                        }
                    }
                    Divider().gridCellUnsizedAxes(.horizontal)
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        GridRow {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                Text(inline(cell)).font(.subheadline)
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }

        case .rule:
            Divider().padding(.vertical, 4)
        }
    }

    private func bullet(_ marker: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(marker)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(minWidth: 14, alignment: .leading)
            Text(inline(text))
                .lineSpacing(5)
                .textSelection(.enabled)
        }
    }

    /// 页内查找命中的文字加底色
    private func inline(_ s: String) -> AttributedString {
        var out = MarkdownParser.inline(s)
        guard !highlight.isEmpty else { return out }
        var start = out.startIndex
        while let r = out[start...].range(of: highlight, options: .caseInsensitive) {
            out[r].backgroundColor = Color.yellow.opacity(0.35)
            start = r.upperBound
        }
        return out
    }
}
