import Foundation
#if canImport(Darwin)
import CoreFoundation
#endif

public struct IcsCourse: Equatable, Identifiable {
    public let key: String            // courseKey，就是 id
    public let title: String          // 第一条的原名
    public let times: [String]        // 确认页右边那几行
    public let slots: [ScheduleSlot]
    public var id: String { key }

    public init(key: String, title: String, times: [String], slots: [ScheduleSlot]) {
        self.key = key
        self.title = title
        self.times = times
        self.slots = slots
    }
}

public enum IcsError: Error, Equatable {
    case notCalendar
    case noClasses
    case allPast
}

/// 去 BOM 的 UTF-8；不行再试 GB18030；都不行返回 nil
public func decodeIcs(_ data: Data) -> String? {
    var payload = data
    if payload.starts(with: [0xEF, 0xBB, 0xBF]) {
        payload = payload.dropFirst(3)
    }
    if let utf8 = String(data: payload, encoding: .utf8) {
        return utf8
    }
    #if canImport(Darwin)
    let cfEnc = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
    let nsEnc = CFStringConvertEncodingToNSStringEncoding(cfEnc)
    if let gb = String(data: payload, encoding: String.Encoding(rawValue: nsEnc)) {
        return gb
    }
    #endif
    return nil
}

// MARK: - 内部解析结构

private struct IcsProp {
    let name: String
    let params: [String: String]
    let value: String
}

private struct IcsWallTime {
    let y: Int
    let mo: Int
    let d: Int
    let h: Int
    let mi: Int
    let s: Int
    let utc: Bool
    let isDateOnly: Bool
}

private struct IcsEvent {
    let uid: String
    let summary: String
    let start: IcsWallTime
    let zone: String
    let durSec: TimeInterval
    let rrule: [String: String]?
    let exdates: [String]
    let rdates: [Date]
    let recurId: Date?
    let cancelled: Bool
    let sequence: Int
    let stamp: Date?
}

private func icsLogicalLines(_ text: String) -> [String] {
    var s = text
    if s.hasPrefix("\u{FEFF}") { s.removeFirst() }
    s = s.replacingOccurrences(of: "\r\n", with: "\n")
        .replacingOccurrences(of: "\r", with: "\n")
    var out: [String] = []
    for line in s.split(separator: "\n", omittingEmptySubsequences: false) {
        if let first = line.first, (first == " " || first == "\t"), !out.isEmpty {
            out[out.count - 1] += line.dropFirst()
        } else if !line.trimmingCharacters(in: .whitespaces).isEmpty {
            out.append(String(line))
        }
    }
    return out
}

private func icsUnescape(_ s: String) -> String {
    var out = ""
    out.reserveCapacity(s.count)
    var i = s.startIndex
    while i < s.endIndex {
        let ch = s[i]
        if ch == "\\" {
            let next = s.index(after: i)
            if next < s.endIndex {
                let esc = s[next]
                switch esc {
                case "n", "N": out.append("\n")
                case "\\", ",", ";": out.append(esc)
                default:
                    out.append(ch)
                    out.append(esc)
                }
                i = s.index(after: next)
                continue
            }
        }
        out.append(ch)
        i = s.index(after: i)
    }
    return out
}

private func icsParseProp(_ line: String) -> IcsProp {
    var inQuotes = false
    var colonIdx: String.Index?
    var i = line.startIndex
    while i < line.endIndex {
        let c = line[i]
        if c == "\"" {
            inQuotes.toggle()
        } else if c == ":" && !inQuotes {
            colonIdx = i
            break
        }
        i = line.index(after: i)
    }
    let head: String
    let value: String
    if let colonIdx {
        head = String(line[..<colonIdx])
        value = String(line[line.index(after: colonIdx)...])
    } else {
        head = line
        value = ""
    }

    var segs: [String] = []
    var current = ""
    inQuotes = false
    for c in head {
        if c == "\"" {
            inQuotes.toggle()
            current.append(c)
        } else if c == ";" && !inQuotes {
            if !current.isEmpty { segs.append(current) }
            current = ""
        } else {
            current.append(c)
        }
    }
    if !current.isEmpty { segs.append(current) }

    let name = (segs.first ?? "").uppercased()
    var params: [String: String] = [:]
    for seg in segs.dropFirst() {
        if let eq = seg.firstIndex(of: "=") {
            let k = String(seg[..<eq]).uppercased()
            var v = String(seg[seg.index(after: eq)...])
            if v.hasPrefix("\""), v.hasSuffix("\""), v.count >= 2 {
                v = String(v.dropFirst().dropLast())
            }
            params[k] = v
        }
    }
    return IcsProp(name: name, params: params, value: value)
}

