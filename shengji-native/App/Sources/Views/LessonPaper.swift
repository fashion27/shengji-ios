import ImageIO
import SJCore
import SwiftUI
import UIKit

enum LessonPaperTab: String, CaseIterable, Identifiable {
    case outline
    case transcript
    case qa
    case photos

    var id: String { rawValue }

    var title: String {
        switch self {
        case .outline: return "提纲"
        case .transcript: return "字幕"
        case .qa: return "问答"
        case .photos: return "照片"
        }
    }

    var icon: String {
        switch self {
        case .outline: return "list.bullet.rectangle"
        case .transcript: return "captions.bubble"
        case .qa: return "hand.raised"
        case .photos: return "photo"
        }
    }
}

/// 课节详情纸卡内的四页（提纲 / 字幕 / 问答 / 照片）与底部胶囊切换条。
struct LessonPaperSwitcher: View {
    @Binding var selected: LessonPaperTab
    let blockColor: RGB

    var body: some View {
        let accent = Color(rgb: blockColor)
        HStack(spacing: 4) {
            ForEach(LessonPaperTab.allCases) { tab in
                let active = selected == tab
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        selected = tab
                    }
                } label: {
                    if active {
                        HStack(spacing: 6) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 16, weight: .semibold))
                            Text(tab.title)
                                .font(.system(size: 16, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(maxHeight: .infinity)
                        .background(accent, in: Capsule())
                    } else {
                        VStack(spacing: 2) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 16, weight: .medium))
                            Text(tab.title)
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(Color.sub)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .frame(height: 56)
        .background(Color.buttonFill, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
    }
}

struct LessonOutlinePage: View {
    let session: ClassSession
    @ObservedObject var player: SessionPlayer
    let blockColor: RGB
    let onSeekAndPlay: (Int) -> Void

    @State private var fixesExpanded = false
    @State private var userDragging = false

    private var items: [OutlineItem] {
        session.outline.flatMap { parseOutline($0.text)?.items } ?? []
    }

    private var partial: Bool {
        session.outline?.partial == true
    }

    private var fixes: [OutlineFix] {
        session.ended ? (session.outline?.fixes ?? []) : []
    }

    private var activeIndex: Int? {
        guard player.isPlaying || player.current > 0 else { return nil }
        for (idx, item) in items.enumerated() {
            let start = playbackOffset(forElapsed: item.a * 60, in: session, skipping: player.skippedFiles)
            let end = playbackOffset(forElapsed: item.b * 60, in: session, skipping: player.skippedFiles)
            if Int(player.current) >= start && Int(player.current) < max(start + 1, end) {
                return idx
            }
        }
        return nil
    }

    private var bannerText: String? {
        if partial && !fixes.isEmpty {
            return "没整理完 · \(fixes.count) 处改口"
        } else if partial {
            return "没整理完"
        } else if !fixes.isEmpty {
            return "有 \(fixes.count) 处改口"
        }
        return nil
    }

    private func cnIndex(_ i: Int) -> String {
        let numerals = ["一", "二", "三", "四", "五", "六", "七", "八", "九", "十", "十一", "十二", "十三", "十四", "十五"]
        if i >= 0 && i < numerals.count { return "\(numerals[i])、" }
        return "\(i + 1)、"
    }

