import Foundation

/// 本周一到周日，每天真正录到的秒数（固定从周一开始，不看系统设置）
public func weekSeconds(
    sessions: [ClassSession],
    recording: ClassSession?,
    audioRunning: Bool,
    now: Date,
    calendar: Calendar = .current
) -> [Int] {
    let todayStart = calendar.startOfDay(for: now)
    let wd = calendar.component(.weekday, from: now) // 周日=1，周一=2，…，周六=7
    let daysFromMonday = (wd + 5) % 7
    guard let monday = calendar.date(byAdding: .day, value: -daysFromMonday, to: todayStart) else {
        return Array(repeating: 0, count: 7)
    }

    var all: [(session: ClassSession, isRecording: Bool)] = sessions
        .filter(\.ended)
        .map { ($0, false) }

    if let rec = recording, !rec.ended {
        all.removeAll { $0.session.id == rec.id }
        all.append((rec, true))
    }

    var totals = Array(repeating: 0.0, count: 7)

    for (session, isRecording) in all {
        let lastIdx = session.parts.last?.idx
        for part in session.parts {
            let dayStart = calendar.startOfDay(for: part.startedAt)
            guard let offset = calendar.dateComponents([.day], from: monday, to: dayStart).day,
                  (0...6).contains(offset) else {
                continue
            }

            if let end = part.endedAt {
                guard part.bytes > 0, part.writeFailed != true, end > part.startedAt else {
                    continue
                }
                totals[offset] += end.timeIntervalSince(part.startedAt)
            } else if isRecording && audioRunning && part.idx == lastIdx && now > part.startedAt {
                totals[offset] += now.timeIntervalSince(part.startedAt)
            }
        }
    }

    return totals.map { max(0, Int($0.rounded(.down))) }
}

/// 每 30 分钟一格，不满一格也算；0 秒是 0 格
public func barCells(_ seconds: Int) -> Int {
    guard seconds > 0 else { return 0 }
    return (seconds + 1799) / 1800
}

/// 柱子几格高：9 和最多那天取大的
public func barRows(_ week: [Int]) -> Int {
    max(9, week.map(barCells).max() ?? 0)
}
