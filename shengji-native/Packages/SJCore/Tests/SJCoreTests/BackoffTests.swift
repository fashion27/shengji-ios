import XCTest
@testable import SJCore

final class BackoffTests: XCTestCase {
    func testBackoffSequenceAndReset() {
        var backoff = Backoff()
        let firstEight = (0..<8).map { _ in backoff.next() }
        XCTAssertEqual(firstEight, [1, 2, 4, 8, 15, 30, 30, 30])

        backoff.reset()
        XCTAssertEqual(backoff.attempt, 0)
        XCTAssertEqual(backoff.next(), 1)
        XCTAssertEqual(backoff.next(), 2)
    }

    func testDecideStopsOnFatalAndRetriesOtherwise() {
        var backoff = Backoff()
        XCTAssertEqual(decide(fatalReason: nil, backoff: &backoff), .retry(after: 1))
        XCTAssertEqual(decide(fatalReason: nil, backoff: &backoff), .retry(after: 2))

        XCTAssertEqual(decide(fatalReason: "口令不对", backoff: &backoff), .stop(reason: "口令不对"))
        // 致命分支不推进退避计数
        XCTAssertEqual(backoff.attempt, 2)
        XCTAssertEqual(decide(fatalReason: nil, backoff: &backoff), .retry(after: 4))
    }
}