    var body: some View {
        let accent = Color(rgb: blockColor)
        if items.isEmpty && !partial && fixes.isEmpty {
            Text("没有提纲")
                .font(.system(size: 16))
                .foregroundStyle(Color.sub)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        if let bannerText {
                            VStack(alignment: .leading, spacing: 8) {
                                Button {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        fixesExpanded.toggle()
                                    }
                                } label: {
                                    HStack {
                                        Image(systemName: "exclamationmark.triangle.fill")
                                            .font(.footnote)
                                        Text(bannerText)
                                            .font(.system(size: 14, weight: .semibold))
                                        Spacer()
                                        if !fixes.isEmpty {
                                            Image(systemName: fixesExpanded ? "chevron.up" : "chevron.down")
                                                .font(.caption.weight(.semibold))
                                        }
                                    }
                                    .foregroundStyle(Color(rgb: RGB(r: 0x6B, g: 0x4A, b: 0x00)))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 10)
                                    .background(Color(rgb: RGB(r: 0xFB, g: 0xEB, b: 0xCB)), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                .buttonStyle(.plain)

                                if fixesExpanded {
                                    ForEach(Array(fixes.sorted { ($0.atMs, $0.key) < ($1.atMs, $1.key) }.enumerated()), id: \.offset) { _, fix in
                                        let elapsed = SessionDetailView.fixElapsed(fix, in: session)
                                        let withdrawn = fix.new.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                        Button {
                                            let sec = playbackOffset(forElapsed: elapsed, in: session, skipping: player.skippedFiles)
                                            onSeekAndPlay(sec)
                                        } label: {
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text("第 \(elapsed / 60) 分钟 · \(withdrawn ? "撤回" : "改口")")
                                                    .font(.caption)
                                                    .foregroundStyle(Color.sub)
                                                Text(fix.old)
                                                    .font(.subheadline)
                                                    .foregroundStyle(Color.sub)
                                                    .strikethrough(true, color: Color.warnOnPaper)
                                                Text(withdrawn ? "这句已撤回" : "→ \(fix.new)")
                                                    .font(.subheadline)
                                                    .foregroundStyle(Color.ink)
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 8)
                                            .background(Color.buttonFill.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }

                        ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                            let isActive = activeIndex == idx
                            let sec = playbackOffset(forElapsed: item.a * 60, in: session, skipping: player.skippedFiles)

                            Button {
                                onSeekAndPlay(sec)
                            } label: {
                                HStack(alignment: .top, spacing: 0) {
                                    if isActive {
                                        RoundedRectangle(cornerRadius: 1.5)
                                            .fill(accent)
                                            .frame(width: 3)
                                            .padding(.trailing, 8)
                                    }
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack(alignment: .firstTextBaseline) {
                                            Text("\(cnIndex(idx))\(item.movie ? "【片段】" : "")\(item.topic)")
                                                .font(.system(size: 17, weight: .bold))
                                                .foregroundStyle(Color.ink)
                                                .multilineTextAlignment(.leading)
                                            Spacer(minLength: 8)
                                            Text("\(item.a) 分")
                                                .font(.system(size: 12).monospacedDigit())
                                                .foregroundStyle(Color.sub)
                                        }
                                        ForEach(item.points, id: \.self) { point in
                                            HStack(alignment: .top, spacing: 8) {
                                                Text("•")
                                                    .font(.system(size: 16))
                                                    .foregroundStyle(Color.sub)
                                                Text(point)
                                                    .font(.system(size: 16))
                                                    .foregroundStyle(Color.ink)
                                                    .lineSpacing(16 * 0.35)
                                                    .multilineTextAlignment(.leading)
                                            }
                                            .padding(.leading, 28)
                                        }
                                    }
                                }
                                .padding(.vertical, 8)
                                .padding(.horizontal, isActive ? 10 : 4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    isActive ? accent.opacity(0.10) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                            }
                            .buttonStyle(.plain)
                            .id(idx)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, 84)
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 4)
                        .onChanged { _ in userDragging = true }
                        .onEnded { _ in userDragging = false }
                )
                .onChange(of: activeIndex) { _, idx in
                    guard let idx, !userDragging else { return }
                    withAnimation(.easeInOut(duration: 0.25)) {
                        proxy.scrollTo(idx, anchor: .center)
                    }
                }
            }
        }
    }
}

struct LessonTranscriptPage: View {
    let text: String

    var body: some View {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            Text("没有字幕")
                .font(.system(size: 16))
                .foregroundStyle(Color.sub)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                Text(trimmed)
                    .font(.system(size: 16))
                    .foregroundStyle(Color.ink)
                    .lineSpacing(6)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, 84)
            }
        }
    }
}

