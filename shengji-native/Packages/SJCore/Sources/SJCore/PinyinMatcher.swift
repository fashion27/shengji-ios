import Foundation

/// 拼音同音称呼匹配器（N1a）：
/// - 按标点与空白分句（不跨分句拼接）；
/// - 2 字及以上称呼转去声调音节数组，做完整音节边界的连续子序列比对；
/// - 单字称呼只认原字精确包含；
/// - 可选近似音仅用于同一分句中有直接叫人提示的多字汉字称呼，精确匹配始终优先；
/// - 中间结果同一 key 持续命中 >= stableFor（默认 0.25s）触发，fin 命中立即触发；
/// - 同一 key 只触发一次，同称呼 cooldown 秒冷却；支持判否时回滚冷却。
public struct PinyinMatcher {
    private struct CompiledName {
        let raw: String
        let literal: Bool
        let syllables: [String]
        let folded: [String]
    }

    private struct PendingHit {
        let name: String
        let since: Date
        var approximate: Bool
    }

    public private(set) var names: [String]
    public let stableFor: TimeInterval
    public let cooldown: TimeInterval
    public var fuzzy: Bool = false {
        didSet {
            if oldValue && !fuzzy {
                pending = pending.filter { !$0.value.approximate }
            }
        }
    }

    private var compiled: [CompiledName]
    private var firedKeys: Set<String> = []
    private var firedOrder: [String] = []
    private var pending: [String: PendingHit] = [:]
    private var lastHitAt: [String: Date] = [:]
    private var previousHitAt: [String: Date?] = [:]

    private static let clauseSeparators = CharacterSet(
        charactersIn: "。！？，、；：.,!?;:\"“”'‘’（）()…—\n\r\t "
    )

    public init(names: [String], stableFor: TimeInterval = ClassroomConstants.nameStableSecV2, cooldown: TimeInterval = ClassroomConstants.nameCooldownSec) {
        var seen = Set<String>()
        var cleaned: [String] = []
        for n in names {
            let trimmed = n.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, seen.insert(trimmed).inserted {
                cleaned.append(trimmed)
            }
        }
        self.names = cleaned
        self.stableFor = stableFor
        self.cooldown = cooldown
        self.compiled = cleaned.map(Self.compile)
    }

    public init(raw: String, stableFor: TimeInterval = ClassroomConstants.nameStableSecV2, cooldown: TimeInterval = ClassroomConstants.nameCooldownSec) {
        self.init(names: NameMatcher.parse(raw), stableFor: stableFor, cooldown: cooldown)
    }

    /// 喂入一条实时字幕（中间结果或定稿），达到触发条件时返回命中的称呼原文。
    public mutating func feed(key: String, text: String, fin: Bool, now: Date) -> String? {
        guard !compiled.isEmpty, !text.isEmpty else {
            // 空的中间修订也表示撤回。后续同编号再次出现称呼时要重新计时。
            pending.removeValue(forKey: key)
            return nil
        }
        guard !firedKeys.contains(key) else {
            if fin { pending.removeValue(forKey: key) }
            return nil
        }

        guard let hit = matchDetail(in: text) else {
            pending.removeValue(forKey: key)
            return nil
        }
        let matched = hit.name

        if fin {
            pending.removeValue(forKey: key)
            return tryFire(key: key, name: matched, now: now)
        }

        if let prev = pending[key], prev.name == matched {
            if now >= prev.since.addingTimeInterval(stableFor) {
                pending.removeValue(forKey: key)
                return tryFire(key: key, name: matched, now: now)
            }
            if prev.approximate != hit.approximate { pending[key]?.approximate = hit.approximate }
        } else {
            pending[key] = PendingHit(name: matched, since: now, approximate: hit.approximate)
        }
        return nil
    }

    /// 只调度最早截止时间。字幕继续变长但称呼未变时不延后。
    public func nextDeadline() -> Date? {
        pending.values.map(\.since).min()?.addingTimeInterval(stableFor)
    }

    /// 无需等下一次识别回调。带回原句编号，不能拿最新一句代替触发点名的句子。
    public mutating func pollHit(now: Date) -> (key: String, name: String)? {
        while let first = pending.min(by: { a, b in
            a.value.since == b.value.since ? a.key < b.key : a.value.since < b.value.since
        }) {
            guard now >= first.value.since.addingTimeInterval(stableFor) else { break }
            pending.removeValue(forKey: first.key)
            if let name = tryFire(key: first.key, name: first.value.name, now: now) {
                return (first.key, name)
            }
        }
        return nil
    }

