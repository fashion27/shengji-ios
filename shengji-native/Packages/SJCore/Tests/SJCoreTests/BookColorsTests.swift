import XCTest
@testable import SJCore

final class BookColorsTests: XCTestCase {
    func testStableAcrossCalls() {
        let a = BookColors.color(for: "高等数学")
        let b = BookColors.color(for: "高等数学")
        XCTAssertEqual(a, b)
    }

    func testEmptyTitleDoesNotCrash() {
        let c = BookColors.color(for: "")
        XCTAssertEqual(BookColors.fnv1a32(""), 0x811c_9dc5)
        XCTAssertEqual(c.hex, "#E9C46A")
    }

    func testPinnedSampleCourses() {
        // 中间值：UTF-8 字节 FNV-1a 32 位哈希
        // "高等数学": 0xD70A54DF % 8 = 7 -> #9C6644
        XCTAssertEqual(BookColors.fnv1a32("高等数学"), 0xd70a_54df)
        XCTAssertEqual(BookColors.color(for: "高等数学").hex, "#9C6644")

        // "线性代数": 0xA01B5959 % 8 = 1 -> #2D6A4F
        XCTAssertEqual(BookColors.fnv1a32("线性代数"), 0xa01b_5959)
        XCTAssertEqual(BookColors.color(for: "线性代数").hex, "#2D6A4F")
    }
}
