import SJCore
import SwiftUI
import UIKit

/// 平面封面（2:3），供 DefaultCover 与 Book3D 共用。
struct CoverFront: View {
    let title: String
    let book: RGB
    let image: UIImage?
    let width: CGFloat
    var faded: Bool = false
    var highlightShift: Double = 0

    private var height: CGFloat { width * 1.5 }

    private var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: 2,
            bottomLeadingRadius: 2,
            bottomTrailingRadius: 4,
            topTrailingRadius: 4,
            style: .continuous
        )
    }

    private var inkColor: Color {
        bookInkIsDark(on: book)
            ? Color(rgb: RGB(r: 0x1C, g: 0x1C, b: 0x1E))
            : .white
    }

    private var titleLayout: (text: String, fontSize: CGFloat, lineLimit: Int) {
        let chars = Array(title)
        if chars.count <= 3 {
            return (title, width * 0.14, 1)
        }
        if (4...8).contains(chars.count), chars.allSatisfy(isHanCharacter) {
            let mid = chars.count / 2
            let first = String(chars[..<mid])
            let second = String(chars[mid...])
            return ("\(first)\n\(second)", width * 0.14, 2)
        }
        return (title, width * 0.11, 3)
    }

    private func isHanCharacter(_ ch: Character) -> Bool {
        ch.unicodeScalars.contains { scalar in
            let v = scalar.value
            return (0x4E00...0x9FFF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0x20000...0x2A6DF).contains(v)
        }
    }

    var body: some View {
        let shift = max(-0.12, min(0.12, highlightShift))
        ZStack(alignment: .topLeading) {
            // 1. 底：有图铺图，没图用纯书色
            Group {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Color(rgb: book)
                }
            }
            .frame(width: width, height: height)
            .saturation(faded ? 0.3 : 1.0)
            .brightness(faded ? 0.12 : 0.0)

            // 2. 没图时的底部细线
            if image == nil {
                Rectangle()
                    .fill(inkColor.opacity(0.45))
                    .frame(width: width * 0.76, height: 2)
                    .saturation(faded ? 0.3 : 1.0)
                    .brightness(faded ? 0.12 : 0.0)
                    .offset(x: width * 0.12, y: height * 0.86 - 2)
            }

            // 3. 左边 7% 宽书脊压痕
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.35), location: 0.0),
                    .init(color: .black.opacity(0.08), location: 0.60),
                    .init(color: .white.opacity(0.18), location: 0.85),
                    .init(color: .black.opacity(0.12), location: 1.0),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: width * 0.07, height: height)

            // 4. 斜向高光（105° 方向）
            LinearGradient(
                stops: [
                    .init(color: .white.opacity(0.0), location: 0.0),
                    .init(color: .white.opacity(0.14), location: 0.72),
                    .init(color: .white.opacity(0.0), location: 1.0),
                ],
                startPoint: UnitPoint(x: 0.5 - 0.483 + shift, y: 0.5 - 0.130),
                endPoint: UnitPoint(x: 0.5 + 0.483 + shift, y: 0.5 + 0.130)
            )
            .frame(width: width, height: height)

            // 5. 课名（宽 < 70pt 不叠课名）
            if width >= 70 && !title.isEmpty {
                let layout = titleLayout
                Text(layout.text)
                    .font(.system(size: layout.fontSize, weight: .bold, design: .serif))
                    .foregroundStyle(inkColor.opacity(faded ? 0.6 : 1.0))
                    .lineSpacing(layout.fontSize * 0.15)
                    .lineLimit(layout.lineLimit)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.leading)
                    .padding(.leading, width * 0.12)
                    .padding(.trailing, width * 0.12)
                    .padding(.top, height * 0.08)
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                LinearGradient(
                    stops: [
                        .init(color: .white.opacity(0.22), location: 0.0),
                        .init(color: .clear, location: 0.5),
                        .init(color: .black.opacity(0.18), location: 1.0),
                    ],
                    startPoint: .topTrailing,
                    endPoint: .bottomLeading
                ),
                lineWidth: 0.75
            )
        )
        .accessibilityHidden(true)
    }
}

/// 立体书：正面、左侧书脊、右侧书页共用一条棱，转轴落在棱上，透视下不裂缝。
/// 旋转方向：正 theta 时正面朝左露书脊（rotation3DEffect 绕 (0,1,0) 取 +theta）。
struct Book3D: View {
    let title: String
    let book: RGB
    let image: UIImage?
    var height: CGFloat          // 正面高；宽 = 高 / 1.5
    var theta: Double = 14       // 0 正面朝前；正数露左侧书脊，90 只剩书脊；负数露右侧书页
    var depth: CGFloat? = nil    // 书脊厚，nil = 宽 × 0.12
    var faded: Bool = false      // 上完的课
    var tilt: CGSize = .zero     // 随手机倾斜，-1...1
    var shadow: Bool = true