private let icsTimeRegex = try! NSRegularExpression(
    pattern: #"^(\d{4})(\d{2})(\d{2})(?:T(\d{2})(\d{2})(\d{2})?(Z)?)?$"#
)

private func icsParseTime(_ raw: String) -> IcsWallTime? {
    let trimmed = raw.trimmingCharacters(in: .whitespaces)
    let ns = trimmed as NSString
    let full = NSRange(location: 0, length: ns.length)
    guard let m = icsTimeRegex.firstMatch(in: trimmed, range: full),
          let y = Int(ns.substring(with: m.range(at: 1))),
          let mo = Int(ns.substring(with: m.range(at: 2))),
          let d = Int(ns.substring(with: m.range(at: 3))) else {
        return nil
    }
    let hasTime = m.range(at: 4).location != NSNotFound
    let h = hasTime ? (Int(ns.substring(with: m.range(at: 4))) ?? 0) : 0
    let mi = (m.range(at: 5).location != NSNotFound) ? (Int(ns.substring(with: m.range(at: 5))) ?? 0) : 0
    let s = (m.range(at: 6).location != NSNotFound) ? (Int(ns.substring(with: m.range(at: 6))) ?? 0) : 0
    let utc = m.range(at: 7).location != NSNotFound
    return IcsWallTime(y: y, mo: mo, d: d, h: h, mi: mi, s: s, utc: utc, isDateOnly: !hasTime)
}

private let icsDurationRegex = try! NSRegularExpression(
    pattern: #"^([+-])?P(?:(\d+)W)?(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?)?$"#
)

private func icsParseDuration(_ raw: String) -> TimeInterval {
    let trimmed = raw.trimmingCharacters(in: .whitespaces)
    let ns = trimmed as NSString
    let full = NSRange(location: 0, length: ns.length)
    guard let m = icsDurationRegex.firstMatch(in: trimmed, range: full) else { return 0 }
    func num(_ idx: Int) -> Double {
        let r = m.range(at: idx)
        guard r.location != NSNotFound else { return 0 }
        return Double(ns.substring(with: r)) ?? 0
    }
    let weeks = num(2)
    let days = num(3)
    let hours = num(4)
    let mins = num(5)
    let secs = num(6)
    let total = (((weeks * 7 + days) * 24 + hours) * 60 + mins) * 60 + secs
    let isNeg = m.range(at: 1).location != NSNotFound && ns.substring(with: m.range(at: 1)) == "-"
    return isNeg ? -total : total
}

private let icsEtcGmtRegex = try! NSRegularExpression(
    pattern: #"^Etc/GMT([+-])(\d{1,2})$"#,
    options: [.caseInsensitive]
)

private func icsResolveTimeZone(_ zone: String, local: TimeZone) -> TimeZone {
    if zone == "Z" {
        return TimeZone(secondsFromGMT: 0)!
    }
    if zone.isEmpty {
        return local
    }
    if let tz = TimeZone(identifier: zone) {
        return tz
    }
    if zone.caseInsensitiveCompare("China Standard Time") == .orderedSame {
        return TimeZone(identifier: "Asia/Shanghai") ?? TimeZone(secondsFromGMT: 8 * 3600)!
    }
    let ns = zone as NSString
    let full = NSRange(location: 0, length: ns.length)
    if let m = icsEtcGmtRegex.firstMatch(in: zone, range: full),
       let hours = Int(ns.substring(with: m.range(at: 2))),
       hours <= 14 {
        let sign = ns.substring(with: m.range(at: 1))
        // POSIX 符号相反：Etc/GMT-8 = UTC+8
        let seconds = (sign == "-" ? hours : -hours) * 3600
        if let tz = TimeZone(secondsFromGMT: seconds) {
            return tz
        }
    }
    return local
}

