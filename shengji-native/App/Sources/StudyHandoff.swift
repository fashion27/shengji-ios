import AVFoundation
import Combine
import CryptoKit
import Foundation
import SJCore

enum StudyMode: String, Codable, CaseIterable, Identifiable {
    case local, archive, asr, full
    var id: String { rawValue }
    var paid: Bool { self == .asr || self == .full }
    var title: String {
        switch self {
        case .local: return "仅存本机"
        case .archive: return "保存记录"
        case .asr: return "云端精转（收费）"
        case .full: return "精转并整理（收费）"
        }
    }

    var detail: String {
        switch self {
        case .local: return "仅存本机。"
        case .archive: return "上传字幕、问答、提纲和照片。录音仅存本机。"
        case .asr: return "上传课堂记录、照片和录音。精转按量计费，原件保留。"
        case .full: return "上传课堂记录、照片和录音。精转及整理按量计费，原件保留。"
        }
    }
}

private func studyDigest(_ text: String) -> String {
    Data(SHA256.hash(data: Data(text.utf8))).base64EncodedString()
}

private func mixIdentifier(_ id: String, _ clips: [StudyGapClip]) -> String {
    let signature = clips.sorted { $0.afterPart < $1.afterPart }.map {
        "\($0.afterPart)|\($0.source)|\($0.fileName)|\($0.sourceStartMS)|\($0.durationMS)"
    }.joined(separator: ";")
    return studyDigest(id + ":" + signature)
}

/// 自动设置只对当时确认的 HTTPS 中转生效。不会把旧课自动发到更换后的地址。
struct StudySite {
    let root: URL
    let key: String

    init?(_ address: String) {
        guard let url = RelayHTTPURL.base(address), url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil, url.path.isEmpty || url.path == "/"
        else { return nil }
        root = url
        key = studyDigest(url.absoluteString)
    }

    func link(_ id: String = "") -> URL? {
        var url = URLComponents(url: root, resolvingAgainstBaseURL: false)
        url?.path = "/study/"
        if !id.isEmpty { url?.fragment = "course/" + id }
        return url?.url
    }
}

@MainActor
final class StudyHandoff: ObservableObject {
    struct Receipt: Codable {
        let mode: StudyMode
        let courseID: String
    }

    private static let receiptKey = "sj.study.receipts"
    private static let planKey = "sj.study.plan"
    private static let siteKey = "sj.study.site"
    private let store: SessionStore
    private var task: Task<Void, Never>?
    @Published private(set) var activeID: String?
    @Published private(set) var progress = ""
    @Published private(set) var fraction: Double?
    @Published private var errors: [String: String] = [:]
    @Published private var receipts: [String: Receipt]
    @Published private var plan: StudyMode
    private var siteKey: String?

    /// 合并状态/回执/错误变更（不含 progress、fraction），供 ClassController 转发 objectWillChange
    var stateWillChange: AnyPublisher<Void, Never> {
        Publishers.Merge3(
            $activeID.dropFirst().map { _ in () },
            $receipts.dropFirst().map { _ in () },
            $errors.dropFirst().map { _ in () }
        )
        .eraseToAnyPublisher()
    }

    init(store: SessionStore) {
        self.store = store
        let defaults = UserDefaults.standard
        let data = defaults.data(forKey: Self.receiptKey) ?? Data()
        receipts = (try? JSONDecoder().decode([String: Receipt].self, from: data)) ?? [:]
        plan = StudyMode(rawValue: defaults.string(forKey: Self.planKey) ?? "") ?? .local
        siteKey = defaults.string(forKey: Self.siteKey)
    }

    func select(_ mode: StudyMode, address: String) {
        let key = StudySite(address)?.key
        guard mode == .local || key != nil else { return }
        siteKey = key
        plan = mode
        UserDefaults.standard.set(mode.rawValue, forKey: Self.planKey)
        UserDefaults.standard.set(key, forKey: Self.siteKey)
    }

    func selection(for address: String) -> StudyMode {
        guard let siteKey, siteKey == StudySite(address)?.key else { return .local }
        return plan
    }

    func receipt(_ id: String, address: String) -> Receipt? {
        guard let key = StudySite(address)?.key else { return nil }
        return receipts[key + "." + id]
    }

    // The original recording never changes. A different set of cuts gets its own receipt.
    private func receiptKeyFor(_ id: String, clips: [StudyGapClip], site: StudySite) -> String {
        let edition = clips.isEmpty ? "" : ".mix-" + mixIdentifier(id, clips)
        return site.key + edition + "." + id
    }

