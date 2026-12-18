import Combine
import CryptoKit
import Foundation

// Persist both the exact request eligible for retry and the newest local edit.
// If a response is lost, a subsequent edit must not change the original CAS.
private struct FinalsPending: Codable {
    let rev: Int
    let sent: FinalsValue
    var desired: FinalsValue

    init(_ value: FinalsValue, rev: Int) {
        self.rev = rev
        sent = value
        desired = value
    }
}

private struct FinalsProgress: Codable {
    var records: [String: FinalsRecord] = [:]
    var pending: [String: FinalsPending] = [:]
    var mistakes: [String: String] = [:]

    func value(_ key: String) -> FinalsValue? { pending[key]?.desired ?? records[key]?.value }
    func revision(_ key: String) -> Int { records[key]?.rev ?? 0 }
    func conflicted(_ key: String) -> Bool {
        guard let edit = pending[key] else { return false }
        return edit.rev != revision(key)
    }

    mutating func reconcile(_ key: String) {
        guard let edit = pending[key], let remote = records[key] else { return }
        if edit.desired.matches(remote.value) {
            pending[key] = nil
        } else if edit.sent == remote.value {
            // Rebase a newer grade only over the exact acknowledged value.
            // A merged star-only receipt could contain an unseen remote grade.
            pending[key] = FinalsPending(edit.desired, rev: remote.rev)
        }
        // Any other changed revision remains a visible conflict.
    }
}

private struct FinalsFiles {
    let progress, cache: URL

    init(_ site: StudySite?) throws {
        let key = site?.key.replacingOccurrences(of: "/", with: "_") ?? "offline"
        let manager = FileManager.default
        var folder = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                     appropriateFor: nil, create: true)
            .appendingPathComponent("ShengjiKetang/Finals", isDirectory: true)
            .appendingPathComponent(key, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        progress = folder.appendingPathComponent("progress.json")
        cache = folder.appendingPathComponent("cards.json")
    }

    func read() throws -> FinalsProgress {
        guard FileManager.default.fileExists(atPath: progress.path) else { return FinalsProgress() }
        return try JSONDecoder().decode(FinalsProgress.self, from: Data(contentsOf: progress))
    }

    static func save<T: Encodable>(_ value: T, at file: URL) throws {
        try JSONEncoder().encode(value).write(to: file, options: [.atomic, .completeFileProtection])
    }
}

@MainActor
final class FinalsStore: ObservableObject {
    @Published private(set) var items: [FinalsItem] = []
    @Published private(set) var subjects: [String] = []
    @Published private(set) var plan: [FinalsItem] = []
    @Published private(set) var budget = 30
    @Published private(set) var exams: [String: String] = [:]
    @Published private(set) var status = ""
    @Published private(set) var loading = false
    @Published private(set) var localPack = false
    @Published private(set) var pendingCount = 0
    @Published private(set) var conflicts: [String] = []

    private static weak var owner: FinalsStore?
    // In-memory only. Reopening the view must not spend another failed login
    // attempt unless the user changed credentials or asked to retry manually.
    private static var blockedLogin: SHA256.Digest?
    private var login: SHA256.Digest?
    private let engine = try? FinalsEngine()
    private var files: FinalsFiles?
    private var site: StudySite?
    private var cloud: FinalsCloud?
    private var progress = FinalsProgress()
    private var lookup: [String: FinalsItem] = [:]
    private var syncing = false
    private var refreshQueued: Bool?
    private var retry: Task<Void, Never>?

    static func today() -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let parts = calendar.dateComponents([.year, .month, .day], from: Date())
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    func days(to target: String) -> Int? { engine?.days(Self.today(), target) }
    func state(_ item: FinalsItem) -> FinalsState { FinalsState(progress.value(item.id)) }
    func mistake(_ item: FinalsItem) -> String { progress.mistakes[item.id] ?? "" }
    func courseURL(_ item: FinalsItem) -> URL? {
        guard !localPack, let id = item.source.courseId, !id.isEmpty else { return nil }
        return site?.link(id)
    }