private func icsWallToDate(_ t: IcsWallTime, zone: String, local: TimeZone) -> Date {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = icsResolveTimeZone(zone, local: local)
    var comps = DateComponents()
    comps.year = t.y
    comps.month = t.mo
    comps.day = t.d
    comps.hour = t.h
    comps.minute = t.mi
    comps.second = t.s
    return cal.date(from: comps) ?? Date(timeIntervalSince1970: 0)
}

private func icsEpochKey(_ date: Date) -> String {
    "T\(Int64(date.timeIntervalSince1970.rounded()))"
}

private func icsDayKey(y: Int, mo: Int, d: Int) -> String {
    "D\(y * 10000 + mo * 100 + d)"
}

private func icsCollapseWhitespace(_ s: String) -> String {
    s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
}

private func icsParseEvents(_ lines: [String], localTZ: TimeZone) -> [IcsEvent] {
    var rawEvents: [[IcsProp]] = []
    var current: [IcsProp]?
    var depth = 0

    for line in lines {
        let prop = icsParseProp(line)
        let up = prop.value.trimmingCharacters(in: .whitespaces).uppercased()
        if prop.name == "BEGIN" {
            if up == "VEVENT" && depth == 0 {
                current = []
            } else if current != nil {
                depth += 1
            }
            continue
        }
        if prop.name == "END" {
            if current != nil && depth > 0 {
                depth -= 1
            } else if let ev = current, up == "VEVENT" {
                rawEvents.append(ev)
                current = nil
            }
            continue
        }
        if current != nil && depth == 0 {
            current!.append(prop)
        }
    }

    var events: [IcsEvent] = []
    for props in rawEvents {
        func first(_ name: String) -> IcsProp? { props.first(where: { $0.name == name }) }
        let summary = first("SUMMARY").map { icsCollapseWhitespace(icsUnescape($0.value)) } ?? ""
        let cancelled = (first("STATUS")?.value.trimmingCharacters(in: .whitespaces).uppercased() == "CANCELLED")
        let uid = first("UID")?.value.trimmingCharacters(in: .whitespaces) ?? ""

        let ds = first("DTSTART")
        let parsedStart = ds.flatMap { prop -> IcsWallTime? in
            guard (prop.params["VALUE"] ?? "").uppercased() != "DATE",
                  let t = icsParseTime(prop.value),
                  !t.isDateOnly else { return nil }
            return t
        }
        let zone = parsedStart.map { $0.utc ? "Z" : (ds?.params["TZID"] ?? "") } ?? ""

        var recurId: Date?
        if let ri = first("RECURRENCE-ID"), let t = icsParseTime(ri.value), !t.isDateOnly {
            let z = t.utc ? "Z" : (ri.params["TZID"] ?? zone)
            recurId = icsWallToDate(t, zone: z, local: localTZ)
        }
        let sequence = first("SEQUENCE").flatMap { Int($0.value.trimmingCharacters(in: .whitespaces)) } ?? 0
        var stamp: Date?
        if let sp = first("DTSTAMP"), let t = icsParseTime(sp.value), !t.isDateOnly {
            let z = t.utc ? "Z" : (sp.params["TZID"] ?? zone)
            stamp = icsWallToDate(t, zone: z, local: localTZ)
        }

        // B01：取消事件有 UID 和 RECURRENCE-ID、没有 DTSTART 时，也要留下来去掉那一次
        guard let st = parsedStart else {
            if cancelled, let recurId, !uid.isEmpty {
                let dummy = IcsWallTime(y: 1970, mo: 1, d: 1, h: 0, mi: 0, s: 0, utc: true, isDateOnly: false)
                events.append(IcsEvent(
                    uid: uid,
                    summary: summary,
                    start: dummy,
                    zone: "Z",
                    durSec: 0,
                    rrule: nil,
                    exdates: [],
                    rdates: [],
                    recurId: recurId,
                    cancelled: true,
                    sequence: sequence,
                    stamp: stamp
                ))
            }
            continue
        }
        let startDate = icsWallToDate(st, zone: zone, local: localTZ)

        var durSec: TimeInterval = 0
        if let de = first("DTEND"), let et = icsParseTime(de.value), !et.isDateOnly {
            let eZone = et.utc ? "Z" : (de.params["TZID"] ?? zone)
            durSec = icsWallToDate(et, zone: eZone, local: localTZ).timeIntervalSince(startDate)
        } else if let du = first("DURATION") {
            durSec = icsParseDuration(du.value)
        }
        if durSec <= 0 {
            durSec = 45 * 60
        }

        var rrule: [String: String]?
        if let rr = first("RRULE") {
            var dict: [String: String] = [:]
            for kv in rr.value.trimmingCharacters(in: .whitespaces).split(separator: ";") {
                if let eq = kv.firstIndex(of: "=") {
                    let k = String(kv[..<eq]).uppercased()
                    let v = String(kv[kv.index(after: eq)...]).uppercased()
                    dict[k] = v
                }
            }
            rrule = dict
        }

        var exdates: [String] = []
        for p in props where p.name == "EXDATE" {
            for raw in p.value.split(separator: ",") {
                guard let t = icsParseTime(String(raw)) else { continue }
                if t.isDateOnly {
                    exdates.append(icsDayKey(y: t.y, mo: t.mo, d: t.d))
                } else {
                    let z = t.utc ? "Z" : (p.params["TZID"] ?? zone)
                    exdates.append(icsEpochKey(icsWallToDate(t, zone: z, local: localTZ)))
                }
            }
        }

        var rdates: [Date] = []
        for p in props where p.name == "RDATE" {
            let isPeriod = (p.params["VALUE"] ?? "").uppercased() == "PERIOD"
            for raw in p.value.split(separator: ",") {
                var token = String(raw).trimmingCharacters(in: .whitespaces)
                if isPeriod || token.contains("/") {
                    token = String(token.split(separator: "/", maxSplits: 1).first ?? "")
                }
                guard let t = icsParseTime(token), !t.isDateOnly else { continue }
                let z = t.utc ? "Z" : (p.params["TZID"] ?? zone)
                rdates.append(icsWallToDate(t, zone: z, local: localTZ))
            }
        }

        if summary.isEmpty && !(cancelled && recurId != nil) { continue }

        events.append(IcsEvent(
            uid: uid,
            summary: summary,
            start: st,
            zone: zone,
            durSec: durSec,
            rrule: rrule,
            exdates: exdates,
            rdates: rdates,
            recurId: recurId,
            cancelled: cancelled,
            sequence: sequence,
            stamp: stamp
        ))
    }
    return events
}

