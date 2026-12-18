import Foundation

// Run the unmodified application bridge on a Mac with bundled, synthetic data.
@main
struct FinalsSmoke {
    static func main() throws {
        let engine = try FinalsEngine()
        let raw = #"{"id":"fixture","subject":"示例","cards":[{"q":"如何添加关键帧？","a":"选中图层，添加关键帧。"}]}"#
        let cards = try engine.course(Data(raw.utf8), id: "fixture")
        precondition(cards.count == 1 && cards[0].kind == "practice")
        let id = cards[0].id
        precondition(id == "i_4593c6edb104c941773d02c2e0ff5193")
        precondition(FinalsEngine.examKey("Demo📚") == "e_f74004640c707c5c")
        try engine.prepare(cards)
        let day = "2026-12-16"
        let plan = try engine.plan([:], dates: [:], day: day, budget: 10)
        precondition(plan == [id])
        var s = try engine.grade(nil, result: "again", day: day)
        precondition(s.attempts == 1 && s.misses == 1 && s.due == "2026-12-17")
        s = try engine.grade(s, result: "good", day: day)
        precondition(s.level == 0 && FinalsState(s).weak)
        let later = try engine.plan([id: s], dates: [:], day: day, budget: 10)
        precondition(later.isEmpty)
        for next in ["2026-12-17", "2026-12-18", "2026-12-21"] {
            s = try engine.grade(s, result: "good", day: next)
        }
        precondition(FinalsState(s).mastered)
        let pack = #"{"format":"sj-personal-1","duration":15,"lessons":[],"subjects":["Demo"],"items":[{"id":"i_0123456789abcdef01234567","subject":"Demo","kind":"theory","type":"Recall","title":"Title","prompt":"Prompt","answer":"Answer","focus":"","steps":[],"tips":[],"checks":[],"minutes":2,"priority":2,"source":{"lesson":"s1","label":"Lesson","quote":"Quote","seconds":2}}]}"#
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data(pack.utf8).write(to: path)
        defer { try? FileManager.default.removeItem(at: path) }
        let deck = try FinalsEngine.personal(path)
        let downloaded = try FinalsEngine.personalData(Data(pack.utf8))
        precondition(downloaded.items == deck.items && downloaded.subjects == deck.subjects)
        precondition(deck.items.count == 1 && deck.items[0].source.courseId == nil)
        try Data(#"{"format":"sj-finals-1","records":{}}"#.utf8).write(to: path)
        do {
            _ = try FinalsEngine.personal(path)
            fatalError("A progress backup must not be treated as a study pack")
        } catch {}
        print("PASS native course keys, dates, planning, grading, personal pack and rejection")
    }
}