    public mutating func poll(now: Date) -> String? {
        pollHit(now: now)?.name
    }

    /// 失去实时输入时仅清理未稳定的候选，不清空已经确认的冷却与句子去重记录。
    public mutating func clearPending() {
        pending.removeAll(keepingCapacity: true)
    }

    /// 判定为「否」时退回冷却，避免误判吃掉随后 20 秒的真点名。
    public mutating func rollbackCooldown(for name: String) {
        guard let prevOpt = previousHitAt.removeValue(forKey: name) else { return }
        if let prev = prevOpt {
            lastHitAt[name] = prev
        } else {
            lastHitAt.removeValue(forKey: name)
        }
    }

    /// 仅用于判定未完成时原称呼已被撤回。允许同一编号重新稳定，已确认点名仍只触发一次。
    public mutating func retractPendingGate(key: String, name: String) {
        guard firedKeys.remove(key) != nil else { return }
        firedOrder.removeAll { $0 == key }
        pending.removeValue(forKey: key)
        rollbackCooldown(for: name)
    }

    /// 热更新称呼列表：保留仍存在称呼的冷却与已触发句记录，清掉已删除称呼的冷却和待稳定记录。
    public mutating func updateNames(_ newNames: [String]) {
        var seen = Set<String>()
        var cleaned: [String] = []
        for n in newNames {
            let trimmed = n.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, seen.insert(trimmed).inserted {
                cleaned.append(trimmed)
            }
        }
        if cleaned == names { return }
        self.names = cleaned
        self.compiled = cleaned.map(Self.compile)
        let valid = Set(cleaned)
        lastHitAt = lastHitAt.filter { valid.contains($0.key) }
        previousHitAt = previousHitAt.filter { valid.contains($0.key) }
        // 新增称呼可能与原先唯一的近似候选冲突，等待下一条字幕重新确认。
        pending = pending.filter { valid.contains($0.value.name) && !$0.value.approximate }
    }

    /// 纯匹配测试入口（不计状态、不计冷却）。
    public func match(in text: String) -> String? {
        matchDetail(in: text)?.name
    }

    private static func compile(_ raw: String) -> CompiledName {
        let compact = raw.filter { !$0.isWhitespace }
        let single = compact.count < 2
        let sounds = single ? [] : syllables(of: compact)
        let han = raw.allSatisfy(isCJK) && sounds.count == raw.count
        return CompiledName(raw: raw, literal: single || han, syllables: sounds,
                            folded: han ? sounds.map(fold) : [])
    }

