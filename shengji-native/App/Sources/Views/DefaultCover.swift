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

/// 默认书封：宽高比 2:3，委托给 CoverFront 绘制；按尺寸带投影
struct DefaultCover: View {
    let title: String
    let book: RGB
    var image: UIImage? = nil
    var showsShadow: Bool = true

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let cover = CoverFront(title: title, book: book, image: image, width: w)
            if showsShadow {
                if w >= 90 {
                    cover.shadow(color: .black.opacity(0.30), radius: 12, x: 0, y: 12)
                } else if w > 36 {
                    cover.shadow(color: .black.opacity(0.25), radius: 3.5, x: 0, y: 3)
                } else {
                    cover.shadow(color: .black.opacity(0.30), radius: 4.5, x: 0, y: 4)
                }
            } else {
                cover
            }
        }
        .aspectRatio(2.0 / 3.0, contentMode: .fit)
    }
}
