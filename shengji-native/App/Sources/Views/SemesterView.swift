import SJCore
import SwiftUI

/// 学期选择页：每学期一张 frostCard，最多叠 3 本封面；底部设置入学年份。
struct SemesterView: View {
    let shelf: Shelf
    let backdropBook: RGB
    @Binding var selectedSemester: Semester?
    @Binding var enrollYear: Int?
    let onBack: () -> Void

    private var currentYear: Int {
        Calendar.current.component(.year, from: Date())
    }

    private var yearOptions: [Int] {
        Array((currentYear - 8)...currentYear).reversed()
    }

    var body: some View {
        ZStack {
            BookBackdropView(book: backdropBook, tier: .deep)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    // 顶行
                    HStack(spacing: 12) {
                        GlassIcon(systemImage: "chevron.left", label: "返回", action: onBack)
                        PageTitle(text: "学期")
                        Spacer()
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 4)

                    ForEach(shelf.terms) { term in
                        termCard(term)
                            .padding(.horizontal, 16)
                    }

                    // 入学年份行
                    Menu {
                        Button("不填") {
                            enrollYear = nil
                            UserDefaults.standard.removeObject(forKey: "sj.enroll.year")
                        }
                        ForEach(yearOptions, id: \.self) { year in
                            Button("\(String(year)) 年") {
                                enrollYear = year
                                UserDefaults.standard.set(year, forKey: "sj.enroll.year")
                            }
                        }
                    } label: {
                        HStack {
                            Text("入学年份")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(.white)
                            Spacer()
                            Text(enrollYear.map { String($0) } ?? "未填")
                                .font(.system(size: 15))
                                .foregroundStyle(.white.opacity(0.92))
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.6))
                        }
                        .padding(.horizontal, 18)
                        .frame(height: 54)
                        .frostCard(20)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 110)
                }
            }
            .scrollEdgeEffectStyle(.soft, for: .bottom)
        }
        .bookPageChrome()
    }

    private func termCard(_ term: ShelfTerm) -> some View {
        let isCurrent = term.semester == shelf.current
        let title = semesterTitle(term.semester, enrollYear: enrollYear)
        let subtitle = isCurrent ? "本学期" : "\(term.courses.count) 门课"
        let booksToShow: [(title: String, color: RGB)] = {
            if term.courses.isEmpty && !term.temp.isEmpty {
                return [("临时笔记", kraftBook)]
            }
            return term.courses.prefix(3).map { ($0.title, CourseArtStore.shared.color(for: $0.title)) }
        }()

        // 3 本左边缘 172/220/268，顶 18/28/22；2 本用后两个；1 本用最后一个
        let positions: [(x: CGFloat, y: CGFloat)] = [
            (172, 18), (220, 28), (268, 22),
        ]
        let startIdx = max(0, 3 - booksToShow.count)

        return Button {
            selectedSemester = term.semester
            onBack()
        } label: {
            GeometryReader { geo in
                let scale = geo.size.width / 358.0
                ZStack(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(title)
                            .font(.system(size: 22, weight: .bold, design: .serif))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                    }
                    .padding(.leading, 18)
                    .padding(.top, 24)

                    ForEach(Array(booksToShow.enumerated()), id: \.offset) { idx, item in
                        let pos = positions[min(2, startIdx + idx)]
                        DefaultCover(
                            title: displayCourseName(item.title),
                            book: item.color,
                            image: item.title == "临时笔记" ? nil : CourseArtStore.shared.cover(for: item.title),
                            showsShadow: true
                        )
                        .frame(width: 100 * scale, height: 150 * scale)
                        .offset(x: (pos.x - 16) * scale, y: pos.y)
                        .zIndex(Double(idx))
                    }
                }
                .frame(width: geo.size.width, height: 150, alignment: .topLeading)
                .clipped()
            }
            .frame(height: 150)
            .frostCard(20)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