    private static let perspectiveValue: CGFloat = 0.35

    private var frontWidth: CGFloat { height / 1.5 }
    private var resolvedDepth: CGFloat { depth ?? (frontWidth * 0.12) }

    private var clampedTiltX: Double { max(-1.0, min(1.0, Double(tilt.width))) }
    private var clampedTiltY: Double { max(-1.0, min(1.0, Double(tilt.height))) }

    private var effectiveTheta: Double {
        max(-90.0, min(90.0, theta + clampedTiltX * 4.0))
    }

    private var thetaRad: Double {
        effectiveTheta * .pi / 180.0
    }

    private var totalWidth: CGFloat {
        max(1, resolvedDepth * abs(CGFloat(sin(thetaRad))) + frontWidth * max(0, CGFloat(cos(thetaRad))))
    }

    private var inkColor: Color {
        bookInkIsDark(on: book)
            ? Color(rgb: RGB(r: 0x1C, g: 0x1C, b: 0x1E))
            : .white
    }

    private var spineBaseRGB: RGB {
        let side = spineSideColor(book: book)
        let t = max(0.0, min(1.0, (abs(effectiveTheta) - 40.0) / 50.0))
        func lerp(_ a: Int, _ b: Int) -> Int {
            Int((Double(a) + (Double(b) - Double(a)) * t).rounded(.toNearestOrAwayFromZero))
        }
        return RGB(
            r: lerp(side.r, book.r),
            g: lerp(side.g, book.g),
            b: lerp(side.b, book.b)
        )
    }

    private var spineTitleOpacity: Double {
        let t = max(0.0, min(1.0, (effectiveTheta - 60.0) / 20.0))
        return faded ? t * 0.6 : t
    }

    private struct SpineGlyph: Identifiable {
        let id: Int
        let text: String
        let rotated: Bool
    }

    private var spineGlyphs: [SpineGlyph] {
        var tokens: [(text: String, rotated: Bool)] = []
        var latinBuffer = ""
        for ch in title {
            if ch.isASCII && (ch.isLetter || ch.isNumber) {
                latinBuffer.append(ch)
            } else {
                if !latinBuffer.isEmpty {
                    tokens.append((latinBuffer, true))
                    latinBuffer = ""
                }
                tokens.append((String(ch), false))
            }
        }
        if !latinBuffer.isEmpty {
            tokens.append((latinBuffer, true))
        }
        if tokens.count > 7 {
            tokens = Array(tokens.prefix(6)) + [("…", false)]
        }
        return tokens.enumerated().map { SpineGlyph(id: $0.offset, text: $0.element.text, rotated: $0.element.rotated) }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if shadow {
                // 接地椭圆影（纯黑 45% → 0）
                Ellipse()
                    .fill(
                        EllipticalGradient(
                            colors: [
                                Color.black.opacity(0.45),
                                Color.black.opacity(0.0),
                            ],
                            center: .center,
                            startRadiusFraction: 0,
                            endRadiusFraction: 0.5
                        )
                    )
                    .frame(width: totalWidth * 0.95, height: frontWidth * 0.22)
                    .position(x: totalWidth * 0.5, y: height + 2)
                    .allowsHitTesting(false)

                // 两层模糊投影（画在书后，θ > 60° 淡到 0，不给带图的书挂 .shadow）
                let shadowFade = max(0.0, min(1.0, (60.0 - abs(effectiveTheta)) / 15.0))
                if shadowFade > 0.001 {
                    let projW = max(1, frontWidth * max(0, CGFloat(cos(thetaRad))))
                    let projX: CGFloat = effectiveTheta >= 0 ? resolvedDepth * CGFloat(sin(thetaRad)) : 0
                    let cardShape = UnevenRoundedRectangle(
                        topLeadingRadius: 2,
                        bottomLeadingRadius: 2,
                        bottomTrailingRadius: 4,
                        topTrailingRadius: 4,
                        style: .continuous
                    )
                    cardShape
                        .fill(Color.black.opacity(0.36 * shadowFade))
                        .frame(width: projW, height: height)
                        .blur(radius: 17)
                        .offset(x: projX - 8, y: 20)
                        .allowsHitTesting(false)
                    cardShape
                        .fill(Color.black.opacity(0.32 * shadowFade))
                        .frame(width: projW, height: height)
                        .blur(radius: 7)
                        .offset(x: projX - 2, y: 8)
                        .allowsHitTesting(false)
                }
            }

            bookFaces
                .rotation3DEffect(
                    .degrees(clampedTiltY * 3.0),
                    axis: (x: 1, y: 0, z: 0),
                    anchor: .center,
                    perspective: Self.perspectiveValue
                )
        }
        .frame(width: totalWidth, height: height, alignment: .topLeading)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var bookFaces: some View {
        if effectiveTheta >= 0 {
            let hingeX = resolvedDepth * CGFloat(sin(thetaRad))
            ZStack(alignment: .topLeading) {
                if effectiveTheta >= 1 {
                    spineFace
                        .frame(width: resolvedDepth, height: height)
                        .rotation3DEffect(
                            .degrees(effectiveTheta - 90.0),
                            axis: (x: 0, y: 1, z: 0),
                            anchor: .trailing,
                            perspective: Self.perspectiveValue
                        )
                        .offset(x: hingeX - resolvedDepth, y: 0)
                }
                if effectiveTheta <= 89 {
                    CoverFront(
                        title: title,
                        book: book,
                        image: image,
                        width: frontWidth,
                        faded: faded,
                        highlightShift: clampedTiltX * 0.12
                    )
                    .rotation3DEffect(
                        .degrees(effectiveTheta),
                        axis: (x: 0, y: 1, z: 0),
                        anchor: .leading,
                        perspective: Self.perspectiveValue
                    )
                    .offset(x: hingeX, y: 0)
                }
            }
            .frame(width: totalWidth, height: height, alignment: .topLeading)
        } else {
            let hingeX = frontWidth * CGFloat(cos(thetaRad))
            ZStack(alignment: .topLeading) {
                if effectiveTheta <= -1 {
                    pageEdgeFace
                        .frame(width: resolvedDepth, height: max(0, height - 4))
                        .rotation3DEffect(
                            .degrees(effectiveTheta + 90.0),
                            axis: (x: 0, y: 1, z: 0),
                            anchor: .leading,
                            perspective: Self.perspectiveValue
                        )
                        .offset(x: hingeX, y: 2)
                }
                if effectiveTheta >= -89 {
                    CoverFront(
                        title: title,
                        book: book,
                        image: image,
                        width: frontWidth,
                        faded: faded,
                        highlightShift: clampedTiltX * 0.12
                    )
                    .rotation3DEffect(
                        .degrees(effectiveTheta),
                        axis: (x: 0, y: 1, z: 0),
                        anchor: .trailing,
                        perspective: Self.perspectiveValue
                    )
                    .offset(x: hingeX - frontWidth, y: 0)
                }
            }
            .frame(width: totalWidth, height: height, alignment: .topLeading)
        }
    }

