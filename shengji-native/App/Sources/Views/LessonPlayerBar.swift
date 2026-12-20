import SJCore
import SwiftUI

/// 纸卡顶部的标题、副标题（按优先级只说一句）、播放钮与展开后的进度条。
struct LessonPlayerBar: View {
    @ObservedObject var player: SessionPlayer
    let session: ClassSession
    let blockColor: RGB
    let markers: [PlayerMarker]
    @Binding var hasPlayedOnce: Bool
    let onReload: () -> Void

    private var accent: Color { Color(rgb: blockColor) }

    private var subtitleInfo: (text: String, actionTitle: String?, action: (() -> Void)?) {
        switch player.block {
        case .preparing:
            return ("正在准备录音", nil, nil)
        case .recordOnly:
            return ("录音中不能播放", nil, nil)
        case .needHeadphones:
            return ("戴上耳机才能播放", nil, nil)
        case .confirmBluetooth(let device):
            return ("「\(device.name)」是耳机吗？", "是", { player.confirmBluetoothHeadphones(device) })
        case .none:
            break
        }
        if player.isLoading {
            return ("正在加载", nil, nil)
        }
        if player.loadFailed {
            return ("录音读不出来", "重试", onReload)
        }
        if player.missingParts > 0 {
            return ("缺 \(player.missingParts) 段录音", nil, nil)
        }
        return (durationLong(recordingLength(of: session)), nil, nil)
    }

    var body: some View {
        let info = subtitleInfo
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(lessonName(session))
                        .font(.system(size: 25, weight: .bold, design: .serif))
                        .foregroundStyle(Color.ink)
                        .lineLimit(2)

                    HStack(spacing: 8) {
                        Text(info.text)
                            .font(.system(size: 13))
                            .foregroundStyle(Color.sub)
                            .lineLimit(1)
                        if let actionTitle = info.actionTitle, let action = info.action {
                            Button(actionTitle, action: action)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(accent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 3)
                                .background(Color.buttonFill, in: Capsule())
                                .buttonStyle(.plain)
                        }
                    }
                }

                Spacer(minLength: 6)

                if hasPlayedOnce {
                    Button {
                        player.cycleRate()
                    } label: {
                        Text(rateText(player.rate))
                            .font(.system(size: 13, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Color.ink)
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                            .background(Color.buttonFill, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("倍速 \(rateText(player.rate))")
                }

                Button {
                    hasPlayedOnce = true
                    player.togglePlay()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(player.isPlaying ? .white : Color.ink)
                        .frame(width: 44, height: 44)
                        .background(player.isPlaying ? accent : Color.buttonFill, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(!player.canPlay && !player.isPlaying)
                .opacity((player.canPlay || player.isPlaying) ? 1.0 : 0.40)
                .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
            }

            if hasPlayedOnce {
                progressArea
            } else {
                Rectangle()
                    .fill(Color.line)
                    .frame(height: 1)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, hasPlayedOnce ? 8 : 12)
        .onChange(of: player.isPlaying) { _, playing in
            if playing { hasPlayedOnce = true }
        }
    }

    private var progressArea: some View {
        let total = max(1, player.duration)
        let ratio = max(0, min(1, player.current / total))

        return VStack(spacing: 2) {
            GeometryReader { geo in
                let w = max(1, geo.size.width)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.line)
                        .frame(height: 4)
                    Capsule()
                        .fill(accent)
                        .frame(width: w * ratio, height: 4)

                    // 被点名位置橙点（8pt）
                    ForEach(markers.filter { $0.kind == .rollcall }) { m in
                        let mx = w * max(0, min(1, Double(m.seconds) / total))
                        Circle()
                            .fill(Color.warnOnPaper)
                            .frame(width: 8, height: 8)
                            .position(x: mx, y: geo.size.height * 0.5)
                    }

                    // 拖拽圆点
                    Circle()
                        .fill(accent)
                        .frame(width: 12, height: 12)
                        .position(x: w * ratio, y: geo.size.height * 0.5)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let frac = max(0, min(1, value.location.x / w))
                            player.seek(to: frac * total)
                        }
                )
            }
            .frame(height: 44)

            HStack(spacing: 0) {
                Text(recordingClock(Int(player.current)))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(Color.sub)
                    .frame(width: 56, alignment: .leading)

                Spacer()

                Button {
                    player.skip(-15)
                } label: {
                    Image(systemName: "gobackward.15")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(Color.ink)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("后退 15 秒")

                RoutePicker()
                    .frame(width: 44, height: 44)
                    .disabled(player.recording || player.preparing)
                    .opacity((player.recording || player.preparing) ? 0.35 : 1.0)
                    .accessibilityLabel("选择音频输出设备")

                Button {
                    player.skip(15)
                } label: {
                    Image(systemName: "goforward.15")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(Color.ink)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("前进 15 秒")

                Spacer()

                Text(recordingClock(Int(player.duration)))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(Color.sub)
                    .frame(width: 56, alignment: .trailing)
            }
            .frame(height: 44)
        }
    }

    private func rateText(_ r: Float) -> String {
        if r == 1 { return "1×" }
        if r == 2 { return "2×" }
        return String(format: "%g×", r)
    }
}