    private func matchDetail(in text: String) -> (name: String, approximate: Bool)? {
        guard !compiled.isEmpty else { return nil }
        let clauses = text
            .components(separatedBy: Self.clauseSeparators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !clauses.isEmpty else { return nil }

        // 先找全部原字，再找全部同音。拉丁字母仍按完整词元匹配，不做子串匹配。
        for target in compiled where target.literal {
            if clauses.contains(where: { $0.contains(target.raw) }) { return (target.raw, false) }
        }
        let clauseSyllables = clauses.map { Self.syllables(of: $0) }
        for target in compiled where !target.syllables.isEmpty {
            if clauseSyllables.contains(where: { Self.containsSubsequence($0, target.syllables) }) {
                return (target.raw, false)
            }
        }

        guard fuzzy, let width = compiled.lazy.map({ $0.folded.count }).max(), width >= 2 else { return nil }
        var candidate: String?
        for (clause, tokens) in zip(clauses, clauseSyllables) {
            // 只允许句首或明确邀请词之后的连续汉字。复用上面的音节，避免在实时流中重复转拼音。
            let invitation = Self.invitations.first { clause.hasPrefix($0) }
            let start = invitation?.count ?? 0
            let spoken = clause.dropFirst(start)
            if spoken.hasPrefix("大家") || spoken.hasPrefix("各位") || spoken.hasPrefix("同学们") { continue }
            let count = spoken.prefix(width).prefix(while: Self.isCJK).count
            guard count >= 2, tokens.count >= start + count else { continue }
            let folded = tokens.dropFirst(start).prefix(count).map(Self.fold)
            for target in compiled where !target.folded.isEmpty && folded.starts(with: target.folded) {
                let rest = String(spoken.dropFirst(target.folded.count))
                guard Self.directCall(rest, invited: invitation != nil) else { continue }
                if let candidate, candidate != target.raw { return nil }
                candidate = target.raw
            }
        }
        guard let candidate else { return nil }
        return (candidate, true)
    }

    private static let invitations = ["接下来请", "下面请", "现在请", "我们请", "再请", "有请", "请问", "请", "麻烦", "下一位", "点名"]
    private static let directCue = try! NSRegularExpression(
        pattern: #"^(?:同学)?(?:请|麻烦)?(?:(?:你|您)?(?:再|来|上来|起来|站起来)?(?:回答|答一下|说说|讲讲|谈谈|补充一下|解释一下|举个例|举手|站起来|起立)|(?:你|您)(?:觉得|认为|怎么看|怎么想))(?!过|了|的)"#
    )

    private static func directCall(_ rest: String, invited: Bool) -> Bool {
        if invited && (rest.isEmpty || rest == "同学") { return true }
        return directCue.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)) != nil
    }

    /// 只归一音节的声母和指定韵尾，不拼接相邻音节。
    private static func fold(_ syllable: String) -> String {
        var s = syllable
        if s.hasPrefix("zh") || s.hasPrefix("ch") || s.hasPrefix("sh") {
            s.remove(at: s.index(after: s.startIndex))
        } else if s.hasPrefix("n") {
            s = "l" + String(s.dropFirst())
        }
        if s.hasSuffix("ang") || s.hasSuffix("eng") || s.hasSuffix("ing") { s.removeLast() }
        return s
    }

    /// 把一个分句拆成去声调的完整音节序列：每个汉字独立转音节，连续拉丁字母/数字作为一个词元。
    public static func syllables(of text: String) -> [String] {
        var tokens: [String] = []
        var asciiBuf = ""

        func flushAscii() {
            if !asciiBuf.isEmpty {
                tokens.append(asciiBuf.lowercased())
                asciiBuf.removeAll(keepingCapacity: true)
            }
        }

        for ch in text {
            if isCJK(ch) {
                flushAscii()
                let raw = String(ch)
                let latin = raw
                    .applyingTransform(.toLatin, reverse: false)?
                    .applyingTransform(.stripDiacritics, reverse: false)?
                    .lowercased() ?? raw.lowercased()
                let clean = latin.filter { $0.isLetter || $0.isNumber }
                if !clean.isEmpty {
                    tokens.append(clean)
                }
            } else if ch.isASCII && (ch.isLetter || ch.isNumber) {
                asciiBuf.append(ch)
            } else {
                flushAscii()
            }
        }
        flushAscii()
        return tokens
    }

    private mutating func tryFire(key: String, name: String, now: Date) -> String? {
        if let last = lastHitAt[name], now.timeIntervalSince(last) < cooldown {
            return nil
        }
        // 首次命中也要保存「此前没有记录」，避免回滚时误判为没有快照。
        previousHitAt[name] = .some(lastHitAt[name])
        lastHitAt[name] = now
        markFired(key)
        return name
    }

    private mutating func markFired(_ key: String) {
        if firedKeys.insert(key).inserted {
            firedOrder.append(key)
            if firedOrder.count > 2000 {
                for old in firedOrder.prefix(500) {
                    firedKeys.remove(old)
                }
                firedOrder.removeFirst(500)
            }
        }
    }

    private static func containsSubsequence(_ haystack: [String], _ needle: [String]) -> Bool {
        guard !needle.isEmpty, haystack.count >= needle.count else { return false }
        let limit = haystack.count - needle.count
        for i in 0...limit {
            var ok = true
            for j in 0..<needle.count {
                if haystack[i + j] != needle[j] {
                    ok = false
                    break
                }
            }
            if ok { return true }
        }
        return false
    }

    private static func isCJK(_ ch: Character) -> Bool {
        guard ch.unicodeScalars.count == 1, let v = ch.unicodeScalars.first?.value else { return false }
        return (0x3400...0x9FFF).contains(v) || (0xF900...0xFAFF).contains(v)
    }
}
