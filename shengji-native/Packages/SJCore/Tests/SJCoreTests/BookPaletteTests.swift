import XCTest
@testable import SJCore

final class BookPaletteTests: XCTestCase {
    func testPaletteTable() throws {
        let cases: [(book: String, block: String, k: Int, sheet: String, note: String)] = [
            ("#D7491B", "#AE3B16", 81, "#2C0F06", "#1C0904"),
            ("#F2C94C", "#746024", 48, "#1D1809", "#130F06"),
            ("#2D6A4F", "#2D6A4F", 100, "#0B1B14", "#07110D"),
            ("#FFFFFF", "#636363", 39, "#191919", "#101010"),
            ("#000000", "#000000", 100, "#000000", "#000000"),
            ("#3A86FF", "#2A60B8", 72, "#0B182E", "#070F1D"),
        ]
        let white = RGB(r: 255, g: 255, b: 255)
        for item in cases {
            let book = try XCTUnwrap(RGB(hex: item.book))
            let p = BookPalette(book: book)
            XCTAssertEqual(p.block.hex, item.block, item.book)
            XCTAssertEqual(p.k, item.k, item.book)
            XCTAssertEqual(p.sheet.hex, item.sheet, item.book)
            XCTAssertEqual(p.note.hex, item.note, item.book)
            if p.k > 30 {
                XCTAssertGreaterThanOrEqual(contrastRatio(p.block, white), BookPalette.minContrast, item.book)
            }
        }
    }

    func testHexRoundTrip() {
        XCTAssertEqual(RGB(hex: "#ae3b16")?.hex, "#AE3B16")
        XCTAssertEqual(RGB(hex: "D7491B"), RGB(r: 0xD7, g: 0x49, b: 0x1B))
        XCTAssertNil(RGB(hex: "#12345"))
        XCTAssertNil(RGB(hex: "#GG0000"))
    }

    func testContrastRatio() {
        let white = RGB(r: 255, g: 255, b: 255)
        let black = RGB(r: 0, g: 0, b: 0)
        XCTAssertEqual(contrastRatio(white, black), 21.0, accuracy: 0.01)
        XCTAssertEqual(contrastRatio(white, white), 1.0, accuracy: 0.0001)
    }

    func testClamp() {
        XCTAssertEqual(RGB(r: 300, g: -5, b: 10), RGB(r: 255, g: 0, b: 10))
    }
}
