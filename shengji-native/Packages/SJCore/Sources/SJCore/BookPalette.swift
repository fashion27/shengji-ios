import Foundation

/// 0–255 的整数颜色
public struct RGB: Equatable, Hashable {
    public var r: Int
    public var g: Int
    public var b: Int

    public init(r: Int, g: Int, b: Int) {
        self.r = max(0, min(255, r))
        self.g = max(0, min(255, g))
        self.b = max(0, min(255, b))
    }

    /// "#D7491B" 或 "D7491B"，大小写都行；格式不对返回 nil
    public init?(hex: String) {
        var s = hex
        if s.hasPrefix("#") {
            s.removeFirst()
        }
        guard s.count == 6, s.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              let value = UInt32(s, radix: 16) else {
            return nil
        }
        self.init(
            r: Int((value >> 16) & 0xFF),
            g: Int((value >> 8) & 0xFF),
            b: Int(value & 0xFF)
        )
    }

    /// 大写 "#AE3B16"
    public var hex: String {
        String(format: "#%02X%02X%02X", r, g, b)
    }

    /// 每个通道 × k，四舍五入（.5 进位），夹到 0–255
    public func scaled(_ k: Double) -> RGB {
        RGB(
            r: Int((Double(r) * k).rounded(.toNearestOrAwayFromZero)),
            g: Int((Double(g) * k).rounded(.toNearestOrAwayFromZero)),
            b: Int((Double(b) * k).rounded(.toNearestOrAwayFromZero))
        )
    }
}

/// WCAG 2.x 相对亮度：sRGB 转线性时 c ≤ 0.04045 用 c/12.92，否则 ((c+0.055)/1.055)^2.4；
/// L = 0.2126R + 0.7152G + 0.0722B
public func relativeLuminance(_ c: RGB) -> Double {
    func linear(_ channel: Int) -> Double {
        let s = Double(channel) / 255.0
        return s <= 0.04045 ? (s / 12.92) : pow((s + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
}

/// (亮的 + 0.05) / (暗的 + 0.05)
public func contrastRatio(_ a: RGB, _ b: RGB) -> Double {
    let la = relativeLuminance(a)
    let lb = relativeLuminance(b)
    return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
}

/// 从原书色推导出顶部色块、“现在讲到”行与笔记区的配色
public struct BookPalette: Equatable {
    public let book: RGB
    public let block: RGB
    public let sheet: RGB
    public let note: RGB
    public let k: Int

    public static let minContrast = 6.0

    public init(book: RGB) {
        self.book = book
        let white = RGB(r: 255, g: 255, b: 255)
        var pickedK = 30
        var pickedBlock = book.scaled(30.0 / 100.0)
        for percent in stride(from: 100, through: 30, by: -1) {
            let candidate = book.scaled(Double(percent) / 100.0)
            if contrastRatio(candidate, white) >= Self.minContrast {
                pickedK = percent
                pickedBlock = candidate
                break
            }
        }
        self.k = pickedK
        self.block = pickedBlock
        self.sheet = pickedBlock.scaled(0.25)
        self.note = pickedBlock.scaled(0.16)
    }
}
