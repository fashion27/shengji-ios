import XCTest
@testable import SJCore

final class BookRingTests: XCTestCase {
    private let heights: [Double] = [248, 244, 240, 236]

    private func assertPose(
        _ pose: BookPose,
        index: Int,
        role: BookPose.Role,
        x: Double,
        height: Double,
        theta: Double,
        depth: Double,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(pose.index, index, file: file, line: line)
        XCTAssertEqual(pose.role, role, file: file, line: line)
        XCTAssertEqual(pose.x, x, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(pose.height, height, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(pose.theta, theta, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(pose.depth, depth, accuracy: 0.01, file: file, line: line)
    }

    func testPinnedPosesForFourBooks() {
        let h: (Int) -> Double = { self.heights[$0] }

        let p0 = ringPoses(count: 4, position: 0, spineHeight: h)
        XCTAssertEqual(p0.count, 4)
        assertPose(p0[0], index: 0, role: .main, x: 39, height: 294, theta: 14, depth: 23.52)
        assertPose(p0[1], index: 1, role: .next, x: 258, height: 244, theta: 90, depth: 38)
        assertPose(p0[2], index: 2, role: .shelf, x: 304, height: 240, theta: 90, depth: 38)
        assertPose(p0[3], index: 3, role: .shelf, x: 350, height: 236, theta: 90, depth: 38)

        let p03 = ringPoses(count: 4, position: 0.3, spineHeight: h)
        XCTAssertEqual(p03.count, 4)
        assertPose(p03[0], index: 0, role: .main, x: 2.50, height: 284.06, theta: 30.42, depth: 26.65)
        assertPose(p03[1], index: 1, role: .next, x: 210.70, height: 254.80, theta: 73.58, depth: 34.87)
        assertPose(p03[2], index: 2, role: .shelf, x: 294.06, height: 240, theta: 90, depth: 38)
        assertPose(p03[3], index: 3, role: .shelf, x: 340.06, height: 236, theta: 90, depth: 38)

        let p05 = ringPoses(count: 4, position: 0.5, spineHeight: h)
        XCTAssertEqual(p05.count, 4)
        assertPose(p05[0], index: 0, role: .main, x: -45.5, height: 271, theta: 52, depth: 30.76)
        assertPose(p05[1], index: 1, role: .next, x: 148.5, height: 269, theta: 52, depth: 30.76)
        assertPose(p05[2], index: 2, role: .shelf, x: 281, height: 240, theta: 90, depth: 38)
        assertPose(p05[3], index: 3, role: .shelf, x: 327, height: 236, theta: 90, depth: 38)

        let p085 = ringPoses(count: 4, position: 0.85, spineHeight: h)
        XCTAssertEqual(p085.count, 5)
        assertPose(p085[0], index: 0, role: .main, x: -119.73, height: 250.79, theta: 85.38, depth: 37.12)
        assertPose(p085[1], index: 1, role: .next, x: 52.30, height: 290.96, theta: 18.62, depth: 24.40)
        assertPose(p085[2], index: 2, role: .shelf, x: 260.79, height: 240, theta: 90, depth: 38)
        assertPose(p085[3], index: 3, role: .shelf, x: 306.79, height: 236, theta: 90, depth: 38)
        assertPose(p085[4], index: 0, role: .incoming, x: 377, height: 248, theta: 90, depth: 38)
    }

    func testSeamContinuityAcrossCounts() {
        for count in [2, 3, 4, 5, 7] {
            let h: (Int) -> Double = { [240, 244, 248, 252][$0 % 4] }
            let before = ringPoses(count: count, position: 0.999999, spineHeight: h)
            let after = ringPoses(count: count, position: 1.0, spineHeight: h)

            for a in after {
                // 在 position=0.999999 里，屏幕上这一本要么角色前移，要么是刚滑进来的 incoming
                let match = before.first { $0.index == a.index && ($0.x > -100) }
                XCTAssertNotNil(match, "count=\(count) index=\(a.index)")
                if let b = match {
                    XCTAssertEqual(b.x, a.x, accuracy: 0.01, "count=\(count) idx=\(a.index) x")
                    XCTAssertEqual(b.height, a.height, accuracy: 0.01, "count=\(count) idx=\(a.index) height")
                    XCTAssertEqual(b.theta, a.theta, accuracy: 0.01, "count=\(count) idx=\(a.index) theta")
                    XCTAssertEqual(b.depth, a.depth, accuracy: 0.01, "count=\(count) idx=\(a.index) depth")
                }
            }
        }
    }

    func testNegativePositionWrapsEquivalently() {
        let h: (Int) -> Double = { self.heights[$0] }
        let neg = ringPoses(count: 4, position: -0.25, spineHeight: h)
        let pos = ringPoses(count: 4, position: 3.75, spineHeight: h)
        XCTAssertEqual(neg.count, pos.count)
        for (a, b) in zip(neg, pos) {
            XCTAssertEqual(a.index, b.index)
            XCTAssertEqual(a.role, b.role)
            XCTAssertEqual(a.x, b.x, accuracy: 0.0001)
            XCTAssertEqual(a.height, b.height, accuracy: 0.0001)
            XCTAssertEqual(a.theta, b.theta, accuracy: 0.0001)
            XCTAssertEqual(a.depth, b.depth, accuracy: 0.0001)
        }
    }

    func testRingSettleAndOffsetAndSingleBook() {
        XCTAssertEqual(ringSettle(from: 2, dx: -64, predictedDx: 0), 2)
        XCTAssertEqual(ringSettle(from: 2, dx: -65, predictedDx: 0), 3)
        XCTAssertEqual(ringSettle(from: 2, dx: -20, predictedDx: -157), 3)
        XCTAssertEqual(ringSettle(from: 2, dx: -20, predictedDx: 157), 2)
        XCTAssertEqual(ringSettle(from: 2, dx: -400, predictedDx: -900), 3)
        XCTAssertEqual(ringSettle(from: 2, dx: 65, predictedDx: 0), 1)

        XCTAssertEqual(ringOffset(dx: 0), 0, accuracy: 0.0001)
        XCTAssertEqual(ringOffset(dx: -219), 1, accuracy: 0.0001)
        XCTAssertEqual(ringOffset(dx: -400), 1, accuracy: 0.0001)
        XCTAssertEqual(ringOffset(dx: 400), -1, accuracy: 0.0001)

        let single = ringPoses(count: 1, position: 0.4, spineHeight: { _ in 248 })
        XCTAssertEqual(single, [BookPose(index: 0, role: .main, x: 39, height: 333, theta: 14, depth: 26.64)])
    }

    func testSpineHeightRules() {
        XCTAssertEqual(spineHeight(id: "temp", isTemp: true, finished: false), 236)
        XCTAssertEqual(spineHeight(id: "temp", isTemp: true, finished: true), 226)
        let normal = spineHeight(id: "高等数学|1700000000000", isTemp: false, finished: false)
        XCTAssertTrue([240.0, 244.0, 248.0, 252.0].contains(normal))
        XCTAssertEqual(spineHeight(id: "高等数学|1700000000000", isTemp: false, finished: true), normal - 10)
    }
}
