import Foundation
import XCTest
@testable import SJCore

final class AnswerPhotoTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let scope = AnswerPhotoPolicy.Scope(lesson: "demo", capture: 3, consent: UUID())
    private let cue = "这张图中每秒有多少帧？"
    private var evidence: PreValidity {
        PreValidity(key: "q", text: cue, evidence: ["rate":"每秒24帧"])
    }

    func testDefaultOmissionAndOnlyAnswerCanCarryImage() throws {
        let encode = JSONEncoder()
        encode.outputFormatting = [.sortedKeys]
        let plain = AskBody.answer(subject: "demo", front: "", tail: "Q")
        XCTAssertEqual(try encode.encode(plain), try encode.encode(plain.attachingJPEG(nil)))
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: encode.encode(plain)) as? [String:Any])
        XCTAssertNil(payload["img"])
        let jpeg = "/9j/"
        let withPhoto = AskBody.answer(subject: "demo", front: "", tail: "Q", pre: true, img: jpeg)
        let photo = try XCTUnwrap(JSONSerialization.jsonObject(with: encode.encode(withPhoto)) as? [String:Any])
        XCTAssertEqual(photo["img"] as? String, jpeg)
        XCTAssertEqual(photo["pre"] as? Bool, true)
        XCTAssertEqual(plain.attachingJPEG(jpeg).img, jpeg)
        XCTAssertNil(AskBody(mode: "summary", kind: "answer", subject: "demo", img: jpeg).img)
        for kind in ["gate", "outline", "recap", "followup", "sum"] {
            let body = AskBody(kind: kind, subject: "demo", img: jpeg).attachingJPEG(jpeg)
            let value = try XCTUnwrap(JSONSerialization.jsonObject(with: encode.encode(body)) as? [String:Any])
            XCTAssertNil(value["img"])
        }
    }

    func testJPEGCeilingAndInvalidData() {
        var data = Data([0xff,0xd8,0xff])
        data.append(Data(repeating: 1, count: 380 * 1024 - data.count))
        XCTAssertEqual(AnswerPhotoPolicy.encodedJPEG(data), data.base64EncodedString())
        data.append(0)
        XCTAssertNil(AnswerPhotoPolicy.encodedJPEG(data))
        XCTAssertNil(AnswerPhotoPolicy.encodedJPEG(Data([0x89,0x50,0x4e,0x47])))
        XCTAssertNil(AnswerPhotoPolicy.encodedJPEG(Data()))
    }

    func testRequiresSameSessionCaptureAndApproval() {
        let photo = AnswerPhotoPolicy(scope: scope, capturedAt: now)
        XCTAssertTrue(photo.usable(in: scope, now: now, question: nil))
        // nil 对应未开启、暂停、放片、未通过中转能力检查。
        XCTAssertFalse(photo.usable(in: nil, now: now, question: nil))
        for stale in [
            AnswerPhotoPolicy.Scope(lesson: "next", capture: 3, consent: scope.consent),
            AnswerPhotoPolicy.Scope(lesson: "demo", capture: 4, consent: scope.consent),
            AnswerPhotoPolicy.Scope(lesson: "demo", capture: 3, consent: UUID())
        ] {
            XCTAssertFalse(photo.usable(in: stale, now: now, question: nil))
        }
    }

    func testUnusedPhotoMayWaitButExpiredRetryAndClockRollbackAreBlocked() {
        var photo = AnswerPhotoPolicy(scope: scope, capturedAt: now)
        XCTAssertFalse(photo.bind(in: scope, now: now, question: "a", anchor: "为什么？",
                                  latest: "再说一次", latestSeq: 1, evidence: evidence))
        XCTAssertFalse(photo.isBound)
        XCTAssertFalse(photo.usable(in: scope, now: now.addingTimeInterval(-1), question: "a"))
        XCTAssertTrue(photo.bind(in: scope, now: now.addingTimeInterval(599), question: "q",
                                 anchor: cue, latest: nil, latestSeq: nil, evidence: evidence))
        XCTAssertFalse(photo.usable(in: scope, now: now.addingTimeInterval(600), question: "q"))
    }

    func testPhotoTakenDuringAQuestionCannotMoveBeforeFirstSend() {
        var photo = AnswerPhotoPolicy(scope: scope, capturedAt: now)
        photo.reserve(for: "q1", evidence: evidence)
        photo.reserve(for: "q2", evidence: evidence)
        XCTAssertFalse(photo.usable(in: scope, now: now, question: "q2"))
        XCTAssertFalse(photo.bind(in: scope, now: now, question: "q2",
                                  anchor: cue, latest: nil, latestSeq: nil, evidence: evidence))
        XCTAssertFalse(photo.bind(in: scope, now: now, question: "q1",
                                  anchor: "示例", latest: nil, latestSeq: nil, evidence: evidence))
        XCTAssertTrue(photo.bind(in: scope, now: now, question: "q1",
                                 anchor: cue, latest: nil, latestSeq: nil, evidence: evidence))
    }

    func testOnlyTheBoundQuestionMayReusePhoto() {
        var photo = AnswerPhotoPolicy(scope: scope, capturedAt: now)
        XCTAssertTrue(photo.bind(in: scope, now: now, question: "q",
                                 anchor: cue, latest: nil, latestSeq: nil, evidence: evidence))
        XCTAssertTrue(photo.isBound)
        XCTAssertTrue(photo.bind(in: scope, now: now.addingTimeInterval(10), question: "q",
                                 anchor: cue, latest: "还有呢？", latestSeq: 8, evidence: evidence))
        XCTAssertFalse(photo.bind(in: scope, now: now.addingTimeInterval(11), question: "q2",
                                  anchor: cue, latest: nil, latestSeq: nil, evidence: evidence))
        XCTAssertFalse(photo.usable(in: scope, now: now.addingTimeInterval(12), question: nil))
        XCTAssertTrue(photo.invalidated(by: "", key: "q", names: []))
        XCTAssertTrue(photo.invalidated(by: "每秒48帧", key: "rate", names: []))
        XCTAssertTrue(photo.invalidated(by: "每秒48帧", key: "new", names: []))
        XCTAssertFalse(photo.invalidated(by: "还有呢？", key: "other", names: []))
        XCTAssertFalse(photo.invalidated(by: "全新的问题？", key: "unrelated", names: [], excluded: true))
        XCTAssertTrue(photo.invalidated(by: cue, key: "q", names: [], excluded: true))
    }

    func testCurrentScreenCueWithoutRoundIsLimitedToOneLineAndTailWindow() {
        var photo = AnswerPhotoPolicy(scope: scope, capturedAt: now)
        XCTAssertTrue(photo.bind(in: scope, now: now, question: nil, anchor: nil,
                                 latest: "看这里的PpT", latestSeq: 4, evidence: evidence))
        XCTAssertFalse(photo.bind(in: scope, now: now, question: nil, anchor: nil,
                                  latest: "看这里的PpT", latestSeq: 5, evidence: evidence))
        XCTAssertTrue(photo.invalidated(by: "看这个", key: "new", names: [], seq: 5))
        XCTAssertFalse(photo.invalidated(by: "看这个", key: "new", names: [], excluded: true, seq: 5))
        XCTAssertFalse(photo.usable(in: scope, now: now.addingTimeInterval(30), question: nil))
    }
}
