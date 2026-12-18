import AVFoundation
import SJCore
import SwiftUI
import UniformTypeIdentifiers

private func gapClock(_ milliseconds: Int) -> String {
    let seconds = milliseconds / 1000
    return String(format: "%02d:%02d.%03d", seconds / 60, seconds % 60, milliseconds % 1000)
}

private extension StudyGap {
    var label: String {
        let fmt = DateFormatter()
        fmt.dateFormat = Calendar.current.isDate(start, inSameDayAs: end) ? "HH:mm:ss" : "MM/dd HH:mm:ss"
        return "\(fmt.string(from: start)) – \(fmt.string(from: end))"
    }
}

/// 原有存档、原始入库回执与补录版独立。只有选择提交时才把选定的音频交给工作台。
@MainActor
struct StudyGapView: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var study: StudyHandoff
    let session: ClassSession
    private let store = SessionStore()
    @State private var clips: [StudyGapClip] = []
    @State private var error = ""
    @State private var loaded = false
    @State private var requested: StudyMode?
    @State private var exportTask: Task<Void, Never>?
    @State private var share: ExportPayload?
    @State private var pendingCleanup: ExportPayload?

    private var gaps: [StudyGap] { StudyGapAudio.gaps(in: session) }
    private var blocked: Bool {
        controller.isInClass || controller.audioRunning || controller.statusText == "准备中" || study.activeID != nil
    }
    private var address: String { controller.settings.url }
    private var receipt: StudyHandoff.Receipt? {
        study.mixReceipt(session.id, clips: clips, address: address)
    }

    @State private var editing: StudyGap?
    @StateObject private var playback = StudyPlayback()

    var body: some View {
        List {
            Section("暂停时段") {
                ForEach(Array(gaps.enumerated()), id: \.element.afterPart) { index, gap in
                    Button {
                        playback.stop()
                        editing = gap
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("缺口 \(index + 1) · \(gapClock(gap.lengthMS))")
                                    .font(StudyUI.body.monospacedDigit())
                                Text(gap.label).foregroundStyle(StudyUI.text2)
                                if let clip = clips.first(where: { $0.afterPart == gap.afterPart }) {
                                    Text("\(clip.sourceLabel) · 已补 \(gapClock(clip.durationMS))")
                                    if clip.durationMS < gap.lengthMS {
                                        Text("还差 \(gapClock(gap.lengthMS - clip.durationMS))")
                                            .foregroundStyle(StudyUI.text2)
                                    }
                                }
                            }
                            .font(StudyUI.small.monospacedDigit())
                            Spacer()
                            StudyStatusPill(title: "补录", symbol: "waveform.badge.plus")
                        }
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(blocked || exportTask != nil || !loaded)
                }
            }
            if !clips.isEmpty {
                Section {
                    Label("已合成 · 原课保留", systemImage: "checkmark.circle")
                    StudyListenBar(playback: playback, controller: controller, session: session)
                        .disabled(blocked || exportTask != nil)
                    Button {
                        playback.stop()
                        export()
                    } label: {
                        HStack {
                            Label("导出合成录音", systemImage: "square.and.arrow.up")
                            Spacer()
                            if exportTask != nil { ProgressView() }
                        }
                        .frame(minHeight: 44)
                    }
                    .disabled(blocked || exportTask != nil)
                }
                cloudSection
            }
            if !error.isEmpty {
                Label(error, systemImage: "exclamationmark.circle").font(StudyUI.small)
            }
        }
        .studyList()
        .navigationTitle("补录")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            do {
                error = ""
                clips = try StudyGapAudio.clips(for: session, store: store)
                loaded = true
                playback.load(session, controller: controller, mix: !clips.isEmpty)
            } catch {
                loaded = false
                self.error = (error as? GapAudioError)?.text ?? "补录草稿读取失败"
            }
        }
        .onChange(of: blocked) { _, locked in
            if locked {
                exportTask?.cancel()
                playback.stop()
                editing = nil
                requested = nil
            }
        }
        .onDisappear {
            exportTask?.cancel()
            playback.stop()
        }
        .sheet(item: $editing, onDismiss: {
            playback.load(session, controller: controller, mix: !clips.isEmpty)
        }) { gap in
            NavigationStack {
                GapEditor(controller: controller, study: study, session: session, store: store,
                          gap: gap, clips: $clips)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("关闭") { editing = nil } }
                    }
            }
            .studyPanel()
        }
        .sheet(item: $share, onDismiss: {
            pendingCleanup?.cleanup()
            pendingCleanup = nil
        }) { payload in
            ShareSheet(items: payload.items) {
                payload.cleanup()
                if pendingCleanup?.id == payload.id { pendingCleanup = nil }
                if share?.id == payload.id { share = nil }
            }
        }
        .sheet(item: $requested) { mode in
            UploadConfirmation(mode: mode, quantity: "\(clips.count) 段补录 · \(session.parts.count) 段原录音") {
                guard !blocked, !clips.isEmpty else { return }
                controller.shareStudyGaps(session, clips: clips, mode: mode)
            }
        }
    }

    private var cloudSection: some View {
        Section {
            if study.activeID == session.id {
                StudyProgress(study: study)
            } else if let receipt, !receipt.courseID.isEmpty,
                      let link = StudySite(address)?.link(receipt.courseID) {
                Link(destination: link) {
                    Label("在网页版打开补录课次", systemImage: "arrow.up.right.square")
                }
                .disabled(blocked)
            } else if StudySite(address) == nil || controller.settings.pass.isEmpty {
                Button("设置云端") { controller.modal = .settings }
            } else {
                if let issue = study.mixIssue(session.id, clips: clips, address: address) {
                    Label(issue, systemImage: "exclamationmark.circle").font(StudyUI.small)
                }
                if let receipt {
                    Button {
                        playback.stop()
                        requested = receipt.mode
                    } label: {
                        StudyStatusPill(title: "续传", symbol: "arrow.clockwise")
                    }
                    .disabled(blocked || exportTask != nil)
                } else {
                    Menu {
                        Button("精转") { playback.stop(); requested = .asr }
                        Button("精转并整理") { playback.stop(); requested = .full }
                    } label: {
                        Label("上传云端", systemImage: "icloud.and.arrow.up").frame(minHeight: 44)
                    }
                    .disabled(blocked || exportTask != nil)
                }
            }
        }
    }

    private func export() {
        guard !blocked, exportTask == nil else { return }
        error = ""
        exportTask = Task {
            defer { exportTask = nil }
            do {
                let payload = try await StudyGapAudio.merged(session, store: store, clips: clips)
                guard !Task.isCancelled, !blocked else { payload.cleanup(); return }
                pendingCleanup = payload
                share = payload
            } catch {
                if !Task.isCancelled {
                    self.error = (error as? GapAudioError)?.text ?? "合并失败，请检查原录音与可用空间。"
                }
            }
        }
    }
}