    func examItems(subject: String, kind: String, minutes: Int) -> [FinalsItem] {
        var pool = items.filter {
            (subject.isEmpty || $0.subject == subject) && (kind.isEmpty || $0.kind == kind) && $0.minutes <= minutes
        }.shuffled()
        var chosen: [FinalsItem] = []
        var left = minutes
        while left > 0 {
            let index = pool.firstIndex { $0.minutes <= left && $0.subject != chosen.last?.subject }
                ?? pool.firstIndex { $0.minutes <= left }
            guard let index else { break }
            let item = pool.remove(at: index)
            chosen.append(item)
            left -= item.minutes
        }
        return chosen
    }

    private func display(_ deck: FinalsDeck) {
        var unique = Set<String>()
        items = deck.items.filter { unique.insert($0.id).inserted }
        lookup = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        var names = Set<String>()
        subjects = (deck.subjects + items.map(\.subject)).filter { names.insert($0).inserted }
        do { try engine?.prepare(items) }
        catch { status = "题库准备失败，请重试。" }
        recalculate()
    }

    private func recalculate() {
        budget = progress.value("p_daily")?.minutes ?? 30
        exams = Dictionary(uniqueKeysWithValues: subjects.map {
            ($0, progress.value(FinalsEngine.examKey($0))?.date ?? "")
        })
        pendingCount = progress.pending.count
        conflicts = progress.pending.keys.filter { progress.conflicted($0) }.sorted()
        var states: [String: FinalsValue] = [:]
        for item in items { states[item.id] = progress.value(item.id) }
        do {
            guard let engine else { throw FinalsError.engine }
            let ids = try engine.plan(states, dates: exams, day: Self.today(), budget: budget)
            plan = ids.compactMap { lookup[$0] }
        } catch {
            plan = []
            status = "复习排程未能加载，请检查应用资源。"
        }
    }

    // Never overwrite a damaged or unavailable local file with an empty snapshot.
    private func configure() throws {
        let (settings, code) = RelaySettings.load()
        guard code == 0 else { throw FinalsError.http(401) }
        let next = settings.pass.isEmpty ? nil : StudySite(settings.url)
        let tag = next.map { SHA256.hash(data: Data(($0.key + settings.pass).utf8)) }
        if files != nil && tag == login { return }
        login = tag
        site = next
        cloud = nil
        files = nil
        localPack = false
        progress = FinalsProgress()
        display(FinalsDeck())
        do {
            let storage = try FinalsFiles(next)
            progress = try storage.read()
            files = storage
            if let next {
                cloud = FinalsCloud(site: next)
                if let data = try? Data(contentsOf: storage.cache),
                   let deck = try? JSONDecoder().decode(FinalsDeck.self, from: data) { display(deck) }
            }
            recalculate()
        } catch { throw FinalsError.disk }
    }

    private func persist(_ next: FinalsProgress) throws {
        guard Self.owner === self, let files else { throw FinalsError.disk }
        do { try FinalsFiles.save(next, at: files.progress) }
        catch { throw FinalsError.disk }
        progress = next
        recalculate()
    }

    private func edit(_ key: String, _ value: FinalsValue, mistake: String? = nil) -> Bool {
        var next = progress
        if let mistake { next.mistakes[key] = mistake }
        if cloud == nil {
            next.records[key] = FinalsRecord(rev: next.revision(key) + 1, value: value)
        } else if next.pending[key] != nil {
            next.pending[key]?.desired = value
        } else {
            next.pending[key] = FinalsPending(value, rev: next.revision(key))
        }
        do {
            try persist(next)
            schedule()
            return true
        } catch {
            status = "本机进度未保存，请检查剩余空间或解锁后重试。"
            return false
        }
    }

