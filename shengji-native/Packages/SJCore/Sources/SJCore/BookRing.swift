import Foundation

public struct BookPose: Equatable {
    public enum Role: Equatable { case main, next, shelf, incoming }
    public let index: Int
    public let role: Role
    public let x: Double        // 书左边缘
    public let height: Double   // 底边都在同一条线上，宽 = 高 / 1.5
    public let theta: Double    // 0 = 正面朝前，90 = 只看见书脊
    public let depth: Double    // 书脊厚

    public init(index: Int, role: Role, x: Double, height: Double, theta: Double, depth: Double) {
        self.index = index
        self.role = role
        self.x = x
        self.height = height
        self.theta = theta
        self.depth = depth
    }
}

private func ringMix(_ a: Double, _ b: Double, _ t: Double) -> Double {
    a + (b - a) * t
}

private func ringSmoothstep(_ t: Double) -> Double {
    let clamped = min(1.0, max(0.0, t))
    return clamped * clamped * (3.0 - 2.0 * clamped)
}

private func ringPositiveMod(_ value: Int, _ count: Int) -> Int {
    let r = value % count
    return r >= 0 ? r : r + count
}

public func ringPoses(count: Int, position: Double, spineHeight: (Int) -> Double) -> [BookPose] {
    guard count > 0 else { return [] }
    if count == 1 {
        return [BookPose(index: 0, role: .main, x: 39, height: 333, theta: 14, depth: 26.64)]
    }

    let baseFloor = floor(position)
    let base = Int(baseFloor)
    let f = position - baseFloor
    let e = ringSmoothstep(f)

    let slots: [Double] = [258, 304, 350, 404]
    let k = min(3, count - 1)

    let mainIdx = ringPositiveMod(base, count)
    let nextIdx = ringPositiveMod(base + 1, count)

    var out: [BookPose] = []
    out.append(BookPose(
        index: mainIdx,
        role: .main,
        x: ringMix(39, -130, e),
        height: ringMix(294, spineHeight(mainIdx), e),
        theta: ringMix(14, 90, e),
        depth: ringMix(23.52, 38, e)
    ))
    out.append(BookPose(
        index: nextIdx,
        role: .next,
        x: ringMix(258, 39, e),
        height: ringMix(spineHeight(nextIdx), 294, e),
        theta: ringMix(90, 14, e),
        depth: ringMix(38, 23.52, e)
    ))

    if k >= 2 {
        for j in 2...k {
            let idx = ringPositiveMod(base + j, count)
            out.append(BookPose(
                index: idx,
                role: .shelf,
                x: ringMix(slots[j - 1], slots[j - 2], e),
                height: spineHeight(idx),
                theta: 90,
                depth: 38
            ))
        }
    }

    if count > 4 {
        if f > 0 {
            let idx = ringPositiveMod(base + 4, count)
            out.append(BookPose(
                index: idx,
                role: .incoming,
                x: ringMix(slots[3], slots[2], e),
                height: spineHeight(idx),
                theta: 90,
                depth: 38
            ))
        }
    } else if f > 0.7 {
        let tIn = ringSmoothstep((f - 0.7) / 0.3)
        out.append(BookPose(
            index: mainIdx,
            role: .incoming,
            x: ringMix(slots[3], slots[k - 1], tIn),
            height: spineHeight(mainIdx),
            theta: 90,
            depth: 38
        ))
    }

    return out
}

/// 松手后停在哪：每次最多走一本
public func ringSettle(from: Int, dx: Double, predictedDx: Double) -> Int {
    let draggedEnough = abs(dx) >= 65
    let flicked = abs(dx) >= 20 && abs(predictedDx) >= 157 && (dx * predictedDx > 0)
    if draggedEnough || flicked {
        return dx < 0 ? from + 1 : from - 1
    }
    return from
}

/// 拖动距离 → 位置偏移：-dx / 219，夹在 -1...1
public func ringOffset(dx: Double) -> Double {
    min(1.0, max(-1.0, -dx / 219.0))
}

/// 书脊高：240、244、248、252 四档，按 id 的 FNV-1a 取；临时笔记 236；上完的再减 10
public func spineHeight(id: String, isTemp: Bool, finished: Bool) -> Double {
    let tiers: [Double] = [240, 244, 248, 252]
    let base: Double = isTemp ? 236 : tiers[Int(BookColors.fnv1a32(id) % 4)]
    return finished ? base - 10 : base
}