private func icsWeekdayIndex(_ token: String) -> Int? {
    // 去掉前缀序号（如 1FR, -1MO）
    var stripped = token
    while let first = stripped.first, (first == "+" || first == "-" || first.isNumber) {
        stripped.removeFirst()
    }
    let names = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"]
    return names.firstIndex(of: stripped)
}

private func icsExpandOccurrences(
    events: [IcsEvent],
    from: Date,
    to: Date,
    localTZ: TimeZone
) -> [(summary: String, start: Date, end: Date)] {
    // R01：同一 UID + RECURRENCE-ID 的覆盖事件只留一条：SEQUENCE 大的 > DTSTAMP 晚的 > 文件里靠后的
    func overrideBeats(_ candidate: IcsEvent, _ existing: IcsEvent) -> Bool {
        if candidate.sequence != existing.sequence {
            return candidate.sequence > existing.sequence
        }
        let cStamp = candidate.stamp ?? .distantPast
        let eStamp = existing.stamp ?? .distantPast
        if cStamp != eStamp {
            return cStamp > eStamp
        }
        return true
    }
    var bestOverrideIdx: [String: Int] = [:]
    var effectiveEvents: [IcsEvent] = []
    effectiveEvents.reserveCapacity(events.count)
    for ev in events {
        if let rid = ev.recurId, !ev.uid.isEmpty {
            let key = "\(ev.uid)\0\(icsEpochKey(rid))"
            if let idx = bestOverrideIdx[key] {
                if overrideBeats(ev, effectiveEvents[idx]) {
                    effectiveEvents[idx] = ev
                }
            } else {
                bestOverrideIdx[key] = effectiveEvents.count
                effectiveEvents.append(ev)
            }
        } else {
            effectiveEvents.append(ev)
        }
    }

    var movedByUID: [String: Set<String>] = [:]
    for ev in effectiveEvents {
        if let rid = ev.recurId, !ev.uid.isEmpty {
            movedByUID[ev.uid, default: []].insert(icsEpochKey(rid))
        }
    }

    var utcCal = Calendar(identifier: .gregorian)
    utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
    let daySec: TimeInterval = 86400
    let maxOccurrences = 5000

    var results: [(summary: String, start: Date, end: Date)] = []
    var seen = Set<String>()

    func appendIfInRange(summary: String, start: Date, durSec: TimeInterval) {
        guard results.count < maxOccurrences else { return }
        let end = start.addingTimeInterval(durSec)
        guard end > from && start < to else { return }
        let key = "\(summary)@\(Int64(start.timeIntervalSince1970.rounded()))"
        guard seen.insert(key).inserted else { return }
        results.append((summary: summary, start: start, end: end))
    }

    for ev in effectiveEvents where !ev.cancelled {
        guard results.count < maxOccurrences else { break }
        // B01：recurId != nil 的调课事件不能查取消表（自己的原时间就在表里，查了会把只换教室的课删掉）
        var exSet = Set(ev.exdates)
        if ev.recurId == nil, let moved = movedByUID[ev.uid] {
            exSet.formUnion(moved)
        }
        func isExcluded(_ date: Date, wall: IcsWallTime? = nil) -> Bool {
            if exSet.contains(icsEpochKey(date)) { return true }
            if let wall {
                return exSet.contains(icsDayKey(y: wall.y, mo: wall.mo, d: wall.d))
            }
            var tzCal = Calendar(identifier: .gregorian)
            tzCal.timeZone = icsResolveTimeZone(ev.zone, local: localTZ)
            let c = tzCal.dateComponents([.year, .month, .day], from: date)
            if let y = c.year, let mo = c.month, let d = c.day {
                return exSet.contains(icsDayKey(y: y, mo: mo, d: d))
            }
            return false
        }

        let s0 = icsWallToDate(ev.start, zone: ev.zone, local: localTZ)
        if let r = ev.rrule, r["FREQ"] == "WEEKLY", ev.recurId == nil {
            let interval: Int
            if let rawInt = r["INTERVAL"]?.trimmingCharacters(in: .whitespaces), !rawInt.isEmpty {
                if let parsed = Int(rawInt) {
                    interval = min(max(1, parsed), 5200)
                } else if rawInt.allSatisfy({ $0 >= "0" && $0 <= "9" }) {
                    interval = 5200
                } else {
                    interval = 1
                }
            } else {
                interval = 1
            }
            let count = r["COUNT"].flatMap(Int.init).flatMap { $0 >= 1 ? $0 : nil }
            var until: Date?
            if let uRaw = r["UNTIL"], let u = icsParseTime(uRaw) {
                if u.isDateOnly {
                    let uEnd = IcsWallTime(y: u.y, mo: u.mo, d: u.d, h: 23, mi: 59, s: 59, utc: false, isDateOnly: false)
                    until = icsWallToDate(uEnd, zone: ev.zone, local: localTZ)
                } else {
                    until = icsWallToDate(u, zone: u.utc ? "Z" : ev.zone, local: localTZ)
                }
            }

            let dtStartUTC = utcCal.date(from: DateComponents(year: ev.start.y, month: ev.start.mo, day: ev.start.d))!
            let dayNo = Int((dtStartUTC.timeIntervalSince1970 / daySec).rounded())
            let wd0 = utcCal.component(.weekday, from: dtStartUTC) - 1 // SU=0..SA=6

            var days: [Int] = (r["BYDAY"] ?? "")
                .split(separator: ",")
                .compactMap { icsWeekdayIndex(String($0)) }
            if days.isEmpty { days = [wd0] }

            let wkst = icsWeekdayIndex(r["WKST"] ?? "MO") ?? 1
            let offs = Array(Set(days.map { ($0 - wkst + 7) % 7 })).sorted()
            let week0 = dayNo - ((wd0 - wkst + 7) % 7)

            var n = 0
            for w in 0..<1500 {
                if let count, n >= count { break }
                if results.count >= maxOccurrences { break }
                let base = week0 + w * 7 * interval
                var stop = false
                for o in offs {
                    let dn = base + o
                    if dn < dayNo { continue }
                    let dUTC = Date(timeIntervalSince1970: Double(dn) * daySec)
                    let c = utcCal.dateComponents([.year, .month, .day], from: dUTC)
                    let wall = IcsWallTime(
                        y: c.year ?? ev.start.y,
                        mo: c.month ?? ev.start.mo,
                        d: c.day ?? ev.start.d,
                        h: ev.start.h,
                        mi: ev.start.mi,
                        s: ev.start.s,
                        utc: ev.start.utc,
                        isDateOnly: false
                    )
                    let date = icsWallToDate(wall, zone: ev.zone, local: localTZ)
                    if let until, date > until { stop = true; break }
                    n += 1
                    if let count, n > count { stop = true; break }
                    if date >= to { stop = true; break }
                    if isExcluded(date, wall: wall) { continue }
                    appendIfInRange(summary: ev.summary, start: date, durSec: ev.durSec)
                    if results.count >= maxOccurrences { stop = true; break }
                }
                if stop { break }
            }
        } else {
            if !isExcluded(s0, wall: ev.start) {
                appendIfInRange(summary: ev.summary, start: s0, durSec: ev.durSec)
            }
        }

        // 新增 RDATE（重复的不加；也查 EXDATE 与取消表）
        for rd in ev.rdates {
            if results.count >= maxOccurrences { break }
            if isExcluded(rd) { continue }
            appendIfInRange(summary: ev.summary, start: rd, durSec: ev.durSec)
        }
    }

    return results.sorted { $0.start < $1.start }
}

