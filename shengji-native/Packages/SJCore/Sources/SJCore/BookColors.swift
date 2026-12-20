import Foundation

/// 书架与课程页的 10 种书色稳定分配表
public enum BookColors {
    public static let palette: [RGB] = [
        "#CF4520",
        "#24614A",
        "#3A63A0",
        "#7A4C9A",
        "#B4567A",
        "#A8641E",
        "#147C86",
        "#8A2A38",
        "#33406F",
        "#5B5E6A",
    ].map { RGB(hex: $0)! }

    /// 按清洗后的课名稳定分配：FNV-1a 32 位哈希（对 UTF-8 字节），取模 palette.count
    public static func fnv1a32(_ key: String) -> UInt32 {
        var hash: UInt32 = 0x811c_9dc5
        for byte in key.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 0x0100_0193
        }
        return hash
    }

    public static func color(for title: String) -> RGB {
        let key = courseKey(title)
        let idx = Int(fnv1a32(key) % UInt32(palette.count))
        return palette[idx]
    }
}

/// 深字还是白字：两种颜色里挑对比度高的；一样高用白字
public func bookInkIsDark(on book: RGB) -> Bool {
    let darkInk = RGB(r: 0x1C, g: 0x1C, b: 0x1E)
    let white = RGB(r: 255, g: 255, b: 255)
    return contrastRatio(darkInk, book) > contrastRatio(white, book)
}

extension BookColors {
    /// 给还没有书色的课分配。已分过的永远不变。返回更新后的整张表（key → palette 下标）
    public static func assign(keys: [String], saved: [String: Int]) -> [String: Int] {
        let count = palette.count
        var out = saved.filter { (0..<count).contains($0.value) }
        var used = Set<Int>()
        for key in keys where !key.isEmpty {
            if let idx = out[key] {
                used.insert(idx)
            }
        }
        for key in keys where !key.isEmpty && out[key] == nil {
            let start = Int(fnv1a32(key) % UInt32(count))
            var chosen = start
            for offset in 0..<count {
                let candidate = (start + offset) % count
                if !used.contains(candidate) {
                    chosen = candidate
                    break
                }
            }
            out[key] = chosen
            used.insert(chosen)
        }
        return out
    }
}

public enum BackdropTier: Equatable {
    case normal
    case deep
}

public struct BookBackdrop: Equatable {
    public let top, bottom: RGB
    public let glow: RGB
    public let glowOpacity: Double
    public let shade: RGB
    public let shadeOpacity: Double

    public init(
        top: RGB,
        bottom: RGB,
        glow: RGB,
        glowOpacity: Double,
        shade: RGB,
        shadeOpacity: Double
    ) {
        self.top = top
        self.bottom = bottom
        self.glow = glow
        self.glowOpacity = glowOpacity
        self.shade = shade
        self.shadeOpacity = shadeOpacity
    }
}

private func mixRGB(_ a: RGB, _ b: RGB, _ t: Double) -> RGB {
    func ch(_ x: Int, _ y: Int) -> Int {
        Int((Double(x) * (1.0 - t) + Double(y) * t).rounded(.toNearestOrAwayFromZero))
    }
    return RGB(r: ch(a.r, b.r), g: ch(a.g, b.g), b: ch(a.b, b.b))
}

/// 两档书色底色：normal（浅一档）与 deep（压深一档）
public func bookBackdrop(book: RGB, tier: BackdropTier) -> BookBackdrop {
    let block = BookPalette(book: book).block
    let paper = RGB(r: 0xFA, g: 0xF8, b: 0xF3)
    switch tier {
    case .normal:
        let top = block
        return BookBackdrop(
            top: top,
            bottom: top.scaled(0.88),
            glow: mixRGB(block, paper, 0.18),
            glowOpacity: 0.24,
            shade: top.scaled(0.72),
            shadeOpacity: 0.25
        )
    case .deep:
        let top = block.scaled(0.74)
        return BookBackdrop(
            top: top,
            bottom: top.scaled(0.88),
            glow: mixRGB(block, paper, 0.28),
            glowOpacity: 0.38,
            shade: top.scaled(0.72),
            shadeOpacity: 0.25
        )
    }
}

/// 书脊侧面：book.scaled(0.65)
public func spineSideColor(book: RGB) -> RGB {
    book.scaled(0.65)
}

/// 牛皮纸 #C9A878，临时笔记和“其他”用
public let kraftBook = RGB(hex: "#C9A878")!
