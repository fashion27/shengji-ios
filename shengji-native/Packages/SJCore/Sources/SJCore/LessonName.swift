import Foundation

/// 去首尾空白、换行变空格，按 Character 截到 20 个；空的返回 nil
public func cleanDisplayName(_ raw: String) -> String? {
    let normalized = raw
        .replacingOccurrences(of: "\r\n", with: " ")
        .map { $0.isNewline ? Character(" ") : $0 }
    let trimmed = String(normalized).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let clipped = String(trimmed.prefix(20)).trimmingCharacters(in: .whitespacesAndNewlines)
    return clipped.isEmpty ? nil : clipped
}

/// displayName > 提纲里讲得最久的主题 > “12 月 18 日 14:00”
public func lessonName(_ s: ClassSession, calendar: Calendar = .current) -> String {
    if let raw = s.displayName, let custom = cleanDisplayName(raw) {
        return custom
    }
    if let outline = s.outline, let parsed = parseOutline(outline.text) {
        let nonEmpty = parsed.items.filter {
            !$0.topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let nonMovie = nonEmpty.filter { !$0.movie }
        let candidates = nonMovie.isEmpty ? nonEmpty : nonMovie
        var bestItem: OutlineItem?
        var bestDuration = Int.min
        for item in candidates {
            let duration = item.b - item.a
            if bestItem == nil || duration > bestDuration {
                bestItem = item
                bestDuration = duration
            }
        }
        if let topic = bestItem?.topic.trimmingCharacters(in: .whitespacesAndNewlines), !topic.isEmpty {
            return String(topic.prefix(20))
        }
    }
    let c = calendar.dateComponents([.month, .day, .hour, .minute], from: s.startedAt)
    let hm = String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    return "\(c.month ?? 1) 月 \(c.day ?? 1) 日 \(hm)"
}