private func icsParseHM(_ raw: String) -> Int {
    let parts = raw.split(separator: ":")
    guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]) else { return Int.max }
    return h * 60 + m
}

public func importIcs(
    _ text: String,
    now: Date,
    timeZone: TimeZone = .current
) -> Result<[IcsCourse], IcsError> {
    let lines = icsLogicalLines(text)
    let hasCalendar = lines.contains {
        let p = icsParseProp($0)
        return p.name == "BEGIN" && p.value.trimmingCharacters(in: .whitespaces).uppercased() == "VCALENDAR"
    }
    guard hasCalendar else {
        return .failure(.notCalendar)
    }

    let events = icsParseEvents(lines, localTZ: timeZone)
    let activeEvents = events.filter { !$0.cancelled && !courseKey($0.summary).isEmpty }
    guard !activeEvents.isEmpty else {
        return .failure(.noClasses)
    }

    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = timeZone

    let from = now.addingTimeInterval(-200 * 86400)
    let to = now.addingTimeInterval(250 * 86400)
    let occurrences = icsExpandOccurrences(events: events, from: from, to: to, localTZ: timeZone)

    let nowComps = cal.dateComponents([.year, .month, .day], from: now)
    let todayStr = String(format: "%04d-%02d-%02d", nowComps.year ?? 1970, nowComps.month ?? 1, nowComps.day ?? 1)
    let todayStart = cal.startOfDay(for: now)
    let currentYear = nowComps.year ?? 1970

    struct SlotKey: Hashable {
        let title: String
        let weekday: Int
        let start: String
        let end: String
    }

    var slotDates: [SlotKey: Set<String>] = [:]
    var slotOrder: [SlotKey] = []

    for occ in occurrences {
        let c = cal.dateComponents([.year, .month, .day, .weekday, .hour, .minute], from: occ.start)
        guard let y = c.year, let mo = c.month, let d = c.day,
              let wdRaw = c.weekday, let sh = c.hour, let sm = c.minute else { continue }
        let weekday = (wdRaw + 5) % 7 // 周一 = 0

        let eh: Int
        let em: Int
        if cal.isDate(occ.start, inSameDayAs: occ.end) {
            let ec = cal.dateComponents([.hour, .minute], from: occ.end)
            eh = ec.hour ?? 23
            em = ec.minute ?? 59
        } else {
            eh = 23
            em = 59
        }

        if (eh * 60 + em) - (sh * 60 + sm) < 1 { continue }

        let startStr = String(format: "%02d:%02d", sh, sm)
        let endStr = String(format: "%02d:%02d", eh, em)
        let dateStr = String(format: "%04d-%02d-%02d", y, mo, d)

        let key = SlotKey(title: occ.summary, weekday: weekday, start: startStr, end: endStr)
        if slotDates[key] == nil {
            slotDates[key] = []
            slotOrder.append(key)
        }
        slotDates[key]!.insert(dateStr)
    }

    // 过滤掉 courseKey 为空的
    let validKeys = slotOrder.filter { !courseKey($0.title).isEmpty }
    guard !validKeys.isEmpty else {
        let allStartsPast = activeEvents.allSatisfy { ev in
            let s0 = icsWallToDate(ev.start, zone: ev.zone, local: timeZone)
            return s0 < todayStart && ev.rdates.allSatisfy { $0 < todayStart }
        }
        return .failure(allStartsPast ? .allPast : .noClasses)
    }

    let allDates = validKeys.flatMap { slotDates[$0] ?? [] }
    if allDates.allSatisfy({ $0 < todayStr }) {
        return .failure(.allPast)
    }

    let wdNames = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]

    struct CourseAcc {
        let key: String
        let title: String
        var slots: [ScheduleSlot]
    }

    var coursesByKey: [String: CourseAcc] = [:]
    var courseOrder: [String] = []

    for sk in validKeys {
        let cKey = courseKey(sk.title)
        let dates = (slotDates[sk] ?? []).sorted()
        let slot = ScheduleSlot(id: nil, weekday: sk.weekday, start: sk.start, end: sk.end, title: sk.title, dates: dates)
        if coursesByKey[cKey] == nil {
            coursesByKey[cKey] = CourseAcc(key: cKey, title: sk.title, slots: [])
            courseOrder.append(cKey)
        }
        coursesByKey[cKey]!.slots.append(slot)
    }

    func formatTimes(for slots: [ScheduleSlot]) -> [String] {
        var weekly: [(wd: Int, startMin: Int, text: String)] = []
        var single: [(dateStr: String, startMin: Int, text: String)] = []
        for s in slots {
            let dates = s.dates ?? []
            let sMin = icsParseHM(s.start)
            if dates.count >= 2 {
                let wdName = (0...6).contains(s.weekday) ? wdNames[s.weekday] : ""
                weekly.append((s.weekday, sMin, "\(wdName) \(s.start)–\(s.end)"))
            } else if let only = dates.first {
                let parts = only.split(separator: "-")
                if parts.count == 3,
                   let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) {
                    let prefix = y == currentYear ? "\(m) 月 \(d) 日" : "\(y) 年 \(m) 月 \(d) 日"
                    single.append((only, sMin, "\(prefix) \(s.start)–\(s.end)"))
                }
            }
        }
        weekly.sort { ($0.wd, $0.startMin, $0.text) < ($1.wd, $1.startMin, $1.text) }
        single.sort { ($0.dateStr, $0.startMin, $0.text) < ($1.dateStr, $1.startMin, $1.text) }

        var seen = Set<String>()
        var lines: [String] = []
        for item in weekly.map(\.text) + single.map(\.text) {
            if seen.insert(item).inserted {
                lines.append(item)
            }
        }
        if lines.count > 4 {
            return Array(lines.prefix(3)) + ["等 \(lines.count - 3) 个时间"]
        }
        return lines
    }

    let courses: [IcsCourse] = courseOrder.compactMap { cKey -> IcsCourse? in
        guard let acc = coursesByKey[cKey] else { return nil }
        let sortedSlots = acc.slots.sorted {
            let a = ($0.weekday, icsParseHM($0.start), icsParseHM($0.end))
            let b = ($1.weekday, icsParseHM($1.start), icsParseHM($1.end))
            return a < b
        }
        return IcsCourse(key: acc.key, title: acc.title, times: formatTimes(for: sortedSlots), slots: sortedSlots)
    }.sorted { a, b in
        let ea = a.slots.first.map { ($0.weekday, icsParseHM($0.start)) } ?? (Int.max, Int.max)
        let eb = b.slots.first.map { ($0.weekday, icsParseHM($0.start)) } ?? (Int.max, Int.max)
        if ea != eb { return ea < eb }
        return a.key < b.key
    }

    return .success(courses)
}