    func mixReceipt(_ id: String, clips: [StudyGapClip], address: String) -> Receipt? {
        guard !clips.isEmpty, let site = StudySite(address) else { return nil }
        return receipts[receiptKeyFor(id, clips: clips, site: site)]
    }

    func mixIssue(_ id: String, clips: [StudyGapClip], address: String) -> String? {
        guard !clips.isEmpty, let site = StudySite(address) else { return nil }
        return errors[receiptKeyFor(id, clips: clips, site: site)]
    }

    func status(_ id: String, address: String) -> String {
        guard let receipt = receipt(id, address: address) else { return "仅存本机" }
        if !receipt.courseID.isEmpty { return "已上传" }
        return activeID == id ? progress : "待续传"
    }

    func issue(_ id: String, address: String) -> String? {
        guard let key = StudySite(address)?.key else { return nil }
        return errors[key + "." + id]
    }

    /// 传过、传到一半、补录版、别的中转地址、正在传，都算
    func hasAnyUploadRecord(_ id: String) -> Bool {
        if activeID == id { return true }
        let suffix = "." + id
        return receipts.keys.contains { $0.hasSuffix(suffix) }
    }

    var cacheSignature: String {
        var h = Hasher()
        h.combine(activeID)
        h.combine(receipts.count)
        for k in receipts.keys.sorted() {
            h.combine(k)
            if let r = receipts[k] {
                h.combine(r.courseID)
                h.combine(r.mode.rawValue)
            }
        }
        return String(h.finalize())
    }

    /// 现在这个中转地址里没传完的：录音 ID → 是不是补录版
    func unfinished(address: String) -> [String: Bool] {
        guard let site = StudySite(address) else { return [:] }
        let prefix = site.key
        var out: [String: Bool] = [:]
        for (key, receipt) in receipts {
            guard key.hasPrefix(prefix), receipt.courseID.isEmpty else { continue }
            let rest = String(key.dropFirst(prefix.count))
            let isMix: Bool
            let id: String
            if rest.hasPrefix(".mix-") {
                let afterPrefix = rest.dropFirst(5)
                guard let dot = afterPrefix.firstIndex(of: ".") else { continue }
                id = String(afterPrefix[afterPrefix.index(after: dot)...])
                isMix = true
            } else if rest.hasPrefix(".") {
                id = String(rest.dropFirst(1))
                isMix = false
            } else {
                continue
            }
            guard !id.isEmpty, id != activeID else { continue }
            if let existing = out[id] {
                out[id] = existing && isMix
            } else {
                out[id] = isMix
            }
        }
        return out
    }

    func forget(_ id: String) {
        for key in receipts.keys.filter({ $0.hasSuffix("." + id) }) {
            receipts[key] = nil
            errors[key] = nil
            UserDefaults.standard.removeObject(forKey: StudyClient.resumeKey(key))
        }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(receipts) {
            UserDefaults.standard.set(data, forKey: Self.receiptKey)
        }
    }

    func stopForClass() {
        task?.cancel()
    }

    func start(_ lesson: ClassSession, mode: StudyMode, settings: RelaySettings.Snapshot, clips: [StudyGapClip] = []) {
        guard let site = StudySite(settings.url), activeID == nil, mode != .local, lesson.ended else { return }
        guard clips.isEmpty || mode.paid else { return }
        let key = receiptKeyFor(lesson.id, clips: clips, site: site)
        let password = settings.pass
        if let old = receipts[key], !old.courseID.isEmpty { return }
        activeID = lesson.id
        progress = "正在核对"
        fraction = nil
        errors[key] = nil
        // 先保存待接续标记。若进程中断，只在用户手动接续时查询云端回执。
        receipts[key] = Receipt(mode: mode, courseID: "")
        persist()
        let client = StudyClient(site: site, store: store, key: key)
        task = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            defer {
                self.activeID = nil
                self.task = nil
                self.fraction = nil
            }
            do {
                let result = try await client.send(lesson, mode: mode, password: password, clips: clips) { status, fraction in
                    self.progress = status
                    self.fraction = fraction
                }
                self.receipts[key] = result
                self.persist()
                UserDefaults.standard.removeObject(forKey: StudyClient.resumeKey(key))
            } catch {
                let reason = (error as? StudyError)?.text ?? "连接中断或无法读取本机文件。请保留原件，稍后点“续传”。"
                self.errors[key] = Task.isCancelled ? "上课优先。请下课后再核对这次上传。" : reason
            }
        }
    }
}

