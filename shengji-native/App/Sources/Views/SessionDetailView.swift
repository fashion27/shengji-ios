import ImageIO
import QuickLook
import SJCore
import SwiftUI
import UIKit

// 设计稿 7「一节课的详情」。从「记录」推进来的二级页，标签栏和上课附属条照常显示。
// 顶部内嵌播放器；「提纲」「完整字幕」「暂停段补录（仅有暂停时出现）」；课堂问答、课堂回顾、照片、云端交接。

struct SessionDetailView: View {
    /// 一条更正在课上的第几秒（按出题时刻减开课时刻）
    static func fixElapsed(_ fix: OutlineFix, in session: ClassSession) -> Int {
        let t0 = Int64((session.startedAt.timeIntervalSince1970 * 1000).rounded())
        return max(0, Int((fix.atMs - t0) / 1000))
    }

    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI
    /// 进来时的那份；之后按课程 ID 取最新存档（课末补记写盘后页面跟着更新）
    private let initial: ClassSession
    private var session: ClassSession {
        controller.historySessions.first(where: { $0.id == initial.id }) ?? initial
    }

    init(controller: ClassController, ui: ClassUI, session: ClassSession) {
        self.controller = controller
        self.ui = ui
        self.initial = session
    }

    @Environment(\.dismiss) private var dismiss
    @StateObject private var player = SessionPlayer()
    @State private var photoURLs: [URL] = []
    @State private var hasTranscript = false
    @State private var previewURL: URL?
    @State private var confirmDelete = false

    @State private var exporting = false
    @State private var exportError = ""
    @State private var sharePayload: ExportPayload?
    @State private var pendingCleanup: ExportPayload?
    /// 当前推入的子页。用它区分「进子页」和「离开详情页」：进提纲、字幕不停播，进补录只暂停
    @State private var child: Child?

    private enum Child: Hashable {
        case outline
        case transcript
        case gaps
    }

    /// 正在录音。课间暂停不算：继续上课前会先收到停止回放广播
    private var recordingNow: Bool {
        controller.isRunning || controller.audioRunning
    }

    /// 正在准备开课或恢复录音：这段时间一律不能回放
    private var preparingNow: Bool {
        controller.statusText == "准备中" || controller.statusText == "恢复中"
    }

    private var title: String { displayCourseName(session.title.isEmpty ? "未命名的课" : session.title) }

    private var subtitle: String {
        let start = session.startedAt
        let end = session.parts.last?.endedAt ?? start
        return "\(relativeDayText(start)) \(hourMinute.string(from: start))–\(hourMinute.string(from: end))"
    }

    private var indexedMarks: [(offset: Int, element: Mark)] {
        session.marks.enumerated().filter { isRealMark($0.element) && $0.element.error.isEmpty }
    }
    private var qaMarks: [(offset: Int, element: Mark)] { indexedMarks.filter { $0.element.kind != "recap" } }
    private var recapMarks: [(offset: Int, element: Mark)] { indexedMarks.filter { $0.element.kind == "recap" } }
    private var outlineItems: [OutlineItem] { session.outline.flatMap { parseOutline($0.text)?.items } ?? [] }
    private var outlinePartial: Bool { session.outline?.partial == true }
    private var hasGaps: Bool { !StudyGapAudio.gaps(in: session).isEmpty }

    private var markers: [PlayerMarker] {
        session.marks.compactMap { m in
            if m.kind == "photo" {
                return PlayerMarker(id: m.id, seconds: recordingOffset(of: m, in: session, skipping: player.skippedFiles), kind: .photo)
            }
            if isRealMark(m), m.error.isEmpty, !(m.name ?? "").isEmpty {
                return PlayerMarker(id: m.id, seconds: recordingOffset(of: m, in: session, skipping: player.skippedFiles), kind: .rollcall)
            }
            return nil
        }
    }

