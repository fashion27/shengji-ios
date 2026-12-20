import SJCore
import SwiftUI

/// 搜索页（由书架推入，没有自己的 NavigationStack）：没输入时显示全部最近录音（本周 / 更早）。
struct SearchView: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI
    var now: Date = Date()

    @State private var query = ""
    @State private var courseFilter: String? = nil
    @State private var transcriptSessions: [ClassSession] = []
    @State private var searchingTranscripts = false
    @State private var deleteTarget: ClassSession? = nil
    @State private var resumeTarget: (session: ClassSession, mode: StudyMode)? = nil
    @State private var gapTarget: ClassSession? = nil
    @State private var cachedNoteHits: [NoteHit] = []
    @State private var lastNoteHitsKey: String = ""

    private struct QAHit: Identifiable {
        let id: String
        let session: ClassSession
        let mark: Mark
    }

    private struct NoteHit: Identifiable {
        let id: String
        let course: String
        let heading: String?
        let snippet: String
    }

    private var q: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var courses: [String] {
        var seen = Set<String>()
        return controller.historySessions.map(\.title).filter { seen.insert(courseKey($0)).inserted && !$0.isEmpty }
    }

    private var filteredRecent: [ClassSession] {
        controller.historySessions.filter { s in
            if let c = courseFilter, courseKey(s.title) != courseKey(c) { return false }
            return true
        }
    }

    private var qaHits: [QAHit] {
        guard !q.isEmpty else { return [] }
        return controller.historySessions.flatMap { s in
            s.marks.filter { m in
                isRealMark(m) && m.error.isEmpty
                    && ([m.question, m.answer, m.basis] + m.keywords)
                        .contains(where: { $0.localizedCaseInsensitiveContains(q) })
            }
            .map { QAHit(id: "\(s.id)-\($0.id)", session: s, mark: $0) }
        }
    }

    private var noteHitsKey: String {
        var h = Hasher()
        h.combine(q)
        h.combine(controller.historyVersion)
        for n in controller.noteSummaries {
            h.combine(n.id)
            h.combine(n.chars)
        }
        return String(h.finalize())
    }

    private var noteHits: [NoteHit] {
        guard !q.isEmpty else { return [] }
        if lastNoteHitsKey == noteHitsKey { return cachedNoteHits }
        return computeNoteHits()
    }

    private func computeNoteHits() -> [NoteHit] {
        guard !q.isEmpty else { return [] }
        var hits: [NoteHit] = []
        for note in controller.noteSummaries where note.chars > 0 {
            var heading: String?
            for (i, block) in MarkdownParser.parse(controller.noteText(for: note.id)).enumerated() {
                switch block {
                case let .heading(_, t):
                    heading = MarkdownParser.plain(t)
                    if heading!.localizedCaseInsensitiveContains(q) {
                        hits.append(NoteHit(id: "\(note.id)-\(i)", course: note.id, heading: heading, snippet: heading!))
                    }
                case let .paragraph(t), let .quote(t):
                    let plain = MarkdownParser.plain(t)
                    if plain.localizedCaseInsensitiveContains(q) {
                        hits.append(NoteHit(id: "\(note.id)-\(i)", course: note.id, heading: heading, snippet: plain))
                    }
                case let .list(items):
                    if let hit = items.map({ MarkdownParser.plain($0.text) }).first(where: { $0.localizedCaseInsensitiveContains(q) }) {
                        hits.append(NoteHit(id: "\(note.id)-\(i)", course: note.id, heading: heading, snippet: hit))
                    }
                default:
                    break
                }
                if hits.count >= 50 { return hits }
            }
        }
        return hits
    }

    private func refreshNoteHitsCache() {
        let key = noteHitsKey
        guard lastNoteHitsKey != key else { return }
        cachedNoteHits = computeNoteHits()
        lastNoteHitsKey = key
    }

    var body: some View {
        List {
            if q.isEmpty {
                let cal = Calendar.current
                let thisWeek = filteredRecent.filter { cal.isDate($0.startedAt, equalTo: now, toGranularity: .weekOfYear) }
                let earlier = filteredRecent.filter { !cal.isDate($0.startedAt, equalTo: now, toGranularity: .weekOfYear) }

                if filteredRecent.isEmpty {
                    ContentUnavailableView("还没有记录", systemImage: "list.bullet.rectangle")
                } else {
                    if !thisWeek.isEmpty {
                        Section("本周") {
                            ForEach(thisWeek) { session in
                                NavigationLink {
                                    SessionDetailView(controller: controller, ui: ui, session: session)
                                } label: {
                                    RecordRow(controller: controller, study: controller.study, session: session, ui: ui)
                                }
                                .lessonSwipe(
                                    controller: controller,
                                    ui: ui,
                                    session: session,
                                    deleteTarget: $deleteTarget,
                                    resumeTarget: $resumeTarget,
                                    gapTarget: $gapTarget
                                )
                            }
                        }
                    }
                    if !earlier.isEmpty {
                        Section("更早") {
                            ForEach(earlier) { session in
                                NavigationLink {
                                    SessionDetailView(controller: controller, ui: ui, session: session)
                                } label: {
                                    RecordRow(controller: controller, study: controller.study, session: session, ui: ui)
                                }
                                .lessonSwipe(
                                    controller: controller,
                                    ui: ui,
                                    session: session,
                                    deleteTarget: $deleteTarget,
                                    resumeTarget: $resumeTarget,
                                    gapTarget: $gapTarget
                                )
                            }
                        }
                    }
                }
            } else {
                if !qaHits.isEmpty {
                    Section("课堂问答") {
                        ForEach(qaHits) { hit in
                            NavigationLink {
                                SessionDetailView(controller: controller, ui: ui, session: hit.session)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(hit.mark.question.isEmpty ? "没听清的问题" : hit.mark.question)
                                        .lineLimit(2)
                                    Text("\(displayCourseName(hit.session.title)) · \(relativeDayText(hit.session.startedAt)) · \(recordingClock(recordingOffset(of: hit.mark, in: hit.session)))")
                                        .font(.subheadline.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                if !transcriptSessions.isEmpty {
                    Section("课次与逐字稿") {
                        ForEach(transcriptSessions) { session in
                            NavigationLink {
                                SessionDetailView(controller: controller, ui: ui, session: session)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(lessonName(session))
                                        .lineLimit(1)
                                    Text("\(isTempLessonTitle(session.title) ? "临时笔记" : displayCourseName(session.title)) · \(relativeDayText(session.startedAt))")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                } else if searchingTranscripts {
                    Section("课次与逐字稿") {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("正在搜索本机逐字稿…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if !noteHits.isEmpty {
                    Section("笔记") {
                        ForEach(noteHits) { hit in
                            NavigationLink {
                                NoteView(controller: controller, ui: ui, course: hit.course, focus: hit.heading)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(hit.snippet).lineLimit(2)
                                    Text([displayCourseName(hit.course), hit.heading].compactMap { $0 }.joined(separator: " · "))
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if !q.isEmpty && !searchingTranscripts && qaHits.isEmpty && transcriptSessions.isEmpty && noteHits.isEmpty {
                ContentUnavailableView.search(text: q)
            }
        }
        .background {
            LessonSwipeHost(
                controller: controller,
                ui: ui,
                deleteTarget: $deleteTarget,
                resumeTarget: $resumeTarget,
                gapTarget: $gapTarget
            )
        }
        .navigationTitle("搜索")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("课程", selection: $courseFilter) {
                        Text("全部课程").tag(String?.none)
                        ForEach(courses, id: \.self) { name in
                            Text(isTempLessonTitle(name) ? "临时笔记" : displayCourseName(name)).tag(String?.some(name))
                        }
                    }
                } label: {
                    Label("筛选", systemImage: "line.3.horizontal.decrease")
                        .symbolVariant(courseFilter != nil ? .circle.fill : .none)
                }
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "问题、答案、逐字稿、笔记")
        .toolbarColorScheme(.light, for: .navigationBar)
        .toolbarBackground(Color(.systemGroupedBackground), for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .background(Color(.systemGroupedBackground))
        .scrollContentBackground(.hidden)
        .environment(\.colorScheme, .light)
        .task(id: q) { await searchTranscripts(q) }
        .onAppear { refreshNoteHitsCache() }
        .onChange(of: noteHitsKey) { _, _ in refreshNoteHitsCache() }
        .onChange(of: controller.historySessions.map(\.id)) { _, ids in
            transcriptSessions.removeAll { !ids.contains($0.id) }
        }
    }

    private func searchTranscripts(_ term: String) async {
        transcriptSessions = []
        searchingTranscripts = !term.isEmpty
        guard !term.isEmpty else { return }
        do { try await Task.sleep(nanoseconds: 240_000_000) } catch { return }
        let lessons = controller.historySessions
        let work = Task.detached(priority: .userInitiated) { () -> [ClassSession] in
            let storage = SessionStore()
            var result: [ClassSession] = []
            for lesson in lessons {
                if Task.isCancelled { return [] }
                let metaMatch = [lesson.title, displayCourseName(lesson.title), lessonName(lesson), lesson.outline?.text ?? ""]
                    .contains(where: { $0.localizedCaseInsensitiveContains(term) })
                if metaMatch || storage.readTranscriptAll(sessionId: lesson.id).localizedCaseInsensitiveContains(term) {
                    result.append(lesson)
                }
            }
            return result
        }
        let result = await withTaskCancellationHandler(
            operation: { await work.value },
            onCancel: { work.cancel() }
        )
        guard !Task.isCancelled, term == q else { return }
        let available = Set(controller.historySessions.map(\.id))
        transcriptSessions = result.filter { available.contains($0.id) }
        searchingTranscripts = false
    }
}
