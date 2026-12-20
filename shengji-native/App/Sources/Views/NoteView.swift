import SJCore
import SwiftUI

// 设计稿 8「课程笔记」。从「资料」或答案里的出处推进来的二级页，标签栏和上课附属条照常显示。
// 完整渲染 Markdown。正在讲的小节：标题旁写「正在讲」，左边一条细蓝线；滚远了才在顶部出现「回到正在讲」。
// 工具栏：目录；「⋯」里是页内查找（和全局搜索分开）。

struct NoteView: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI
    let course: String
    /// 从答案的出处进来时，要停在的小节
    let focus: String?

    @State private var blocks: [MDBlock] = []
    @State private var nowVisible = true
    @State private var finding = false
    @State private var query = ""

    private var summary: NotesSync.NoteSummary? { controller.noteSummary(for: course) }

    private var headings: [(index: Int, level: Int, text: String)] {
        blocks.enumerated().compactMap { i, b in
            if case let .heading(level, text) = b { return (i, level, MarkdownParser.plain(text)) }
            return nil
        }
    }

    /// 正在讲的小节：只在这门课正在上时才有
    private var nowRange: Range<Int>? {
        guard controller.isInClass,
              courseKey(controller.session?.title ?? "") == courseKey(course),
              let topic = controller.nowTopic?.topic, !topic.isEmpty,
              let h = headings.last(where: { matches($0.text, topic) })
        else { return nil }
        let end = headings.first(where: { $0.index > h.index && $0.level <= h.level })?.index ?? blocks.count
        return h.index..<end
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(blocks.enumerated()), id: \.offset) { i, block in
                        blockView(i, block)
                            .id(i)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            }
            .overlay(alignment: .top) {
                if let r = nowRange, !nowVisible {
                    Button("回到正在讲", systemImage: "arrow.up") {
                        withAnimation { proxy.scrollTo(r.lowerBound, anchor: .top) }
                    }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.glass)
                    .padding(.top, 8)
                }
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu("目录", systemImage: "list.bullet") {
                        ForEach(headings, id: \.index) { h in
                            Button(String(repeating: "    ", count: max(0, h.level - 1)) + h.text) {
                                withAnimation { proxy.scrollTo(h.index, anchor: .top) }
                            }
                        }
                    }
                    .disabled(headings.isEmpty)
                    Menu("更多", systemImage: "ellipsis") {
                        Button("在笔记中查找", systemImage: "magnifyingglass") { finding = true }
                        Button("拷贝全文", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = controller.noteText(for: course)
                        }
                    }
                }
            }
            .searchable(text: $query, isPresented: $finding, placement: .navigationBarDrawer(displayMode: .always), prompt: "在笔记中查找")
            .onSubmit(of: .search) { jumpToMatch(proxy) }
            .onChange(of: query) { _, _ in jumpToMatch(proxy) }
            .task(id: course) {
                blocks = MarkdownParser.parse(controller.noteText(for: course))
                try? await Task.sleep(for: .milliseconds(50))
                if let focus, let h = headings.first(where: { matches($0.text, focus) }) {
                    proxy.scrollTo(h.index, anchor: .top)
                } else if let r = nowRange {
                    proxy.scrollTo(r.lowerBound, anchor: .top)
                }
            }
        }
        .overlay {
            if blocks.isEmpty {
                ContentUnavailableView("这门课还没有笔记", systemImage: "doc.text")
            }
        }
        .navigationTitle(displayCourseName(course))
        .navigationSubtitle(summary.map { "笔记 · " + noteSubtitle($0) } ?? "笔记")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func blockView(_ i: Int, _ block: MDBlock) -> some View {
        let inNow = nowRange?.contains(i) ?? false
        let isNowHeading = nowRange?.lowerBound == i
        Group {
            if isNowHeading, case let .heading(level, text) = block {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    MarkdownBlockView(block: .heading(level: level, text: text), highlight: query)
                    Text("正在讲")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tint)
                }
                .onScrollVisibilityChange { nowVisible = $0 }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("正在讲：\(MarkdownParser.plain(text))")
            } else {
                MarkdownBlockView(block: block, highlight: query)
            }
        }
        .overlay(alignment: .leading) {
            if inNow {
                Capsule()
                    .fill(.tint)
                    .frame(width: 3)
                    .padding(.vertical, -6)
                    .offset(x: -12)
                    .accessibilityHidden(true)
            }
        }
    }

    private func jumpToMatch(_ proxy: ScrollViewProxy) {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        if let i = blocks.firstIndex(where: { text(of: $0).localizedCaseInsensitiveContains(q) }) {
            withAnimation { proxy.scrollTo(i, anchor: .top) }
        }
    }

    private func text(of b: MDBlock) -> String {
        switch b {
        case let .heading(_, t), let .paragraph(t), let .quote(t), let .code(t): return t
        case let .list(items): return items.map { ([$0.text] + $0.children).joined(separator: " ") }.joined(separator: " ")
        case let .table(h, rows): return (h + rows.flatMap { $0 }).joined(separator: " ")
        case .rule: return ""
        }
    }

    /// 小节标题和提纲主题（或答案出处）对得上吗。「5.3 二叉树的遍历」先去掉编号再比。
    private func matches(_ heading: String, _ target: String) -> Bool {
        let h = heading.replacing(#/^[\d.、第章节\s]+/#, with: "")
        let t = target.replacing(#/^[\d.、第章节\s]+/#, with: "")
        guard h.count >= 2, t.count >= 2 else { return false }
        return h.contains(t) || t.contains(h)
    }
}