    func setBudget(_ minutes: Int) {
        guard (5...240).contains(minutes), minutes != budget else { return }
        _ = edit("p_daily", FinalsValue(minutes: minutes))
    }

    func setExam(_ subject: String, date: String) {
        guard subjects.contains(subject), date.isEmpty || days(to: date) != nil else {
            status = "请检查考试日期。"
            return
        }
        _ = edit(FinalsEngine.examKey(subject), FinalsValue(date: date))
    }

    func toggleStar(_ item: FinalsItem) {
        guard lookup[item.id] != nil else { return }
        var current = progress.value(item.id) ?? FinalsValue()
        current.star = !(current.star ?? false)
        _ = edit(item.id, current)
    }

    @discardableResult
    func grade(_ item: FinalsItem, result: String, answer: String) -> Bool {
        guard let engine, lookup[item.id] != nil else {
            status = "题目已变化，请退出本轮重新选题。"
            return false
        }
        do {
            let value = try engine.grade(progress.value(item.id), result: result, day: Self.today())
            let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
            let hint = item.kind == "practice" ? "下次尝试独立完成" : "下次尝试先回忆再看答案"
            let mistake = text.isEmpty ? hint : String(text.prefix(6000))
            return edit(item.id, value, mistake: result == "good" ? nil : mistake)
        } catch {
            status = "评分未保存，请检查系统日期是否早于上次复习。"
            return false
        }
    }

    func conflictLabel(_ key: String) -> String {
        let subject = subjects.first { FinalsEngine.examKey($0) == key }
        let name = key == "p_daily" ? "每日复习时长" : (subject ?? lookup[key]?.title ?? "其他题库记录")
        let kind = lookup[key]?.kind
        let again = kind == "practice" ? "没做出来" : (kind == "theory" ? "没记住" : "未通过")
        let good = kind == "practice" ? "独立完成" : (kind == "theory" ? "记住了" : "通过")
        func describe(_ value: FinalsValue?) -> String {
            guard let value else { return "暂无记录" }
            if let n = value.minutes { return "\(n) 分钟" }
            if let day = value.date { return day.isEmpty ? "未设置日期" : day }
            let star = value.star == true ? "已收藏" : "未收藏"
            guard let count = value.attempts else { return star }
            let result = ["again": again, "hard": "还不熟", "good": good][value.last ?? ""] ?? ""
            return "\(value.day ?? "") · \(count) 次 · \(result) · \(star) · 下次 \(value.due ?? "")"
        }
        return "\(name)\n本机 \(describe(progress.pending[key]?.desired))\n云端 \(describe(progress.records[key]?.value))"
    }

    func resolve(_ key: String, keepLocal: Bool) {
        guard progress.conflicted(key), let edit = progress.pending[key] else { return }
        var next = progress
        next.pending[key] = keepLocal ? FinalsPending(edit.desired, rev: next.revision(key)) : nil
        do {
            try persist(next)
            schedule()
        } catch { status = "未能保存本次选择，请重试。" }
    }

    func importPack(_ url: URL) async {
        guard !loading, files != nil else { status = "请等待本机进度载入后重试。"; return }
        loading = true
        defer { loading = false }
        do {
            let deck = try await Task.detached(priority: .userInitiated) { try FinalsEngine.personal(url) }.value
            guard Self.owner === self, !Task.isCancelled else { return }
            localPack = true
            status = cloud == nil ? "个人题包 · 进度仅保存在本机" : "个人题包 · 内容仅本次使用"
            display(deck)
        } catch { status = "请选择有效的声记个人题包，文件不超过 4 MB，最多 2000 题。" }
    }

    func returnToCloud() async {
        guard !loading else { return }
        localPack = false
        if let files, let data = try? Data(contentsOf: files.cache),
           let deck = try? JSONDecoder().decode(FinalsDeck.self, from: data) {
            display(deck)
        } else { display(FinalsDeck()) }
        await refresh()
    }