@MainActor
private struct GapEditor: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var study: StudyHandoff
    let session: ClassSession
    let store: SessionStore
    let gap: StudyGap
    @Binding var clips: [StudyGapClip]

    @Environment(\.dismiss) private var dismiss
    @State private var kind = "watch"
    @State private var picking = false
    @State private var source: StudyGapSource?
    @State private var startMS = 0
    @State private var durationMS = 0
    @State private var error = ""
    @State private var working = ""
    @State private var job: Task<Void, Never>?
    @State private var player: AVAudioPlayer?
    @State private var stopTimer: Task<Void, Never>?
    @State private var previewFile: URL?
    @State private var samples: [CGFloat] = []
    @State private var deleting = false
    @State private var replacing = false

    private var existing: StudyGapClip? { clips.first { $0.afterPart == gap.afterPart } }
    private var blocked: Bool {
        controller.isInClass || controller.audioRunning || controller.statusText == "准备中" || study.activeID != nil
    }
    private var maxLength: Int { min(gap.lengthMS, max(0, (source?.endMS ?? 0) - startMS)) }
    private var busy: Bool { job != nil || blocked }

    var body: some View {
        List {
            Section {
                Text(gap.label).monospacedDigit()
                LabeledContent("最多补入", value: gapClock(gap.lengthMS))
            } header: {
                Text("第 \(gap.afterPart + 1) 段后")
            }
            if let existing { savedSection(existing) }
            Section {
                Picker("素材来源", selection: $kind) {
                    Text("手表录音").tag("watch")
                    Text("平板录屏").tag("ipad")
                }
                .pickerStyle(.segmented)
                .frame(minHeight: 44)
                Button {
                    stop()
                    picking = true
                } label: {
                    Label(source == nil ? "选取文件" : "换文件", systemImage: "folder")
                }
                if let source {
                    Text(source.url.lastPathComponent)
                        .lineLimit(2)
                        .foregroundStyle(.secondary)
                    LabeledContent("结束", value: gapClock(source.endMS))
                }
            } header: {
                Text("来源")
            }
            .disabled(busy)
            if let source { trimSection(source) }

            if !working.isEmpty {
                HStack {
                    ProgressView()
                    Text(working)
                }
            }
            if !error.isEmpty { Text(error).foregroundStyle(StudyUI.text).font(.footnote) }
        }
        .studyList()
        .navigationTitle("裁剪")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $picking,
                      allowedContentTypes: [.audio, .movie, .mpeg4Movie, .quickTimeMovie],
                      allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { choose(url) }
            case .failure:
                error = "无法读取文件，请重新选择。"
            }
        }
        .onChange(of: blocked) { _, locked in
            if locked {
                cancelWork()
                source = nil
            }
        }
        .onDisappear {
            cancelWork()
            source = nil
        }
        .alert("移除这一段补录？", isPresented: $deleting) {
            Button("移除", role: .destructive) { remove() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅移除本机草稿。")
        }
        .alert("替换这段补录？", isPresented: $replacing) {
            Button("替换") { save() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅替换草稿。")
        }
    }

    private func savedSection(_ clip: StudyGapClip) -> some View {
        Section("已保存") {
            Text("\(clip.sourceLabel) · 从 \(gapClock(clip.sourceStartMS)) 起 · 共 \(gapClock(clip.durationMS))")
                .font(.footnote.monospacedDigit())
            Button(player == nil ? "试听已存片段" : "停止试听") {
                if player != nil { stop() } else {
                    do { try play(clip.fileURL(in: session, store: store)) }
                    catch { self.error = "无法播放本机补录文件。" }
                }
            }
            .disabled(busy)
            Button("移除补录") { deleting = true }
                .disabled(busy)
        }
    }

    private func trimSection(_ file: StudyGapSource) -> some View {
        Section {
            rangeControl("起点", value: startMS, minimum: file.firstMS, maximum: file.endMS - 1) { ms in
                let extend = durationMS == maxLength
                startMS = ms
                durationMS = extend ? maxLength : min(durationMS, maxLength)
            }
            rangeControl("时长", value: durationMS, minimum: 1, maximum: maxLength) { ms in
                durationMS = ms
            }
            if durationMS < gap.lengthMS {
                Text("仍有 \(gapClock(gap.lengthMS - durationMS)) 未补")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if !samples.isEmpty {
                GeometryReader { box in
                    Path { path in
                        for (i, level) in samples.enumerated() {
                            let x = (CGFloat(i) + 0.5) * box.size.width / 60
                            let h = max(1, level * box.size.height / 2)
                            path.move(to: CGPoint(x: x, y: box.size.height / 2 - h))
                            path.addLine(to: CGPoint(x: x, y: box.size.height / 2 + h))
                        }
                    }
                    .stroke(StudyUI.accent, lineWidth: 1.5)
                }
                .frame(height: 60)
                .accessibilityLabel("试听波形")
            }
            Button(player == nil ? "试听" : "停止试听") {
                if player != nil { stop() } else { preview(file) }
            }
            Button(existing == nil ? "本机合成" : "替换并合成") {
                stop()
                if existing == nil { save() } else { replacing = true }
            }
            .foregroundStyle(Color.sjAccent)
        } header: {
            Text("裁剪")
        }
        .disabled(busy)
    }

    private func rangeControl(_ label: String, value: Int, minimum: Int, maximum: Int,
                              action: @escaping (Int) -> Void) -> some View {
        let bounds = (Double(minimum) / 1000)...(Double(maximum) / 1000)
        let seconds = Binding<Double>(
            get: { Double(value) / 1000 },
            set: { next in
                guard next.isFinite else { return }
                let bounded = min(Double(maximum), max(Double(minimum), next * 1000))
                stop()
                samples = []
                action(Int(bounded.rounded()))
            }
        )
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(label)
                Spacer()
                Text(gapClock(value))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if maximum > minimum {
                Slider(value: seconds, in: bounds)
                    .frame(minHeight: 44)
                    .accessibilityLabel(label)
            }
            HStack {
                TextField("秒数", value: seconds, format: .number.precision(.fractionLength(0...3)))
                    .keyboardType(.decimalPad)
                    .accessibilityLabel("\(label)的秒数")
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                Text("秒").foregroundStyle(.secondary)
                Stepper(label, value: seconds, in: bounds, step: 1)
                    .labelsHidden()
            }
        }
        .padding(.vertical, 4)
    }

    private func run(_ text: String, _ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        stop()
        error = ""
        working = text
        job = Task {
            defer {
                working = ""
                job = nil
            }
            do {
                try Task.checkCancellation()
                try await action()
            } catch {
                if !Task.isCancelled {
                    self.error = (error as? GapAudioError)?.text ?? "无法处理音频，请确认文件已下载、可播放且本机空间足够。"
                }
            }
        }
    }

    private func choose(_ url: URL) {
        run("读取音轨…") {
            let file = try await StudyGapSource.open(url)
            try Task.checkCancellation()
            guard !blocked else { return }
            source = file
            samples = []
            startMS = file.firstMS
            durationMS = min(gap.lengthMS, file.endMS - file.firstMS)
        }
    }

    private func preview(_ file: StudyGapSource) {
        run("准备试听…") {
            let result = try await StudyGapAudio.extract(file, startMS: startMS,
                                                         durationMS: min(15_000, durationMS), gap: gap)
            previewFile = result.file
            guard !Task.isCancelled, !blocked else { stop(); return }
            do { try play(result.file) } catch { stop(); throw error }
        }
    }

    private func play(_ url: URL) throws {
        guard !blocked else { return }
        let sound = try AVAudioPlayer(contentsOf: url)
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try audio.setActive(true)
        sound.isMeteringEnabled = true
        samples = []
        guard sound.play() else {
            try? audio.setActive(false, options: .notifyOthersOnDeactivation)
            throw GapAudioError("无法播放所选片段。")
        }
        player = sound
        stopTimer = Task {
            while sound.isPlaying && !Task.isCancelled {
                sound.updateMeters()
                let db = max(-60, min(0, sound.peakPower(forChannel: 0)))
                samples = Array(samples.suffix(59)) + [CGFloat((db + 60) / 60)]
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            if !Task.isCancelled { stop() }
        }
    }

    private func stop() {
        stopTimer?.cancel()
        stopTimer = nil
        if let sound = player {
            sound.stop()
            player = nil
            if !controller.isInClass && !controller.audioRunning && controller.statusText != "准备中" {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
        if let previewFile {
            try? FileManager.default.removeItem(at: previewFile)
            self.previewFile = nil
        }
    }

    private func cancelWork() {
        job?.cancel()
        stop()
    }

    private func save() {
        guard let file = source else { return }
        run("正在保存补录…") {
            let result = try await StudyGapAudio.extract(file, startMS: startMS, durationMS: durationMS, gap: gap)
            defer { try? FileManager.default.removeItem(at: result.file) }
            try Task.checkCancellation()
            guard !blocked else { return }
            clips = try StudyGapAudio.update(session, store: store, gap: gap,
                                              replacement: (result.file, kind, startMS, result.duration))
            dismiss()
        }
    }

    private func remove() {
        guard !busy else { return }
        stop()
        do {
            clips = try StudyGapAudio.update(session, store: store, gap: gap, replacement: nil)
            dismiss()
        } catch {
            self.error = (error as? GapAudioError)?.text ?? "未能移除补录，请检查本机文件。"
        }
    }
}
