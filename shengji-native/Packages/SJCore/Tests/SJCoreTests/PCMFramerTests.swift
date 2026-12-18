import XCTest
@testable import SJCore

final class PCMFramerTests: XCTestCase {
    func testAccumulates1000Plus1000IntoOne3200ByteFrameWith400Remainder() {
        var framer = PCMFramer(frame: 1600)
        let first = Array(repeating: Int16(0x0102), count: 1000)
        let second = Array(repeating: Int16(0x0304), count: 1000)

        let out1 = framer.push(first)
        XCTAssertTrue(out1.isEmpty)
        XCTAssertEqual(framer.bufferedSamples, 1000)

        let out2 = framer.push(second)
        XCTAssertEqual(out2.count, 1)
        XCTAssertEqual(out2[0].count, 3200)
        XCTAssertEqual(framer.bufferedSamples, 400)

        // 验证 Int16 小端字节序：前 1000 个样本为 0x02, 0x01；第 1000 个（字节 2000）起为 0x04, 0x03
        XCTAssertEqual(out2[0][0], 0x02)
        XCTAssertEqual(out2[0][1], 0x01)
        XCTAssertEqual(out2[0][2000], 0x04)
        XCTAssertEqual(out2[0][2001], 0x03)

        framer.reset()
        XCTAssertEqual(framer.bufferedSamples, 0)
    }

    func testEmptyPushAndMultipleFrames() {
        var framer = PCMFramer(frame: 1600)
        XCTAssertTrue(framer.push([]).isEmpty)

        let big = Array(repeating: Int16(-1), count: 3200)
        let frames = framer.push(big)
        XCTAssertEqual(frames.count, 2)
        XCTAssertEqual(frames[0].count, 3200)
        XCTAssertEqual(frames[1].count, 3200)
        XCTAssertEqual(framer.bufferedSamples, 0)
    }
}
