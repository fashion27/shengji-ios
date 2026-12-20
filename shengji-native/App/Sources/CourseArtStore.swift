import Combine
import Foundation
import SJCore
import UIKit

/// 书色与封面仓库：全 App 共用一份颜色分配，避免同一门课在不同页面撞色或变色。
@MainActor
final class CourseArtStore: ObservableObject {
    static let shared = CourseArtStore()

    private static let storageKey = "sj.book.colors"

    private let inMemoryOnly: Bool
    /// 不加 @Published：在 SwiftUI 的 body 里调用 color(for:) 时绝不能触发 objectWillChange
    private var assignments: [String: Int]
    /// 记住最近一次 prepare 传入的规范化课名列表，供 color(for:) 遇新课时一并避让撞色
    private var knownKeys: [String] = []

    init(inMemoryOnly: Bool? = nil) {
        let isDemo = inMemoryOnly ?? (DemoScene.fromLaunch != nil)
        self.inMemoryOnly = isDemo
        if isDemo {
            self.assignments = [:]
        } else if let saved = UserDefaults.standard.dictionary(forKey: Self.storageKey) as? [String: Int] {
            let validCount = BookColors.palette.count
            self.assignments = saved.filter { (0..<validCount).contains($0.value) }
        } else {
            self.assignments = [:]
        }
    }

    func color(for title: String) -> RGB {
        guard !isKraftTitle(title) else { return kraftBook }
        let key = normalizedKey(title)
        guard !key.isEmpty else { return kraftBook }

        let count = BookColors.palette.count
        if let idx = assignments[key], (0..<count).contains(idx) {
            return BookColors.palette[idx]
        }

        var combined = knownKeys
        if !combined.contains(key) {
            combined.append(key)
        }
        let updated = BookColors.assign(keys: combined, saved: assignments)
        if updated != assignments {
            assignments = updated
            persist()
        }
        let idx = assignments[key] ?? Int(BookColors.fnv1a32(key) % UInt32(count))
        return BookColors.palette[idx]
    }

    /// 只读试算导入课表的书色，沿用已保存的颜色分配，不修改状态也不写盘。
    func previewColors(for keys: [String]) -> [String: Int] {
        BookColors.assign(keys: keys, saved: assignments)
    }

    /// 主封面；本张一律返回 nil，F8 再接
    func cover(for title: String) -> UIImage? {
        nil
    }

    /// 课程页封面；本张一律返回 nil，F8 再接
    func pageCover(for title: String) -> UIImage? {
        nil
    }

    /// 课表变了就调用，给本学期的课一次分好颜色
    func prepare(schedule: [String]) {
        var seen = Set<String>()
        var keys: [String] = []
        for raw in schedule {
            guard !isKraftTitle(raw) else { continue }
            let key = normalizedKey(raw)
            if !key.isEmpty, seen.insert(key).inserted {
                keys.append(key)
            }
        }
        guard !keys.isEmpty else { return }
        knownKeys = keys
        let updated = BookColors.assign(keys: keys, saved: assignments)
        if updated != assignments {
            assignments = updated
            persist()
        }
    }

    func shortName(_ title: String) -> String {
        displayCourseName(title)
    }

    private func normalizedKey(_ title: String) -> String {
        courseKey(displayCourseName(title))
    }

    private func isKraftTitle(_ title: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "临时笔记" || trimmed == "其他" {
            return true
        }
        if isTempLessonTitle(trimmed) {
            return true
        }
        let key = normalizedKey(trimmed)
        return key.isEmpty || key == "临时笔记" || key == "其他"
    }

    private func persist() {
        guard !inMemoryOnly else { return }
        UserDefaults.standard.set(assignments, forKey: Self.storageKey)
    }
}