struct LessonQAPage: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var player: SessionPlayer
    let session: ClassSession
    let blockColor: RGB
    let onSeekAndPlay: (Int) -> Void

    private var indexedMarks: [(offset: Int, element: Mark)] {
        session.marks.enumerated().filter { isRealMark($0.element) && $0.element.error.isEmpty }
    }
    private var qaMarks: [(offset: Int, element: Mark)] { indexedMarks.filter { $0.element.kind != "recap" } }
    private var recapMarks: [(offset: Int, element: Mark)] { indexedMarks.filter { $0.element.kind == "recap" } }

    var body: some View {
        if qaMarks.isEmpty && recapMarks.isEmpty {
            Text("没有问答")
                .font(.system(size: 16))
                .foregroundStyle(Color.sub)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(qaMarks, id: \.element.id) { item in
                        row(item)
                    }
                    if !recapMarks.isEmpty {
                        Text("课堂回顾")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color.sub)
                            .padding(.top, 8)
                        ForEach(recapMarks, id: \.element.id) { item in
                            row(item)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 84)
            }
        }
    }

    private func row(_ item: (offset: Int, element: Mark)) -> some View {
        let m = item.element
        let sec = recordingOffset(of: m, in: session, skipping: player.skippedFiles)
        let called = !(m.name ?? "").isEmpty
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Button(recordingClock(sec)) {
                onSeekAndPlay(sec)
            }
            .font(.system(size: 13).monospacedDigit())
            .foregroundStyle(Color(rgb: blockColor))
            .frame(minWidth: 46, minHeight: 36, alignment: .leading)
            .buttonStyle(.plain)

            Button {
                controller.reopenArchived(session, at: item.offset)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        if called {
                            Image(systemName: "hand.raised.fill")
                                .font(.footnote)
                                .foregroundStyle(Color.warnOnPaper)
                        }
                        Text(m.kind == "recap"
                             ? (m.question.hasPrefix("在讲：") ? String(m.question.dropFirst(3)) : (m.question.isEmpty ? "最近几分钟" : m.question))
                             : (m.question.isEmpty ? "没听清的问题" : m.question))
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color.ink)
                            .lineLimit(2)
                    }
                    let preview = answerPreview(m)
                    if !preview.isEmpty {
                        Text(preview)
                            .font(.system(size: 14))
                            .foregroundStyle(Color.sub)
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 4)
    }

    private func answerPreview(_ m: Mark) -> String {
        if m.kind == "recap" {
            return m.answer.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "；")
        }
        let split = splitLead(m.answer)
        return split.lead.isEmpty ? m.answer : split.lead
    }
}

struct LessonPhotosPage: View {
    let session: ClassSession
    @ObservedObject var player: SessionPlayer
    let photoURLs: [URL]
    let onPreview: (URL) -> Void

    var body: some View {
        if photoURLs.isEmpty {
            Text("没有照片")
                .font(.system(size: 16))
                .foregroundStyle(Color.sub)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(photoURLs, id: \.self) { url in
                        Button {
                            onPreview(url)
                        } label: {
                            LessonPhotoCell(url: url, time: photoTime(url))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 84)
            }
        }
    }

    private func photoTime(_ url: URL) -> String? {
        guard let m = session.marks.first(where: { $0.kind == "photo" && ($0.imageFile.map { url.path.hasSuffix($0) } ?? false) }) else {
            return nil
        }
        return recordingClock(recordingOffset(of: m, in: session, skipping: player.skippedFiles))
    }
}

private struct LessonPhotoCell: View {
    let url: URL
    let time: String?
    @State private var thumbnail: UIImage?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color.clear
                .aspectRatio(4 / 3, contentMode: .fit)
                .overlay {
                    if let thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Rectangle().fill(Color.buttonFill)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            if let time {
                Text(time)
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.55), in: Capsule())
                    .padding(4)
            }
        }
        .task(id: url) {
            guard thumbnail == nil else { return }
            let target = url
            thumbnail = await Task.detached(priority: .utility) { () -> UIImage? in
                guard let src = CGImageSourceCreateWithURL(target as CFURL, nil) else { return nil }
                let opts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 360,
                ]
                return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary).map { UIImage(cgImage: $0) }
            }.value
        }
    }
}