    var body: some View {
        List {
            Section {
                PlayerCard(
                    player: player,
                    markers: markers,
                    recordingTitle: controller.displayTitle,
                    onReload: {
                        player.reload(sessionId: session.id, urls: controller.audioURLs(for: session))
                    }
                )
                .padding(.vertical, 6)
            }

            if !outlineItems.isEmpty || outlinePartial || hasTranscript || hasGaps {
                Section {
                    // 下课补记没补完、甚至一份提纲都没出来时也给入口，提示才看得到
                    if !outlineItems.isEmpty || outlinePartial {
                        childRow("提纲", systemImage: "list.bullet") { child = .outline }
                    }
                    if hasTranscript {
                        childRow("完整字幕", systemImage: "captions.bubble") { child = .transcript }
                    }
                    if hasGaps {
                        childRow("暂停段补录", systemImage: "waveform.badge.plus") { child = .gaps }
                            .disabled(controller.isInClass || controller.audioRunning || controller.statusText == "准备中")
                    }
                }
            }

            Section("课堂问答") {
                if qaMarks.isEmpty {
                    Text("这节课没有问答")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(qaMarks, id: \.element.id) { item in
                        markRow(item)
                    }
                }
            }

            if !recapMarks.isEmpty {
                Section("课堂回顾") {
                    ForEach(recapMarks, id: \.element.id) { item in
                        markRow(item)
                    }
                }
            }

            if !photoURLs.isEmpty {
                Section("照片 · \(photoURLs.count)") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                        ForEach(photoURLs, id: \.self) { url in
                            Button {
                                previewURL = url
                            } label: {
                                PhotoCell(url: url, time: photoTime(url))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                }
            }

            StudyArchiveSection(controller: controller, study: controller.study, session: session)

            if !exportError.isEmpty {
                Section {
                    Text(exportError).foregroundStyle(.red)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("分享本节资料包", systemImage: "square.and.arrow.up") { runExport(raw: false) }
                    .disabled(exporting)
                Menu("更多", systemImage: "ellipsis") {
                    Button("只导出录音和标记", systemImage: "waveform") { runExport(raw: true) }
                    Button("删除这节课", systemImage: "trash", role: .destructive) { confirmDelete = true }
                        .disabled(controller.study.activeID == session.id)
                }
            }
        }
        .navigationDestination(item: $child) { destination in
            Group {
                switch destination {
                case .outline:
                    OutlineView(
                        items: outlineItems,
                        title: title,
                        partial: outlinePartial,
                        fixes: session.ended ? (session.outline?.fixes ?? []) : [],
                        fixMinute: { fix in Self.fixElapsed(fix, in: session) / 60 },
                        fixOffset: { fix in
                            playbackOffset(forElapsed: Self.fixElapsed(fix, in: session), in: session,
                                           skipping: player.skippedFiles)
                        },
                        offset: { playbackOffset(forElapsed: $0.a * 60, in: session, skipping: player.skippedFiles) }
                    ) { sec in player.seek(to: Double(sec)) }
                case .transcript:
                    TranscriptTextView(
                        title: title,
                        text: controller.transcriptText(for: session),
                        fileURL: controller.transcriptFileURL(for: session)
                    )
                case .gaps:
                    StudyGapView(controller: controller, study: controller.study, session: session)
                }
            }
            // 返回详情页时 child 已被清空；停在子页时切走（如换标签页）child 仍在，此时暂停
            .onDisappear {
                if child != nil { player.pause() }
            }
        }
        .task(id: session.id) {
            photoURLs = controller.photoURLs(for: session)
            hasTranscript = controller.hasTranscript(for: session)
            player.load(sessionId: session.id, urls: controller.audioURLs(for: session))
        }
        .onChange(of: [recordingNow, controller.settings.useRecordCategory, preparingNow], initial: true) { _, state in
            player.setRecording(state[0], recordOnly: state[1], preparing: state[2])
        }
        // 进提纲、字幕时继续播；进补录页先暂停，免得和补录试听同时出声；
        // 返回列表或切到别的标签页就暂停，页面销毁时播放器随之释放
        .onDisappear {
            switch child {
            case .outline?, .transcript?:
                break
            case .gaps?, nil:
                player.pause()
            }
        }
        .quickLookPreview($previewURL, in: photoURLs)
        .sheet(item: $sharePayload, onDismiss: {
            pendingCleanup?.cleanup()
            pendingCleanup = nil
        }) { payload in
            ShareSheet(items: payload.items) {
                payload.cleanup()
                if pendingCleanup?.id == payload.id { pendingCleanup = nil }
                if sharePayload?.id == payload.id { sharePayload = nil }
            }
        }
        .confirmationDialog("删除这节课？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                player.unload()
                if controller.deleteHistorySession(session) {
                    dismiss()
                }
            }
        } message: {
            Text("录音、照片、字幕、补录和问答都会从本机删除，不能恢复。")
        }
    }

    /// 进子页的一行，外观和 NavigationLink 一致
    private func childRow(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label(title, systemImage: systemImage)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .tint(.primary)
    }

    // MARK: 问答一行：蓝色时间跳到那一刻，整行打开答案

    private func markRow(_ item: (offset: Int, element: Mark)) -> some View {
        let m = item.element
        let sec = recordingOffset(of: m, in: session, skipping: player.skippedFiles)
        let called = !(m.name ?? "").isEmpty
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            Button(recordingClock(sec)) {
                player.seek(to: Double(sec))
            }
            .font(.subheadline.monospacedDigit())
            .buttonStyle(.borderless)
            .frame(minWidth: 52, minHeight: 44, alignment: .leading)
            .accessibilityLabel("跳到 \(recordingClock(sec))")

            Button {
                controller.reopenArchived(session, at: item.offset)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    if called {
                        Label("被点名", systemImage: "hand.raised.fill")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.orange)
                    }
                    Text(questionText(m))
                        .lineLimit(2)
                    if let preview = answerPreview(m) {
                        Text(preview)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }

    private func questionText(_ m: Mark) -> String {
        if m.kind == "recap" {
            let q = m.question.hasPrefix("在讲：") ? String(m.question.dropFirst(3)) : m.question
            return q.isEmpty ? "最近几分钟" : q
        }
        return m.question.isEmpty ? "没听清的问题" : m.question
    }

    private func answerPreview(_ m: Mark) -> String? {
        if m.kind == "recap" {
            let s = m.answer.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "；")
            return s.isEmpty ? nil : s
        }
        let split = splitLead(m.answer)
        let s = split.lead.isEmpty ? m.answer : split.lead
        return s.isEmpty ? nil : s
    }

    /// 照片的拍摄时间（录音时长）
    private func photoTime(_ url: URL) -> String? {
        guard let m = session.marks.first(where: { $0.kind == "photo" && ($0.imageFile.map { url.path.hasSuffix($0) } ?? false) }) else { return nil }
        return recordingClock(recordingOffset(of: m, in: session, skipping: player.skippedFiles))
    }

    private func runExport(raw: Bool) {
        exportError = ""
        exporting = true
        Task {
            do {
                let payload = raw
                    ? try await controller.buildRawExport(for: session)
                    : try await controller.buildArchivePackage(for: session)
                pendingCleanup = payload
                sharePayload = payload
            } catch {
                exportError = "导出失败：\(error.localizedDescription)"
            }
            exporting = false
        }
    }
}

// MARK: 提纲

struct OutlineView: View {
    let items: [OutlineItem]
    let title: String
    /// 下课补记没补完：有一段字幕还没整理进提纲
    var partial = false
    /// 下课时还没改进提纲（或改了但没法确认）的老师改口、撤回（课上不提示，下课还剩着才列出）（五审 M15）
    var fixes: [OutlineFix] = []
    var fixMinute: (OutlineFix) -> Int = { _ in 0 }
    var fixOffset: (OutlineFix) -> Int = { _ in 0 }
    /// 提纲条目在播放器里的位置（秒），已扣掉课间暂停
    let offset: (OutlineItem) -> Int
    let onSeek: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var showAllFixes = false

