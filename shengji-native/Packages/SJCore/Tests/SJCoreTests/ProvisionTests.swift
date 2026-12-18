import XCTest
@testable import SJCore

final class ProvisionTests: XCTestCase {
    /// 做一个假的描述文件：前后是二进制垃圾，中间夹一段 XML plist
    private func fakeProvision(expiration: Date) throws -> Data {
        let plist = try PropertyListSerialization.data(
            fromPropertyList: ["Name": "test", "ExpirationDate": expiration, "TeamName": "x"],
            format: .xml, options: 0)
        var d = Data([0x30, 0x82, 0x1f, 0x00, 0xff, 0xfe, 0x06, 0x09])
        d.append(Data(repeating: 0xa5, count: 300))
        d.append(plist)
        d.append(Data([0x00, 0xa0, 0x82, 0xff]))
        d.append(Data(repeating: 0x5a, count: 200))
        return d
    }

    func testParsesExpirationFromBinaryWrapper() throws {
        let exp = Date(timeIntervalSince1970: 1_800_000_000)
        let got = Provision.expiration(from: try fakeProvision(expiration: exp))
        XCTAssertEqual(got?.timeIntervalSince1970 ?? 0, exp.timeIntervalSince1970, accuracy: 1)
    }

    func testMissingOrGarbageIsNil() {
        XCTAssertNil(Provision.expiration(from: Data()))
        XCTAssertNil(Provision.expiration(from: Data(repeating: 0x41, count: 1000)))
        XCTAssertNil(Provision.expiration(from: Data("<plist version=\"1.0\"><dict>".utf8)))   // 没有结尾
        XCTAssertNil(Provision.expiration(at: nil))
        XCTAssertNil(Provision.expiration(at: URL(fileURLWithPath: "/nonexistent/embedded.mobileprovision")))
    }

    func testStatus() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(ExpiryStatus.of(expiration: nil, now: now), .unsigned)
        XCTAssertEqual(ExpiryStatus.of(expiration: now.addingTimeInterval(-1), now: now), .expired)
        XCTAssertTrue(ExpiryStatus.of(expiration: now.addingTimeInterval(3600), now: now).showsRedBanner)
        XCTAssertTrue(ExpiryStatus.of(expiration: now.addingTimeInterval(2 * 86_400), now: now).showsRedBanner)
        XCTAssertFalse(ExpiryStatus.of(expiration: now.addingTimeInterval(2 * 86_400 + 60), now: now).showsRedBanner)
        XCTAssertFalse(ExpiryStatus.unsigned.showsRedBanner)
    }

    func testText() {
        XCTAssertEqual(ExpiryStatus.ok(secondsLeft: 6.5 * 86_400).text, "还剩 6 天")
        XCTAssertEqual(ExpiryStatus.soon(secondsLeft: 5 * 3600).text, "快过期了：还剩 5 小时，连上电脑续签")
        XCTAssertEqual(ExpiryStatus.soon(secondsLeft: 30).text, "快过期了：还剩 1 分钟，连上电脑续签")
    }
}