private struct StudyError: Error {
    let text: String
    init(_ text: String) { self.text = text }
}

private final class StudyRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// 一个上传使用一个短期会话。只接收中转本身的 Cookie，口令、请求体、响应与地址均不写日志或磁盘缓存。
private final class StudyClient {
    typealias JSON = [String: Any]
    typealias Progress = @MainActor (String, Double?) -> Void
    static let unit = 1 << 20
    static func resumeKey(_ key: String) -> String { "sj.study.files." + key }

    let site: StudySite
    let store: SessionStore
    let key: String
    let session: URLSession

    init(site: StudySite, store: SessionStore, key: String) {
        self.site = site
        self.store = store
        self.key = Self.resumeKey(key)
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieAcceptPolicy = .always
        config.httpShouldSetCookies = true
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 120
        session = URLSession(configuration: config, delegate: StudyRedirectPolicy(), delegateQueue: nil)
    }

    private func request(_ target: String, query: [String: String] = [:],
                         body: JSON? = nil, bytes: Data? = nil) async throws -> JSON {
        try Task.checkCancellation()
        var parts = URLComponents(url: site.root, resolvingAgainstBaseURL: false)
        parts?.path = "/sync/study/" + target
        if !query.isEmpty { parts?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let url = parts?.url else { throw StudyError("请检查中转地址。") }
        var req = URLRequest(url: url)
        req.mainDocumentURL = site.root
        if body != nil || bytes != nil {
            req.httpMethod = "POST"
            req.setValue("1", forHTTPHeaderField: "X-Study")
            if let body {
                req.httpBody = try JSONSerialization.data(withJSONObject: body)
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            } else {
                req.httpBody = bytes
                req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            }
        }
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, http.url == url else {
            throw StudyError("工作台地址发生变化，已停止上传。")
        }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? JSON
        guard (200...299).contains(http.statusCode), let result = json else {
            if http.statusCode == 401 { throw StudyError("请在设置中核对课堂口令。") }
            if let text = json?["error"] as? String, !text.isEmpty, text.count <= 180 {
                throw StudyError(text)
            }
            throw StudyError("还没确认上传结果，请稍后点“续传”核对。")
        }
        return result
    }

    func send(_ lesson: ClassSession, mode: StudyMode, password: String, clips: [StudyGapClip],
              progress: Progress) async throws -> StudyHandoff.Receipt {
        defer { session.invalidateAndCancel() }
        guard !password.isEmpty else { throw StudyError("请先保存课堂口令。") }
        let sid = clips.isEmpty ? "ios-" + lesson.id : "mix-ios-" + mixIdentifier(lesson.id, clips)
        guard ("ios-" + lesson.id).range(of: #"^ios-[a-zA-Z0-9._-]{1,96}$"#, options: .regularExpression) != nil else {
            throw StudyError("本节编号异常，请保留本机原件。")
        }
        let login = try await request("login", body: ["pass": password])
        guard login["ok"] as? Int == 1 else { throw StudyError("请检查课堂登录状态。") }
        do {
            let old = try await request("lesson", query: ["sid": sid])
            guard let oldID = old["id"] as? String else { throw StudyError("还没确认上传结果，请稍后点“续传”核对。") }
            let receipt: StudyHandoff.Receipt
            if oldID.isEmpty {
                await progress("准备上传", nil)
                let payload = try await prepare(lesson, mode: mode, sid: sid, clips: clips)
                let courseID = try await publish(payload, progress: progress)
                receipt = .init(mode: mode, courseID: courseID)
            } else {
                let prior = (old["mode"] as? String).flatMap(StudyMode.init(rawValue:))
                receipt = .init(mode: prior ?? mode, courseID: oldID)
            }
            guard receipt.courseID.range(of: #"^[a-f0-9]{32}$"#, options: .regularExpression) != nil else {
                throw StudyError("无法确认上传结果，请到网页版核对。")
            }
            _ = try? await request("logout", body: [:])
            return receipt
        } catch {
            _ = try? await request("logout", body: [:])
            throw error
        }
    }

    private struct Asset {
        let file: URL
        let slot: String
        let size: Int
        let stamp: String
        let modifiedAt: Date

        func checksum(prefixLength: Int? = nil) throws -> String {
            let input = try FileHandle(forReadingFrom: file)
            defer { try? input.close() }
            var digest = SHA256()
            let length = prefixLength ?? size
            var count = 0
            while count < length {
                try Task.checkCancellation()
                guard let chunk = try input.read(upToCount: min(1 << 20, length - count)), !chunk.isEmpty else {
                    throw StudyError("素材内容发生变化，请重新核对。")
                }
                digest.update(data: chunk)
                count += chunk.count
            }
            if prefixLength == nil, let extra = try input.read(upToCount: 1), !extra.isEmpty {
                throw StudyError("素材内容发生变化，请重新核对。")
            }
            return digest.finalize().map { String(format: "%02x", $0) }.joined()
        }

        init(file: URL, slot: String, maxBytes: Int) throws {
            let meta = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey])
            guard meta.isRegularFile == true, meta.isSymbolicLink != true, let bytes = meta.fileSize,
                  bytes > 0, let modified = meta.contentModificationDate else {
                throw StudyError("课程文件为空或不可用，请核对本机原件。")
            }
            guard bytes <= maxBytes else {
                throw StudyError(slot.hasPrefix("a") ? "单段录音不能超过 256 MiB。" : "单张照片不能超过 5 MiB。")
            }
            self.file = file
            self.slot = slot
            self.size = bytes
            self.modifiedAt = modified
            stamp = studyDigest("\(file.lastPathComponent)|\(bytes)|\(modified.timeIntervalSince1970)")
        }
    }

    private struct Payload {
        var document: JSON
        var parts: [JSON]
        var photos: [JSON]
        var files: [Asset]

        var body: JSON {
            var json = document
            json["parts"] = parts
            json["photos"] = photos
            return json
        }
    }

    private func prepare(_ lesson: ClassSession, mode: StudyMode, sid: String, clips: [StudyGapClip]) async throws -> Payload {
        let title = lesson.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let outline = lesson.outline?.text ?? ""
        let transcript = try store.transcriptForStudy(sessionID: lesson.id)
        let marks = realMarks(lesson.marks)
        let photoFiles = store.photoURLs(sessionId: lesson.id)
        guard title.unicodeScalars.count <= 120, lesson.parts.count <= 100,
              marks.count <= 1000, photoFiles.count <= 64,
              outline.unicodeScalars.count <= 80000, transcript.unicodeScalars.count <= 500000 else {
            throw StudyError("本节资料超过工作台的长度或数量限制，请先导出原件。")
        }
        guard mode.paid || !marks.isEmpty || !photoFiles.isEmpty ||
                !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                !outline.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw StudyError("没有可存的字幕、问答、提纲或照片。本机录音仍保留。")
        }
        if mode.paid && lesson.parts.isEmpty {
            throw StudyError("本节没有录音，不能精转。")
        }
        let markerRows: [JSON] = try marks.map { m in
            guard m.question.unicodeScalars.count <= 8000, m.answer.unicodeScalars.count <= 8000,
                  m.basis.unicodeScalars.count <= 1000, m.error.unicodeScalars.count <= 1000 else {
                throw StudyError("有问答超过工作台长度限制，已保留本机原文。")
            }
            return ["kind": m.kind, "question": m.question, "answer": m.answer, "basis": m.basis,
                    "part": m.part, "t": m.t, "error": m.error]
        }
        var payload = Payload(document: [
            "sid": sid, "mode": mode.rawValue, "title": title,
            "subject": title.unicodeScalars.count <= 80 ? title : "",
            "started": Self.millis(lesson.startedAt), "transcript": transcript,
            "outline": outline, "marks": markerRows
        ], parts: [], photos: [], files: [])
        let gaps = StudyGapAudio.gaps(in: lesson)
        if !clips.isEmpty {
            guard mode.paid, lesson.parts.count + clips.count <= 100,
                  Set(clips.map(\.afterPart)).count == clips.count,
                  try StudyGapAudio.clips(for: lesson, store: store) == clips else {
                throw StudyError("补录列表已经变化或段数超过上限，请重新打开本课。")
            }
            payload.document["baseSid"] = "ios-" + lesson.id
            let label = title.isEmpty ? "课堂记录" : title
            payload.document["title"] = String(label.unicodeScalars.prefix(112)) + " · 补录版"
        }
        let placeholder = String(repeating: "0", count: 32)
        var audioBytes = 0
        for (i, part) in lesson.parts.enumerated() {
            try Task.checkCancellation()
            guard part.idx == i, part.file.hasSuffix(".m4a"), !part.file.contains("/") else {
                throw StudyError("录音段编号或文件名异常，请保留本机存档。")
            }
            var seconds = part.endedAt?.timeIntervalSince(part.startedAt) ?? 0
            let url = store.audioURL(sessionId: lesson.id, fileName: part.file)
            if mode.paid {
                let file = try Asset(file: url, slot: "a\(payload.parts.count)", maxBytes: 256 * Self.unit)
                audioBytes += file.size
                guard audioBytes <= 1024 * Self.unit else { throw StudyError("本课录音超过 1 GiB。") }
                payload.files.append(file)
            }
            if mode.paid || seconds <= 0 {
                let audio = AVURLAsset(url: url)
                if let real = try? await audio.load(.duration), real.seconds.isFinite, real.seconds > 0 {
                    seconds = real.seconds
                } else if mode.paid {
                    throw StudyError("第 \(i+1) 段录音无法读取，请检查后再提交精转。")
                }
            }
            guard seconds.isFinite, seconds > 0 || i == lesson.parts.count - 1 else {
                throw StudyError("第 \(i+1) 段时长缺失，无法安全定位问答。")
            }
            let phoneIndex = payload.parts.count
            let measured = max(0, seconds)
            var phone: JSON = ["part": phoneIndex, "seconds": measured, "upload": mode.paid ? placeholder : ""]
            if !clips.isEmpty {
                guard measured > 0, let file = payload.files.last else {
                    throw StudyError("主录音没有时长，无法合并。")
                }
                phone["source"] = "iphone"
                phone["originalPart"] = part.idx
                let net = part.endedAt?.timeIntervalSince(part.startedAt) ?? 0
                phone["phoneSeconds"] = net > 0 ? net : measured
                phone["sha256"] = try file.checksum()
            }
            payload.parts.append(phone)

            if let clip = clips.first(where: { $0.afterPart == part.idx }) {
                guard let gap = gaps.first(where: { $0.afterPart == clip.afterPart }),
                      clip.source == "watch" || clip.source == "ipad",
                      clip.durationMS > 0, clip.sourceStartMS >= 0,
                      clip.durationMS <= gap.lengthMS,
                      !clip.fileName.contains("/"), clip.fileName.hasSuffix(".m4a") else {
                    throw StudyError("补录与暂停区间不符，请重新核对。")
                }
                let url = clip.fileURL(in: lesson, store: store)
                let index = payload.parts.count
                let supplement = try Asset(file: url, slot: "a\(index)", maxBytes: 256 * Self.unit)
                let asset = AVURLAsset(url: url)
                let duration = try await asset.load(.duration)
                guard duration.seconds.isFinite, duration.seconds > 0,
                      abs(duration.seconds - clip.seconds) < 0.15 else {
                    throw StudyError("已裁剪的音频时长发生变化，请重新补录。")
                }
                audioBytes += supplement.size
                guard audioBytes <= 1024 * Self.unit else { throw StudyError("本课音频超过 1 GiB。") }
                payload.files.append(supplement)
                payload.parts.append(["part": index, "seconds": clip.seconds,
                                      "upload": placeholder, "source": clip.source,
                                      "afterPart": clip.afterPart,
                                      "sourceStart": Double(clip.sourceStartMS) / 1000,
                                      "gapSeconds": Double(gap.lengthMS) / 1000,
                                      "sha256": try supplement.checksum()])
            }
        }

        if !clips.isEmpty {
            guard payload.parts.count == lesson.parts.count + clips.count else {
                throw StudyError("有补录未找到对应的暂停，请核对这节课。")
            }
            let originals = payload.parts.filter { ($0["source"] as? String) == "iphone" }
            let check = try await request("mix-check", body: ["baseSid": "ios-" + lesson.id, "originals": originals])
            guard let matching = check["reuse"] as? [Int] else {
                throw StudyError("未能核对原课转写，请稍后重试。")
            }
            var skip = Set<String>()
            for index in payload.parts.indices {
                if let original = payload.parts[index]["originalPart"] as? Int, matching.contains(original) {
                    payload.parts[index]["reuse"] = true
                    payload.parts[index]["upload"] = ""
                    skip.insert("a\(index)")
                }
            }
            payload.files.removeAll { skip.contains($0.slot) }
        }
        var captured = [String: Date]()
        for mark in lesson.marks where mark.kind == "photo" {
            if let name = mark.imageFile { captured[name] = mark.at }
        }
        let names = Set(photoFiles.map { "photos/" + $0.lastPathComponent })
        guard Set(captured.keys).isSubset(of: names) else { throw StudyError("本机有照片缺失，未提交不完整资料。") }
        var photoBytes = 0
        for (i, url) in photoFiles.enumerated() {
            let file = try Asset(file: url, slot: "p\(i)", maxBytes: 5 * Self.unit)
            photoBytes += file.size
            guard photoBytes <= 32 * Self.unit else { throw StudyError("本课照片合计超过 32 MiB。") }
            let date = captured["photos/" + url.lastPathComponent] ?? file.modifiedAt
            payload.files.append(file)
            payload.photos.append(["at": Self.millis(date), "upload": placeholder])
        }
        guard try JSONSerialization.data(withJSONObject: payload.body).count <= 2 * Self.unit else {
            throw StudyError("本节文本与标记超过 2 MiB，已保留完整原件。")
        }
        return payload
    }

    private static func millis(_ value: Date) -> Int64 {
        Int64((value.timeIntervalSince1970 * 1000).rounded())
    }

    private func publish(_ payload: Payload, progress: Progress) async throws -> String {
        var data = payload
        let total = data.files.reduce(0) { $0 + $1.size }
        var done = 0
        var fingerprints = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        for file in payload.files {
            var meta = data.document.filter { ["title", "subject", "sid"].contains($0.key) }
            meta["ext"] = "." + file.file.pathExtension
            meta["slot"] = file.slot
            meta["size"] = file.size
            meta["verifyPrefix"] = true
            let reservation = try await request("init", body: meta)
            guard let upload = reservation["upload"] as? String,
                  upload.range(of: #"^[a-f0-9]{32}$"#, options: .regularExpression) != nil,
                  let offset = reservation["offset"] as? Int, (0...file.size).contains(offset),
                  let index = Int(file.slot.dropFirst()) else {
                throw StudyError("无法核对上传进度，请稍后点“续传”。")
            }
            // 分段来源固定为本节只读原件。远端已有数据时，必须与原设备记录的文件、上传编号一致。
            let fingerprint = studyDigest(upload + file.stamp)
            if offset > 0 && fingerprints[file.slot] != fingerprint {
                throw StudyError("本机文件与上次上传不一致，已停止续传。")
            }
            if offset > 0, let remote = reservation["prefixSha256"] {
                guard let hash = remote as? String, try file.checksum(prefixLength: offset) == hash else {
                    throw StudyError("已传内容与本机原件无法核对，已暂停续传。")
                }
            }
            fingerprints[file.slot] = fingerprint
            UserDefaults.standard.set(fingerprints, forKey: key)
            let handle = try FileHandle(forReadingFrom: file.file)
            defer { try? handle.close() }
            try handle.seek(toOffset: UInt64(offset))
            var cursor = offset
            while cursor < file.size {
                try Task.checkCancellation()
                let amount = min(Self.unit, file.size - cursor)
                guard let bytes = try handle.read(upToCount: amount), bytes.count == amount else {
                    throw StudyError("本机文件读取不完整，已暂停上传。")
                }
                let result = try await request("chunk", query: ["upload": upload, "offset": String(cursor)], bytes: bytes)
                guard let next = result["offset"] as? Int, next == cursor + bytes.count else {
                    throw StudyError("本次上传还没确认，请稍后点“续传”。")
                }
                cursor = next
                let ratio = Double(done + cursor) / Double(total)
                await progress("上传 \(Int(ratio * 100))%", ratio)
            }
            let checked = try Asset(file: file.file, slot: file.slot, maxBytes: file.size)
            guard checked.stamp == file.stamp else { throw StudyError("上传期间原件发生变化，已暂停提交。") }
            done += file.size
            if file.slot.hasPrefix("a") {
                data.parts[index]["upload"] = upload
            } else {
                data.photos[index]["upload"] = upload
            }
        }
        await progress("等待云端确认", nil)
        let result = try await request("lesson", body: data.body)
        guard let id = result["id"] as? String, !id.isEmpty else {
            throw StudyError("上传结果待确认。请点“续传”核对，别重复提交精转。")
        }
        return id
    }
}
