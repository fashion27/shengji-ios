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
        XCTAssertEqual(c.hex, "#24614A")
    }

    func testPaletteTableAndContrast() {
        let table: [(hex: String, block: String, k: Int)] = [
            ("#CF4520", "#B03B1B", 85),
            ("#24614A", "#24614A", 100),
            ("#3A63A0", "#3A63A0", 100),
            ("#7A4C9A", "#7A4C9A", 100),
            ("#B4567A", "#974866", 84),
            ("#A8641E", "#8F551A", 85),
            ("#147C86", "#126D76", 88),
            ("#8A2A38", "#8A2A38", 100),
            ("#33406F", "#33406F", 100),
            ("#5B5E6A", "#5B5E6A", 100),
        ]
        XCTAssertEqual(BookColors.palette.map(\.hex), table.map(\.hex))

        let white = RGB(r: 255, g: 255, b: 255)
        for row in table {
            let book = RGB(hex: row.hex)!
            let p = BookPalette(book: book)
            XCTAssertEqual(p.block.hex, row.block, row.hex)
            XCTAssertEqual(p.k, row.k, row.hex)
            XCTAssertGreaterThanOrEqual(contrastRatio(book, white), 4.5, row.hex)
            XCTAssertFalse(bookInkIsDark(on: book), row.hex)
        }

        XCTAssertEqual(kraftBook.hex, "#C9A878")
        let kraftPalette = BookPalette(book: kraftBook)
        XCTAssertEqual(kraftPalette.block.hex, "#736044")
        XCTAssertEqual(kraftPalette.k, 57)
        XCTAssertTrue(bookInkIsDark(on: kraftBook))
    }

    func testPinnedSampleCourses() {
        XCTAssertEqual(BookColors.fnv1a32("高等数学") % 10, 7)
        XCTAssertEqual(BookColors.fnv1a32("线性代数") % 10, 5)
        XCTAssertEqual(BookColors.fnv1a32("大学英语") % 10, 5)
        XCTAssertEqual(BookColors.fnv1a32("普通物理学") % 10, 3)
        XCTAssertEqual(BookColors.fnv1a32("世界通史") % 10, 0)
        XCTAssertEqual(BookColors.color(for: "高等数学").hex, "#8A2A38")
        XCTAssertEqual(BookColors.color(for: "线性代数").hex, "#A8641E")
    }

    func testAssignCollisionAndPersistenceAndOverflow() {
        let map1 = BookColors.assign(keys: ["大学英语", "线性代数", "高等数学", "普通物理学", "世界通史"], saved: [:])
        XCTAssertEqual(map1["大学英语"], 5)
        XCTAssertEqual(map1["线性代数"], 6)
        XCTAssertEqual(map1["高等数学"], 7)
        XCTAssertEqual(map1["普通物理学"], 3)
        XCTAssertEqual(map1["世界通史"], 0)

        let map2 = BookColors.assign(keys: ["大学英语", "线性代数"], saved: ["线性代数": 5])
        XCTAssertEqual(map2["线性代数"], 5)
        XCTAssertEqual(map2["大学英语"], 6)

        // 越界下标按没有处理
        let map3 = BookColors.assign(keys: ["高等数学"], saved: ["高等数学": 99])
        XCTAssertEqual(map3["高等数学"], 7)

        // 11 门课不崩
        let eleven = (1...11).map { "课程\($0)" }
        let map11 = BookColors.assign(keys: eleven, saved: [:])
        XCTAssertEqual(map11.count, 11)
        for (_, idx) in map11 {
            XCTAssertTrue((0..<BookColors.palette.count).contains(idx))
        }
    }

    func testBookBackdropAndSpineSide() {
        let cases: [(hex: String, nt: String, nb: String, ng: String, ns: String, dt: String, db: String, dg: String, ds: String)] = [
            ("#CF4520", "#B03B1B", "#9B3418", "#BD5D42", "#7F2A13", "#822C14", "#722712", "#C57057", "#5E200E"),
            ("#24614A", "#24614A", "#205541", "#4B7C68", "#1A4635", "#1B4837", "#183F30", "#608B79", "#133428"),
            ("#C9A878", "#736044", "#65543C", "#8B7B64", "#534531", "#554732", "#4B3E2C", "#998B75", "#3D3324"),
        ]
        for row in cases {
            let book = RGB(hex: row.hex)!
            let normal = bookBackdrop(book: book, tier: .normal)
            XCTAssertEqual(normal.top.hex, row.nt, row.hex)
            XCTAssertEqual(normal.bottom.hex, row.nb, row.hex)
            XCTAssertEqual(normal.glow.hex, row.ng, row.hex)
            XCTAssertEqual(normal.glowOpacity, 0.24, accuracy: 0.0001)
            XCTAssertEqual(normal.shade.hex, row.ns, row.hex)
            XCTAssertEqual(normal.shadeOpacity, 0.25, accuracy: 0.0001)

            let deep = bookBackdrop(book: book, tier: .deep)
            XCTAssertEqual(deep.top.hex, row.dt, row.hex)
            XCTAssertEqual(deep.bottom.hex, row.db, row.hex)
            XCTAssertEqual(deep.glow.hex, row.dg, row.hex)
            XCTAssertEqual(deep.glowOpacity, 0.38, accuracy: 0.0001)
            XCTAssertEqual(deep.shade.hex, row.ds, row.hex)
            XCTAssertEqual(deep.shadeOpacity, 0.25, accuracy: 0.0001)
        }

        XCTAssertEqual(spineSideColor(book: RGB(hex: "#CF4520")!), RGB(hex: "#CF4520")!.scaled(0.65))
    }
}