    private func merge(_ snapshot: [String: FinalsRecord]) throws {
        var next = progress
        next.records = snapshot
        for key in progress.pending.keys { next.reconcile(key) }
        try persist(next)
    }

    private func flush(_ client: FinalsCloud) async throws {
        while let key = progress.pending.keys.first(where: { !progress.conflicted($0) }),
              let edit = progress.pending[key] {
            guard Self.owner === self else { throw CancellationError() }
            try Task.checkCancellation()
            do {
                let ack = try await client.save(key, rev: edit.rev, value: edit.sent)
                var next = progress
                next.records[key] = ack
                next.reconcile(key)
                try persist(next)
            } catch FinalsError.http(409) {
                try merge(try await client.records())
                if progress.pending[key]?.rev == edit.rev && !progress.conflicted(key) {
                    throw FinalsError.http(409)
                }
            }
        }
    }

    private func schedule(after seconds: UInt64 = 0) {
        guard cloud != nil, login != Self.blockedLogin, !syncing, !progress.pending.isEmpty else { return }
        retry?.cancel()
        retry = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) } catch { return }
            guard let self, Self.owner === self, !self.syncing else { return }
            self.retry = nil
            await self.synchronize(full: false)
        }
    }

    func refresh(automatic: Bool = false) async {
        if syncing {
            refreshQueued = (refreshQueued ?? true) && automatic
            return
        }
        guard !loading else { return }
        Self.owner = self
        retry?.cancel()
        retry = nil
        await synchronize(full: true, automatic: automatic)
    }

    private func synchronize(full: Bool, automatic: Bool = true) async {
        syncing = true
        if full { loading = true }
        var backoff = false
        defer {
            syncing = false
            if full { loading = false }
            if let queued = refreshQueued, Self.owner === self {
                refreshQueued = nil
                Task { await self.refresh(automatic: queued) }
            } else if backoff { schedule(after: 45) }
        }
        do {
            if full {
                try configure()
                recalculate()
            }
            guard let cloud else {
                status = "仅本机 · 可导入题包，设置课堂中转和口令后可使用云端题库。"
                return
            }
            if automatic && login == Self.blockedLogin {
                status = "登录已暂停，请核对课堂口令后手动刷新。"
                return
            }
            try await cloud.connect()
            Self.blockedLogin = nil
            if full { try merge(try await cloud.records()) }
            try await flush(cloud)
            var message = localPack ? "临时题包 · 仅本次使用" : ""
            if full, !localPack {
                let (deck, missing) = try await cloud.loadDeck(fallback: FinalsDeck(items: items))
                try Task.checkCancellation()
                guard Self.owner === self, let files else { return }
                display(deck)
                if !deck.subjects.isEmpty { message = "云端个人题包已同步" }
                if missing > 0 { message = "\(missing) 节课未更新，请稍后刷新。" }
                do { try FinalsFiles.save(deck, at: files.cache) }
                catch { message = "已加载题库，本机离线缓存未能更新。" }
                try await flush(cloud)
            }
            status = message
        } catch is CancellationError {
            return
        } catch FinalsError.http(401) {
            Self.blockedLogin = login
            status = "请在设置中核对课堂口令后刷新。"
        } catch FinalsError.http(429) {
            Self.blockedLogin = login
            status = "登录尝试过多，请稍后手动刷新。"
        } catch FinalsError.http(507) {
            status = "云端空间或进度已达上限，本机待同步项已保留。"
        } catch FinalsError.disk {
            status = "无法读写本机进度，请解锁并检查剩余空间后重试。"
        } catch FinalsError.engine {
            status = "未找到复习算法，请检查应用资源。"
        } catch {
            guard !Task.isCancelled else { return }
            status = "暂时无法同步，已保留本机进度，可稍后刷新。"
            backoff = error is URLError
        }
    }
}
