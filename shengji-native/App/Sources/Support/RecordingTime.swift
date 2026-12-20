import SJCore
import Foundation

// 全 App 的时间都用录音时长（32:05、1:08:15），不用钟点。

func recordingClock(_ seconds: Int) -> String {
    let s = max(0, seconds)
    let h = s / 3600
    let m = (s % 3600) / 60
    let sec = s % 60
    if h > 0 { return String(format: "%d:%02d:%02d", h, m, sec) }
    return String(format: "%d:%02d", m, sec)
}

/// 「1:35」这类时长，用在记录列表右侧。
func durationText(_ seconds: Int) -> String {
    let m = max(0, seconds) / 60
    if m >= 60 { return String(format: "%d:%02d", m / 60, m % 60) }
    return "\(m) 分钟"
}

/// 一条标记在整节录音里的位置（秒）。
/// 照片标记自带 offsetSec；问答标记用「第几段录音 + 段内秒数」换算。
/// skipping：播放器没拼进去的录音文件名，换算时不计它们的时长（只影响问答标记）
/// 落在跳过的段里的标记，定位到该段原本开始的地方（也就是下一段的开头）
func recordingOffset(of mark: Mark, in session: ClassSession, skipping: Set<String> = []) -> Int {
    func length(_ p: SessionPart) -> Int {
        guard let end = p.endedAt else { return 0 }
        return max(0, Int(end.timeIntervalSince(p.startedAt)))
    }
    if let o = mark.offsetSec {
        guard !skipping.isEmpty else { return max(0, o) }
        // offsetSec 按全部录音段累计；减去它前面被跳过的段。全程用小数累计，最后才取整，免得误差逐段累积
        let target = TimeInterval(max(0, o))
        var acc: TimeInterval = 0, removed: TimeInterval = 0
        for p in session.parts {
            let len = p.endedAt.map { max(0, $0.timeIntervalSince(p.startedAt)) } ?? 0
            if target < acc + len {
                return Int((skipping.contains(p.file) ? acc - removed : target - removed).rounded())
            }
            if skipping.contains(p.file) { removed += len }
            acc += len
        }
        return max(0, Int((target - removed).rounded()))
    }
    var before = 0
    for p in session.parts {
        if p.idx == mark.part { return skipping.contains(p.file) ? before : before + mark.t }
        if skipping.contains(p.file) { continue }
        before += length(p)
    }
    return mark.t
}

/// 提纲的分钟数是开课后经过的时间（含课间暂停），播放器只拼有效录音段。
/// 把「开课后第几秒」换算成播放器里的位置；落在暂停里就跳到恢复录音的地方。
/// skipping：播放器没拼进去的录音文件名，按课间暂停处理
func playbackOffset(forElapsed seconds: Int, in session: ClassSession, skipping: Set<String> = []) -> Int {
    let target = session.startedAt.addingTimeInterval(TimeInterval(max(0, seconds)))
    var acc: TimeInterval = 0
    for p in session.parts.filter({ $0.bytes > 0 && !skipping.contains($0.file) }).sorted(by: { $0.idx < $1.idx }) {
        let end = p.endedAt ?? p.startedAt
        if target < p.startedAt { return Int(acc) }
        if target <= end { return Int(acc + target.timeIntervalSince(p.startedAt)) }
        acc += max(0, end.timeIntervalSince(p.startedAt))
    }
    return Int(acc)
}

/// 一节课的录音总长（秒），按每段的起止时间算。
func recordingLength(of session: ClassSession) -> Int {
    sessionElapsedSeconds(session, now: session.parts.last?.endedAt ?? session.startedAt)
}

/// 记录列表、详情页标题下用的日期：今天 / 昨天 / 周一 / 12月8日。
func relativeDayText(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
    if calendar.isDateInToday(date) { return "今天" }
    if calendar.isDateInYesterday(date) { return "昨天" }
    if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day,
       days < 7 {
        return date.formatted(.dateTime.weekday(.abbreviated).locale(Locale(identifier: "zh_CN")))
    }
    return date.formatted(.dateTime.month(.defaultDigits).day().locale(Locale(identifier: "zh_CN")))
}

let hourMinute: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm"
    return f
}()
