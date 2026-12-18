import SJCore
import SwiftUI

// 标签栏右边独立的搜索：同时搜课堂问答、课次与逐字稿（异步后台读取本机逐字稿）和课程笔记。

struct SearchView: View {
    @ObservedObject var controller: ClassController
    @ObservedObject var ui: ClassUI

    @State private var query = ""
    @State private var transcriptSessions: [ClassSession] = []
    @State private var searchingTranscripts = false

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

    private var noteHits: [NoteHit] {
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

    var body: some View {
        NavigationStack {
            List {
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
                                RecordRow(controller: controller, study: controller.study, session: session)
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
            .listStyle(.insetGrouped)
            .overlay {
                if q.isEmpty {
                    ContentUnavailableView("搜索问答、逐字稿和笔记", systemImage: "magnifyingglass")
                } else if !searchingTranscripts && qaHits.isEmpty && transcriptSessions.isEmpty && noteHits.isEmpty {
                    ContentUnavailableView.search(text: q)
                }
            }
            .navigationTitle("搜索")
            .searchable(text: $query, prompt: "问题、答案、逐字稿、笔记")
            .task(id: q) { await searchTranscripts(q) }
            .onChange(of: controller.historySessions.map(\.id)) { _, ids in
                transcriptSessions.removeAll { !ids.contains($0.id) }
            }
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
                let metaMatch = [lesson.title, displayCourseName(lesson.title), lesson.outline?.text ?? ""]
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
