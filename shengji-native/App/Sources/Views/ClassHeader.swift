import SJCore
import SwiftUI

/// 上课页顶部书色块（展开 / 紧凑两态）与“现在讲到”行
struct ClassHeader: View {
    @ObservedObject var controller: ClassController
    let subtitle: String
    let book: RGB
    let palette: BookPalette
    let compact: Bool

    private var headerRGB: RGB {
        controller.isPaused ? desaturatedRGB(palette.block, factor: 0.25) : palette.block
    }

    private var showsTopicRow: Bool {
        if controller.isMovieMode && !controller.isPaused {
            return true
        }
        if let topic = controller.nowTopic, !topic.topic.isEmpty {
            return true
        }
        return false
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottom) {
                Color(rgb: headerRGB)
                    .ignoresSafeArea(edges: .top)

                if compact {
                    HStack(alignment: .center, spacing: 10) {
                        Text(controller.displayTitle)
                            .font(.system(size: 18, weight: .semibold, design: .serif))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 26)
                } else {
                    HStack(alignment: .bottom, spacing: 14) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(controller.displayTitle)
                                .font(.system(size: 28, weight: .bold, design: .serif))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                                .minimumScaleFactor(0.8)
                            Text(subtitle)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.8))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        DefaultCover(title: controller.displayTitle, book: book)
                            .frame(height: 82)
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 30)
                }
            }
            .frame(height: compact ? 108 : 220, alignment: .bottom)

            // 深色区圆角向上盖住书色块底部
            VStack(spacing: 0) {
                if showsTopicRow {
                    topicRow
                }
            }
            .frame(maxWidth: .infinity)
            .background(showsTopicRow ? Color(rgb: palette.sheet) : Color(rgb: palette.note))
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(.top, -18)
            .background(Color(rgb: palette.note))
        }
    }

    @ViewBuilder
    private var topicRow: some View {
        HStack(spacing: 12) {
            if controller.isMovieMode && !controller.isPaused {
                VStack(alignment: .leading, spacing: 2) {
                    Text("放片中")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if let topic = controller.nowTopic, !topic.topic.isEmpty {
                        Text("\(topic.a)–\(topic.b) 分 · \(topic.topic)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.68))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Button("结束放片") {
                    controller.toggleMovieMode(false)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.16), in: Capsule())
                .buttonStyle(.plain)
            } else if let topic = controller.nowTopic, !topic.topic.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text(topic.topic)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text("\(topic.movie ? "放片" : "在讲") · \(topic.a)–\(topic.b) 分")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.68))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }
}
