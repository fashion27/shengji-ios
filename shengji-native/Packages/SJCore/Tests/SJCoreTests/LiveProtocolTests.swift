import XCTest
@testable import SJCore

final class LiveProtocolTests: XCTestCase {
    func testLiveURLNormalization() {
        XCTAssertEqual(LiveURL.make("https://example.com")?.absoluteString, "wss://example.com/live")
        XCTAssertEqual(LiveURL.make("https://example.com/")?.absoluteString, "wss://example.com/live")
        XCTAssertEqual(LiveURL.make("http://10.0.0.2:8787")?.absoluteString, "ws://10.0.0.2:8787/live")
        XCTAssertEqual(LiveURL.make("http://10.0.0.2:8787/")?.absoluteString, "ws://10.0.0.2:8787/live")
        XCTAssertEqual(LiveURL.make("wss://example.com/live")?.absoluteString, "wss://example.com/live")
        XCTAssertEqual(LiveURL.make("https://example.com/live/")?.absoluteString, "wss://example.com/live")
        XCTAssertEqual(LiveURL.make("ws://127.0.0.1:9000/sub")?.absoluteString, "ws://127.0.0.1:9000/sub/live")
        XCTAssertEqual(LiveURL.make("  example.com:8443  ")?.absoluteString, "wss://example.com:8443/live")
    }

    func testLiveURLRejectsInvalidInput() {
        XCTAssertNil(LiveURL.make(""))
        XCTAssertNil(LiveURL.make("   \n  "))
        XCTAssertNil(LiveURL.make("https://"))
        XCTAssertNil(LiveURL.make("ftp://example.com"))
        XCTAssertNil(LiveURL.make("https://bad host.com"))
    }

    func testLiveHelloEncodesExpectedFields() throws {
        let longSubject = String(repeating: "课", count: 80)
        let hello = LiveHello(pass: "secret-pass", subject: longSubject)
        XCTAssertEqual(hello.names, [])
        XCTAssertEqual(hello.subject.count, 60)

        let text = try hello.encodedText()
        let obj = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        XCTAssertEqual(obj?["pass"] as? String, "secret-pass")
        XCTAssertEqual(obj?["names"] as? [String], [])
        XCTAssertEqual((obj?["subject"] as? String)?.count, 60)
    }

    func testParseAllValidMessages() {
        XCTAssertEqual(LiveMessage.parse(#"{"t":"ok"}"#), .ok)
        XCTAssertEqual(LiveMessage.parse(#"{"t":"hb","every":10}"#), .hb(every: 10))
        XCTAssertEqual(LiveMessage.parse(#"{"t":"hb"}"#), .hb(every: nil))
        XCTAssertEqual(
            LiveMessage.parse(#"{"t":"s","id":7,"text":"今天讲第三章","fin":true}"#),
            .sentence(id: 7, text: "今天讲第三章", fin: true)
        )
        XCTAssertEqual(
            LiveMessage.parse(#"{"t":"s","id":8,"text":"正在说","fin":false}"#),
            .sentence(id: 8, text: "正在说", fin: false)
        )
        XCTAssertEqual(
            LiveMessage.parse(#"{"t":"err","msg":"额度用完了","code":"quota","fatal":true}"#),
            .err(msg: "额度用完了", code: "quota", fatal: true)
        )
        XCTAssertEqual(
            LiveMessage.parse(#"{"t":"err","msg":"临时抖动","fatal":false}"#),
            .err(msg: "临时抖动", code: nil, fatal: false)
        )
        XCTAssertEqual(
            LiveMessage.parse(#"{"t":"bye","reason":"口令不对","fatal":true}"#),
            .bye(reason: "口令不对", fatal: true)
        )
    }

    func testParseMalformedAndUnknownMessages() {
        XCTAssertEqual(LiveMessage.parse(""), .unknown)
        XCTAssertEqual(LiveMessage.parse("not json"), .unknown)
        XCTAssertEqual(LiveMessage.parse("[]"), .unknown)
        XCTAssertEqual(LiveMessage.parse(#"{"t":"future"}"#), .unknown)
        XCTAssertEqual(LiveMessage.parse(#"{"t":"s","text":"缺id"}"#), .unknown)
        XCTAssertEqual(LiveMessage.parse(#"{"t":"s","id":true,"text":"坏id"}"#), .unknown)
    }
}
