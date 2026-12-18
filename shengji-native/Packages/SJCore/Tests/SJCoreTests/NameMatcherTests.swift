import XCTest
@testable import SJCore

final class NameMatcherTests: XCTestCase {
    func testParsesMixedDelimitersAndDeduplicates() {
        let names = NameMatcher.parse("小明、张三, 李四")
        XCTAssertEqual(names, ["小明", "张三", "李四"])

        let messy = NameMatcher.parse("  小明，张三；小明\n  李四、  ")
        XCTAssertEqual(messy, ["小明", "张三", "李四"])
        XCTAssertEqual(NameMatcher.parse(" , 、 "), [])
    }

    func testInterimIgnoredAndFinalizedTriggersOncePerKey() {
        var matcher = NameMatcher(raw: "小明、张三, 李四", cooldown: 20)
        let t0 = Date(timeIntervalSince1970: 1_000)

        // 未定稿不触发，也不应把 key 锁死
        XCTAssertNil(matcher.hit(key: "1:5", text: "请小明回答", fin: false, now: t0))
        XCTAssertEqual(matcher.hit(key: "1:5", text: "请小明回答问题", fin: true, now: t0.addingTimeInterval(1)), "小明")

        // 同一 key 即使过冷却期也不重复触发
        XCTAssertNil(matcher.hit(key: "1:5", text: "请小明回答问题", fin: true, now: t0.addingTimeInterval(60)))
    }

    func testCooldownAndGenSeparation() {
        var matcher = NameMatcher(raw: "小明、张三", cooldown: 20)
        let t0 = Date(timeIntervalSince1970: 2_000)

        XCTAssertEqual(matcher.hit(key: "1:1", text: "小明起来说一下", fin: true, now: t0), "小明")
        // 20 秒内同称呼不重复命中
        XCTAssertNil(matcher.hit(key: "1:2", text: "小明听到了吗", fin: true, now: t0.addingTimeInterval(19.9)))
        // 另一个称呼不受影响
        XCTAssertEqual(matcher.hit(key: "1:3", text: "张三补充一下", fin: true, now: t0.addingTimeInterval(5)), "张三")
        // 满 20 秒且换链新 gen:id 可以再次命中
        XCTAssertEqual(matcher.hit(key: "2:1", text: "小明再说一遍", fin: true, now: t0.addingTimeInterval(20.0)), "小明")
    }
}