    private var spineFace: some View {
        ZStack(alignment: .bottom) {
            Color(rgb: spineBaseRGB)
                .saturation(faded ? 0.3 : 1.0)
                .brightness(faded ? 0.12 : 0.0)

            // 弧面光影
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.28), location: 0.0),
                    .init(color: .black.opacity(0.05), location: 0.18),
                    .init(color: .white.opacity(0.22), location: 0.42),
                    .init(color: .white.opacity(0.05), location: 0.62),
                    .init(color: .black.opacity(0.20), location: 1.0),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )

            // 顶部两条细线（离顶 14pt、19pt，左右留 4pt，高 1.5pt）
            VStack(spacing: 3.5) {
                Rectangle()
                    .fill(Color.white.opacity(0.45))
                    .frame(height: 1.5)
                Rectangle()
                    .fill(Color.white.opacity(0.30))
                    .frame(height: 1.5)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
            .padding(.top, 14)

            // 竖排课名（底边离书底 70pt，最多 7 字，60°–80° 淡入）
            if spineTitleOpacity > 0.001 && !title.isEmpty {
                VStack(spacing: 2) {
                    ForEach(spineGlyphs) { glyph in
                        if glyph.rotated {
                            Text(glyph.text)
                                .font(.system(size: 14, weight: .bold, design: .serif))
                                .foregroundStyle(inkColor)
                                .fixedSize()
                                .rotationEffect(.degrees(90))
                                .frame(height: CGFloat(glyph.text.count) * 9.5)
                        } else {
                            Text(glyph.text)
                                .font(.system(size: 14, weight: .bold, design: .serif))
                                .foregroundStyle(inkColor)
                        }
                    }
                }
                .opacity(spineTitleOpacity)
                .padding(.bottom, 70)
            }
        }
        .clipped()
    }

    private var pageEdgeFace: some View {
        Canvas { context, size in
            context.fill(
                Path(CGRect(origin: .zero, size: size)),
                with: .color(Color(rgb: RGB(r: 0xF3, g: 0xEE, b: 0xE3)))
            )
            let stripeColor = Color(rgb: RGB(r: 0xDD, g: 0xD5, b: 0xC5))
            var x: CGFloat = 0
            while x < size.width {
                let rect = CGRect(x: x, y: 0, width: 1, height: size.height)
                context.fill(Path(rect), with: .color(stripeColor))
                x += 3
            }
        }
        .saturation(faded ? 0.3 : 1.0)
        .brightness(faded ? 0.12 : 0.0)
    }
}
