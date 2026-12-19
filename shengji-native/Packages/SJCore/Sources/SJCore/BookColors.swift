import Foundation

/// 书架上线前的临时书色稳定分配表（后续书架复用）
public enum BookColors {
    public static let palette: [RGB] = [
        "#D7491B",
        "#2D6A4F",
        "#3A86FF",
        "#7B4FA0",
        "#B5838D",
        "#E9C46A",
        "#264653",
        "#9C6644",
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
