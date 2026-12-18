import AVFoundation
import Combine
import SJCore
import SwiftUI

/// 仅在课后持有播放器。按原段定位，补录独立成段，不改写主录音、问答或转写的时间。
@MainActor
final class StudyPlayback: NSObject, ObservableObject, AVAudioPlayerDelegate {
    private struct Track {
        let part: Int
        let supplement: Bool
        let url: URL
    }

    @Published private(set) var playing = false
    @Published private(set) var composed = false
    @Published private(set) var available = false
    @Published private(set) var hasMix = false
    @Published private(set) var title = "本机音频"
    @Published private(set) var error = ""
    private weak var controller: ClassController?
    private var player: AVAudioPlayer?
    private var tracks: [Track] = []
    private var cursor = 0

    private var blocked: Bool {
        guard let controller else { return true }
        return controller.isInClass || controller.audioRunning || controller.statusText == "准备中"
    }

    func load(_ session: ClassSession, controller: ClassController, mix: Bool = false) {
        stop()
        self.controller = controller
        let store = SessionStore()
        let clips = (try? StudyGapAudio.clips(for: session, store: store)) ?? []
        hasMix = !clips.isEmpty
        composed = mix && hasMix
        tracks = []
        for part in session.parts {
            if part.bytes > 0, part.file.hasSuffix(".m4a"), !part.file.contains("/") {
                tracks.append(Track(part: part.idx, supplement: false,
                                    url: store.audioURL(sessionId: session.id, fileName: part.file)))
            }
            if composed, let clip = clips.first(where: { $0.afterPart == part.idx }) {
                tracks.append(Track(part: part.idx, supplement: true, url: clip.fileURL(in: session, store: store)))
            }
        }
        cursor = 0
        available = !tracks.isEmpty
        title = available ? "本机音频" : "仅文本"
        error = ""
    }

    func toggle() {
        guard !blocked else { return }
        if playing {
            player?.pause()
            playing = false
        } else if let player {
            playing = player.play()
            if !playing { error = "无法播放录音" }
        } else {
            play(at: cursor, second: 0)
        }
    }

    func seek(part: Int, second: Int) {
        guard let index = tracks.firstIndex(where: { !$0.supplement && $0.part == part }) else {
            error = "未找到对应录音"
            return
        }
        play(at: index, second: second)
    }

    private func play(at index: Int, second: Int) {
        guard !blocked, tracks.indices.contains(index), second >= 0 else { return }
        let track = tracks[index]
        stop()
        do {
            let p = try AVAudioPlayer(contentsOf: track.url)
            guard Double(second) < p.duration else {
                error = "时间超出原录音"
                return
            }
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try audio.setActive(true)
            player = p
            cursor = index
            p.delegate = self
            p.currentTime = Double(second)
            guard p.play() else { throw GapAudioError("无法播放") }
            playing = true
            error = ""
            title = track.supplement ? "补录 · 第 \(track.part + 1) 段后" : "本机音频 · 第 \(track.part + 1) 段"
        } catch {
            stop()
            self.error = "无法播放录音"
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, let current = self.player, ObjectIdentifier(current) == id else { return }
            if flag, !self.blocked, self.tracks.indices.contains(self.cursor + 1) {
                self.play(at: self.cursor + 1, second: 0)
            } else {
                self.stop()
                self.cursor = 0
                self.title = "本机音频"
                if !flag { self.error = "播放中断" }
            }
        }
    }

    func stop() {
        player?.delegate = nil
        player?.stop()
        if player != nil && !blocked {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        player = nil
        playing = false
    }
}

struct StudyListenBar: View {
    @ObservedObject var playback: StudyPlayback
    @ObservedObject var controller: ClassController
    let session: ClassSession

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if playback.hasMix {
                Picker("录音版本", selection: Binding(
                    get: { playback.composed },
                    set: { playback.load(session, controller: controller, mix: $0) }
                )) {
                    Text("原始").tag(false)
                    Text("合成").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(minHeight: 44)
            }
            if playback.available {
                Button { playback.toggle() } label: {
                    HStack {
                        Image(systemName: playback.playing ? "pause.fill" : "play.fill")
                        Text(playback.title).font(StudyUI.secondary)
                        Spacer()
                        if !playback.error.isEmpty {
                            Text(playback.error).font(StudyUI.small).foregroundStyle(StudyUI.text2)
                        }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel((playback.playing ? "暂停" : "回听") + playback.title)
            }
        }
        .padding(.horizontal, 16)
        .background(StudyUI.bg)
        .disabled(controller.isInClass || controller.audioRunning || controller.statusText == "准备中")
    }
}
