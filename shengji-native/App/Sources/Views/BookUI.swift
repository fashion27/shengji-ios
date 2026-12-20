import SJCore
import SwiftUI

// MARK: - 固定颜色（不跟书色走）

extension Color {
    static let paper = Color(rgb: RGB(r: 0xFA, g: 0xF8, b: 0xF3))
    static let ink = Color(rgb: RGB(r: 0x1D, g: 0x1F, b: 0x23))
    static let sub = Color(rgb: RGB(r: 0x62, g: 0x5E, b: 0x56))
    static let line = Color(rgb: RGB(r: 0xE4, g: 0xDE, b: 0xD2))
    static let buttonFill = Color(rgb: RGB(r: 0xED, g: 0xE8, b: 0xDD))
    static let danger = Color(rgb: RGB(r: 0xC4, g: 0x21, b: 0x0F))
    static let warnOnPaper = Color(rgb: RGB(r: 0xE2, g: 0x71, b: 0x1D))
    static let warnOnBook = Color(rgb: RGB(r: 0xFF, g: 0xC2, b: 0x4D))
    static let rec = Color(rgb: RGB(r: 0xFF, g: 0x45, b: 0x3A))
}

// MARK: - 书色底色（两档）

struct BookBackdropView: View, Equatable {
    let book: RGB
    let tier: BackdropTier
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func == (lhs: BookBackdropView, rhs: BookBackdropView) -> Bool {
        lhs.book == rhs.book && lhs.tier == rhs.tier
    }

    var body: some View {
        let b = bookBackdrop(book: book, tier: tier)
        ZStack {
            LinearGradient(
                colors: [Color(rgb: b.top), Color(rgb: b.bottom)],
                startPoint: .top,
                endPoint: .bottom
            )
            RadialGradient(
                colors: [
                    Color(rgb: b.glow).opacity(b.glowOpacity),
                    Color(rgb: b.glow).opacity(0),
                ],
                center: UnitPoint(x: 0.85, y: 0.08),
                startRadius: 0,
                endRadius: 330
            )
            RadialGradient(
                colors: [
                    Color(rgb: b.shade).opacity(b.shadeOpacity),
                    Color(rgb: b.shade).opacity(0),
                ],
                center: UnitPoint(x: 0.0, y: 1.0),
                startRadius: 0,
                endRadius: 390
            )
        }
        .ignoresSafeArea()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: book)
        .accessibilityHidden(true)
    }
}

// MARK: - 缓存键（避免录音每秒刷新时重算整库）

func scheduleCacheKey(_ slots: [ScheduleSlot], effectiveFrom: Date?) -> String {
    var h = Hasher()
    h.combine(slots.count)
    h.combine(effectiveFrom?.timeIntervalSince1970)
    for s in slots {
        h.combine(s.weekday)
        h.combine(s.start)
        h.combine(s.end)
        h.combine(s.title)
        h.combine(s.dates?.count ?? -1)
        h.combine(s.dates?.first ?? "")
        h.combine(s.dates?.last ?? "")
    }
    return String(h.finalize())
}

func receiptsCacheKey(unfinished: [String: Bool], activeID: String?, receiptsCount: Int = 0) -> String {
    var h = Hasher()
    h.combine(activeID)
    h.combine(receiptsCount)
    h.combine(unfinished.count)
    for k in unfinished.keys.sorted() {
        h.combine(k)
        h.combine(unfinished[k])
    }
    return String(h.finalize())
}

func minuteDayKey(_ now: Date) -> String {
    let minBucket = Int(now.timeIntervalSince1970 / 60)
    let cal = Calendar.current
    let c = cal.dateComponents([.year, .month, .day], from: now)
    return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)-\(minBucket)"
}

// MARK: - 公共标题、圆按钮与半透明色块

struct PageTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 30, weight: .bold, design: .serif))
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }
}

struct GlassIcon: View {
    let systemImage: String
    let label: String
    var badge: Bool = false
    var badgeBook: RGB = kraftBook
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Color.white.opacity(0.22), in: Circle())
                .overlay(alignment: .topTrailing) {
                    if badge {
                        Circle()
                            .fill(Color.warnOnBook)
                            .frame(width: 10, height: 10)
                            .overlay(
                                Circle()
                                    .stroke(Color(rgb: BookPalette(book: badgeBook).block), lineWidth: 1.5)
                            )
                            .offset(x: -1, y: 1)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

extension View {
    func frostCard(_ radius: CGFloat = 20) -> some View {
        self.background(
            Color.white.opacity(0.12),
            in: RoundedRectangle(cornerRadius: radius, style: .continuous)
        )
    }
}

// MARK: - 书色页系统栏风格辅助

extension View {
    func bookPageChrome() -> some View {
        self
            .toolbar(.hidden, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarColorScheme(.light, for: .tabBar)
    }
}
