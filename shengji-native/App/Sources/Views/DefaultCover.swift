import SJCore
import SwiftUI

extension Color {
    init(rgb: RGB) {
        self.init(
            red: Double(rgb.r) / 255.0,
            green: Double(rgb.g) / 255.0,
            blue: Double(rgb.b) / 255.0
        )
    }
}

/// 书色降饱和（例如暂停时 factor = 0.25）
func desaturatedRGB(_ rgb: RGB, factor: Double) -> RGB {
    let gray = 0.2126 * Double(rgb.r) + 0.7152 * Double(rgb.g) + 0.0722 * Double(rgb.b)
    func mix(_ c: Int) -> Int {
        Int((gray + (Double(c) - gray) * factor).rounded(.toNearestOrAwayFromZero))
    }
    return RGB(r: mix(rgb.r), g: mix(rgb.g), b: mix(rgb.b))
}

/// 默认书封：宽高比 2:3，使用未压暗的原书色；对比度 < 4.5 时用深字 #1C1C1E
struct DefaultCover: View {
    let title: String
    let book: RGB

    private var textColor: Color {
        let white = RGB(r: 255, g: 255, b: 255)
        if contrastRatio(book, white) < 4.5 {
            return Color(rgb: RGB(r: 0x1C, g: 0x1C, b: 0x1E))
        }
        return .white
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color(rgb: book))
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(Color.black.opacity(0.14))
                        .frame(width: 4)
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(Color.white.opacity(0.18), lineWidth: 0.6)
                )

            Text(title.isEmpty ? "课程" : title)
                .font(.system(size: 10, weight: .semibold, design: .serif))
                .foregroundStyle(textColor)
                .lineLimit(2)
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
        }
        .aspectRatio(2.0 / 3.0, contentMode: .fit)
    }
}
