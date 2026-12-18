import XCTest
@testable import SJCore

final class LogRecordTests: XCTestCase {
    func testMinuteLogContainsNoSensitiveKeys() throws {
        let entry = MinuteLog(
            at: Date(timeIntervalSince1970: 1_700_000_000),
            battery: 0.85,
            batteryState: "unplugged",
            thermal: "nominal",
            appState: "background",
            net: "wifi",
            ws: "connected",
            framesSent: 600,
            captions: 12,
            captionChars: 184,
            nameHits: 1,
            event: "通知"
        )
        let data = try SessionLogStore.encodeLine(entry)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.hasSuffix("\n"))

        let jsonObj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let keys = Set(jsonObj.keys)
        XCTAssertFalse(keys.contains("pass"))
        XCTAssertFalse(keys.contains("url"))
        XCTAssertFalse(keys.contains("text"))
        XCTAssertFalse(keys.contains("subject"))
        XCTAssertFalse(keys.contains("names"))
        XCTAssertEqual(keys, [
            "at", "battery", "batteryState", "thermal", "appState",
            "net", "ws", "framesSent", "captions", "captionChars", "nameHits", "event",
        ])

        let decoded = try SessionLogStore.decodeLine(data)
        XCTAssertEqual(decoded, entry)
    }

    func testAppendAndPruneKeepsLatestTenFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sj-log-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let base = Date(timeIntervalSince1970: 1_700_000_000)
        var created: [URL] = []
        for i in 0..<13 {
            let ts = base.addingTimeInterval(Double(i * 60))
            let url = SessionLogStore.makeFileURL(in: dir, now: ts, suffix: String(format: "%02d", i))
            let row = MinuteLog(
                at: ts,
                battery: 0.9,
                batteryState: "unplugged",
                thermal: "nominal",
                appState: "active",
                net: "wifi",
                ws: "connected",
                framesSent: i * 10,
                captions: i,
                captionChars: i * 5,
                nameHits: 0,
                event: nil
            )
            try SessionLogStore.append(row, to: url)
            created.append(url)
        }

        let kept = try SessionLogStore.prune(in: dir, keep: 10)
        XCTAssertEqual(kept.count, 10)

        let remaining = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "jsonl" }
        XCTAssertEqual(remaining.count, 10)

        // 最早的 3 个文件应当已被删除，最新的 10 个都在
        for i in 0..<3 {
            XCTAssertFalse(FileManager.default.fileExists(atPath: created[i].path))
        }
        for i in 3..<13 {
            XCTAssertTrue(FileManager.default.fileExists(atPath: created[i].path))
        }
    }
}