    var body: some View {
        List {
            if partial {
                // 未定稿的最后一句可能只在待整理里，不承诺完整字幕一定有它
                Label(items.isEmpty ? "这节课的提纲没整理出来：下课补记没有完成，已定稿的字幕可在完整字幕里查看"
                                    : "部分未整理：有一段字幕没来得及并进提纲，已定稿的部分可在完整字幕里查看",
                      systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            if !fixes.isEmpty {
                // 完整字幕只记每句第一次定稿的原话：改口和撤回在这里列明细（五审 M15）
                Label("有 \(fixes.count) 处改口或撤回可能没改进提纲，以下面为准",
                      systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                Section("老师后来改口或撤回") {
                    let sorted = fixes.sorted { ($0.atMs, $0.key) < ($1.atMs, $1.key) }
                    ForEach(Array((showAllFixes ? sorted : Array(sorted.prefix(5))).enumerated()), id: \.offset) { _, fix in
                        fixRow(fix)
                    }
                    if sorted.count > 5 && !showAllFixes {
                        Button("展开全部 \(sorted.count) 条") { showAllFixes = true }
                            .font(.subheadline)
                    }
                }
            }
            Section {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    row(item)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("提纲")
        .navigationSubtitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func fixRow(_ fix: OutlineFix) -> some View {
        let withdrawn = fix.new.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return Button {
            onSeek(fixOffset(fix))
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("第 \(fixMinute(fix)) 分钟 · \(withdrawn ? "撤回" : "改口")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(fix.sent == true ? "已发送，未确认" : "未改进提纲")
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(fix.sent == true ? Color.secondary.opacity(0.2) : Color.orange.opacity(0.18),
                                    in: .rect(cornerRadius: 6))
                        .foregroundStyle(fix.sent == true ? Color.secondary : Color.orange)
                    Spacer()
                    Text("播放 ›").font(.caption).foregroundStyle(.tint)
                }
                Text(fix.old)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .strikethrough(true, color: .orange)
                Text(withdrawn ? "这句已撤回" : "→ \(fix.new)")
                    .font(.subheadline)
                    .foregroundStyle(withdrawn ? .secondary : .primary)
            }
            .padding(.vertical, 2)
        }
        .tint(.primary)
        .accessibilityLabel("第 \(fixMinute(fix)) 分钟，\(withdrawn ? "撤回" : "改口")：\(fix.old)\(withdrawn ? "，已撤回" : "，改为 \(fix.new)")")
    }

    private func row(_ item: OutlineItem) -> some View {
            Button {
                onSeek(offset(item))
                dismiss()
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(item.topic).font(.headline)
                        Spacer()
                        Text(recordingClock(offset(item)))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.tint)
                    }
                    if !item.points.isEmpty {
                        Text(item.points.joined(separator: "；"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }
            .tint(.primary)
    }
}

// MARK: 照片

private struct PhotoCell: View {
    let url: URL
    let time: String?
    @State private var thumbnail: UIImage?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Color.clear
                .aspectRatio(4 / 3, contentMode: .fit)
                .overlay {
                    if let thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .scaledToFill()
                            .brightness(scheme == .dark ? -0.12 : 0)
                    } else {
                        Rectangle().fill(.fill.tertiary)
                    }
                }
                .clipShape(.rect(cornerRadius: 12))
            if let time {
                Text(time)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityLabel(time.map { "照片，\($0)" } ?? "照片")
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
