import Foundation

/// 仅用于本机判断本节新拍的照片能否供这道题使用。每次授权都生成新的标识。
public struct AnswerPhotoPolicy {
    public struct Scope: Equatable {
        public let lesson: String
        public let capture: Int
        public let consent: UUID

        public init(lesson: String, capture: Int, consent: UUID) {
            self.lesson = lesson
            self.capture = capture
            self.consent = consent
        }
    }

    public static let maxBytes = 380 * 1024
    private let scope: Scope
    private let capturedAt: Date
    private var boundAt: Date?
    private var questionKey: String?
    private var sourceSeq: Int?
    private var evidence: PreValidity?
    public var isBound: Bool { boundAt != nil }

    public init(scope: Scope, capturedAt: Date) {
        self.scope = scope
        self.capturedAt = capturedAt
    }

    // 拍照时已有明确问题，即使还没发出第一条请求也不能把图片交给下一题。
    public mutating func reserve(for key: String, evidence: PreValidity) {
        guard !isBound else { return }
        boundAt = capturedAt
        questionKey = key
        self.evidence = evidence
    }

    public static func referencesScreen(_ line: String?) -> Bool {
        guard let line, !line.isEmpty else { return false }
        let text = line.lowercased().filter { !$0.isWhitespace }
        let terms = ["屏幕", "这张图", "这个图", "这段代码", "看这里", "看上面", "黑板",
                     "课件", "ppt", "画面", "你看这", "看这个", "图里", "表格"]
        return terms.contains { text.contains($0) }
    }

    public static func encodedJPEG(_ data: Data) -> String? {
        guard data.count <= maxBytes, data.starts(with: [0xff, 0xd8, 0xff]) else { return nil }
        return data.base64EncodedString()
    }

    /// 照片不能用的具体原因：换了课、撤了授权或重拍（scope），超过 10 分钟或指代过时（expired），题目变了（question）
    public enum Unusable: Equatable { case scope, expired, question }

    public func unusableReason(in current: Scope?, now: Date, question: String?) -> Unusable? {
        guard current == scope else { return .scope }
        guard (0.0..<600.0).contains(now.timeIntervalSince(capturedAt)) else { return .expired }
        guard let boundAt else { return nil }
        guard questionKey == question else { return .question }
        // 没有回合编号时，只认当时的这句指代，并限制在原始末尾窗口内。
        if question == nil, !(0..<ClassroomConstants.tailSec).contains(now.timeIntervalSince(boundAt)) { return .expired }
        return nil
    }

    public func usable(in current: Scope?, now: Date, question: String?) -> Bool {
        unusableReason(in: current, now: now, question: question) == nil
    }

    public mutating func bind(in current: Scope?, now: Date, question: String?,
                              anchor: String?, latest: String?, latestSeq: Int?, evidence: PreValidity) -> Bool {
        guard usable(in: current, now: now, question: question),
              Self.referencesScreen(anchor) || Self.referencesScreen(latest) else { return false }
        if question == nil && (latestSeq == nil || (isBound && sourceSeq != latestSeq)) { return false }
        if !isBound {
            self.boundAt = now
            self.questionKey = question
            self.sourceSeq = latestSeq
            self.evidence = evidence
        }
        return true
    }

    public func invalidated(by text: String, key: String, names: [String],
                            excluded: Bool = false, seq: Int? = nil) -> Bool {
        // 没有明确题目时，另一句重新指向画面不能复用先前的图或答案。
        if isBound, questionKey == nil, !excluded, let seq, sourceSeq != seq,
           Self.referencesScreen(text) { return true }
        return evidence?.invalidated(by: text, key: key, names: names, excluded: excluded) == true
    }
}
