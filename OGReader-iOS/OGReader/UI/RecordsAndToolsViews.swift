import SwiftUI

// MARK: - Highlights Hub

struct HighlightsHubView: View {
    var onOpenHighlight: ((String, Int, String) -> Void)? = nil
    private let db = AppDatabase.shared
    @State private var query = ""

    private var filtered: [HighlightEntity] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return db.highlights }
        return db.highlights.filter {
            $0.text.localizedCaseInsensitiveContains(q) || ($0.note?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    private func bookTitle(for id: String) -> String {
        db.books.first(where: { $0.id == id })?.title
            ?? db.removedBooks.first(where: { $0.id == id })?.title
            ?? "삭제된 책"
    }

    private func exportMarkdown() -> String {
        var md = "# OG Reader 하이라이트\n\n"
        let grouped = Dictionary(grouping: filtered, by: \.bookId)
        for (bid, items) in grouped {
            md += "## \(bookTitle(for: bid))\n\n"
            for h in items {
                md += "> \(h.text)\n"
                if let note = h.note, !note.isEmpty {
                    md += "- 메모: \(note)\n"
                }
                md += "\n"
            }
        }
        return md
    }

    var body: some View {
        List {
            if filtered.isEmpty {
                ContentUnavailableView("하이라이트가 없습니다", systemImage: "highlighter")
            }
            ForEach(filtered) { h in
                let canOpen = onOpenHighlight != nil && db.getBook(h.bookId) != nil
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(bookTitle(for: h.bookId))
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        Spacer()
                        if canOpen {
                            Image(systemName: "arrow.up.right.square")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(h.text)
                        .font(.body)
                        .padding(6)
                        .background((Color(cssHex: h.color) ?? .yellow).opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
                    if let note = h.note, !note.isEmpty {
                        Text(note).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
                .onTapGesture {
                    if canOpen {
                        onOpenHighlight?(h.bookId, h.spineIndex, h.id)
                    }
                }
            }
            .onDelete { idx in
                for i in idx { db.deleteHighlight(id: filtered[i].id) }
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppSettings.shared.themeMode.readerTheme?.bgColor ?? Color(.systemGroupedBackground))
        .navigationTitle("하이라이트 (\(filtered.count))")
        .searchable(text: $query, prompt: "하이라이트·메모 검색")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: exportMarkdown()) {
                    Image(systemName: "square.and.arrow.up")
                }
                .disabled(filtered.isEmpty)
            }
        }
    }
}

// MARK: - Reviews Hub & Editor

struct ReviewsHubView: View {
    private let db = AppDatabase.shared

    private func title(for bookId: String) -> String {
        db.books.first(where: { $0.id == bookId })?.title
            ?? db.removedBooks.first(where: { $0.id == bookId })?.title
            ?? "삭제된 책"
    }

    private func exportAllMarkdown() -> String {
        var md = "# OG Reader 독후감\n\n"
        for r in db.reviews {
            let stars = r.rating > 0 ? String(repeating: "★", count: r.rating) : ""
            md += "## \(title(for: r.bookId)) \(stars)\n\n\(r.text)\n\n---\n\n"
        }
        return md
    }

    var body: some View {
        List {
            if db.reviews.isEmpty {
                ContentUnavailableView("작성한 독후감이 없습니다", systemImage: "square.and.pencil")
            }
            ForEach(db.reviews) { rev in
                NavigationLink {
                    BookReviewEditor(bookId: rev.bookId, bookTitle: title(for: rev.bookId))
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(title(for: rev.bookId)).font(.headline)
                            Spacer()
                            if rev.rating > 0 {
                                Text(String(repeating: "★", count: rev.rating)).foregroundStyle(.orange).font(.caption)
                            }
                        }
                        Text(rev.text).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
        }
        .navigationTitle("독후감")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: exportAllMarkdown()) {
                    Image(systemName: "square.and.arrow.up")
                }
                .disabled(db.reviews.isEmpty)
            }
        }
    }
}

struct BookReviewEditor: View {
    let bookId: String
    let bookTitle: String
    @Environment(\.dismiss) private var dismiss

    @State private var rating = 0
    @State private var text = ""
    @State private var showHighlights = false

    var body: some View {
        Form {
            Section("별점") {
                HStack(spacing: 12) {
                    ForEach(1...5, id: \.self) { star in
                        Image(systemName: star <= rating ? "star.fill" : "star")
                            .font(.title2)
                            .foregroundStyle(star <= rating ? Color.orange : Color.secondary)
                            .onTapGesture { rating = (rating == star ? 0 : star) }
                    }
                }
            }

            Section("독후감") {
                TextEditor(text: $text)
                    .frame(minHeight: 200)
                Button("하이라이트 인용 넣기") { showHighlights = true }
            }

            Section {
                ShareLink(item: "# \(bookTitle)\n\n\(text)") {
                    Label("마크다운으로 내보내기", systemImage: "square.and.arrow.up")
                }
            }
        }
        .navigationTitle(bookTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("저장") {
                    let now = Int64(Date().timeIntervalSince1970 * 1000)
                    let old = AppDatabase.shared.reviews.first(where: { $0.bookId == bookId })
                    AppDatabase.shared.upsertReview(ReviewEntity(
                        bookId: bookId, text: text, rating: rating,
                        createdAt: old?.createdAt ?? now, updatedAt: now
                    ))
                    dismiss()
                }
            }
        }
        .onAppear {
            if let existing = AppDatabase.shared.reviews.first(where: { $0.bookId == bookId }) {
                rating = existing.rating
                text = existing.text
            }
        }
        .sheet(isPresented: $showHighlights) {
            NavigationStack {
                List(AppDatabase.shared.highlights(for: bookId)) { h in
                    Button {
                        if !text.isEmpty { text += "\n\n" }
                        text += "> \(h.text)\n"
                        showHighlights = false
                    } label: {
                        Text(h.text).lineLimit(3)
                    }
                }
                .navigationTitle("하이라이트 선택")
                .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("닫기") { showHighlights = false } } }
            }
        }
    }
}

// MARK: - Reading Stats

struct StatsView: View {
    private let db = AppDatabase.shared

    private var todayStr: String {
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"
        return df.string(from: Date())
    }

    private var todaySec: Int64 {
        db.readingTimes.filter { $0.day == todayStr }.reduce(0) { $0 + $1.seconds }
    }

    private var totalSec: Int64 {
        db.readingTimes.reduce(0) { $0 + $1.seconds }
    }

    private var streakDays: Int {
        let days = Set(db.readingTimes.filter { $0.seconds > 0 }.map(\.day))
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"
        var count = 0
        var date = Date()
        while days.contains(df.string(from: date)) {
            count += 1
            date = Calendar.current.date(byAdding: .day, value: -1, to: date) ?? date
        }
        return count
    }

    private var perBookTotals: [(title: String, seconds: Int64)] {
        var map: [String: Int64] = [:]
        for rt in db.readingTimes { map[rt.bookId, default: 0] += rt.seconds }
        return map.sorted { $0.value > $1.value }.map { bid, sec in
            let title = db.books.first(where: { $0.id == bid })?.title
                ?? db.removedBooks.first(where: { $0.id == bid })?.title
                ?? "책"
            return (title, sec)
        }
    }

    var body: some View {
        List {
            Section("요약") {
                HStack {
                    statCard("오늘", value: formatDuration(todaySec))
                    Spacer()
                    statCard("연속 일수", value: "\(streakDays)일")
                    Spacer()
                    statCard("누적", value: formatDuration(totalSec))
                }
                .padding(.vertical, 6)
            }

            Section("최근 28일") {
                let cells = recent28DayCells()
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 7), spacing: 6) {
                    ForEach(cells, id: \.day) { cell in
                        let alpha: Double = cell.seconds == 0 ? 0.1 : min(1.0, 0.25 + Double(cell.seconds) / 3600.0)
                        RoundedRectangle(cornerRadius: 4)
                            .fill(cell.seconds == 0 ? Color.secondary.opacity(0.15) : Color.accentColor.opacity(alpha))
                            .frame(height: 26)
                            .overlay(Text("\(cell.dayNum)").font(.caption2))
                    }
                }
                .padding(.vertical, 4)
            }

            Section("책별 읽은 시간") {
                ForEach(Array(perBookTotals.enumerated()), id: \.offset) { _, row in
                    HStack {
                        Text(row.title).lineLimit(1)
                        Spacer()
                        Text(formatDuration(row.seconds)).foregroundStyle(.secondary).font(.subheadline.monospacedDigit())
                    }
                }
            }
        }
        .navigationTitle("독서 통계")
    }

    private func statCard(_ label: String, value: String) -> some View {
        VStack(spacing: 4) {
            Text(value).font(.title3.bold())
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func formatDuration(_ sec: Int64) -> String {
        let mins = sec / 60
        let h = mins / 60
        let m = mins % 60
        return h > 0 ? "\(h)시간 \(m)분" : "\(m)분"
    }

    private func recent28DayCells() -> [(day: String, dayNum: Int, seconds: Int64)] {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        let dayTotals = Dictionary(grouping: db.readingTimes, by: \.day).mapValues { $0.reduce(0) { $0 + $1.seconds } }
        return (0..<28).reversed().map { offset in
            let d = Calendar.current.date(byAdding: .day, value: -offset, to: Date()) ?? Date()
            let key = df.string(from: d)
            let dayNum = Calendar.current.component(.day, from: d)
            return (key, dayNum, dayTotals[key] ?? 0)
        }
    }
}

// MARK: - Storage Manager & Downloads

struct StorageManagerView: View {
    private let db = AppDatabase.shared
    @State private var totalBytes: Int64 = 0

    var body: some View {
        List {
            Section {
                HStack {
                    Text("전체 책 저장 공간")
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))
                        .foregroundStyle(.secondary)
                }
                Button("임시 보관(바로 읽기) 파일 비우기") {
                    for b in db.books where !b.pinned && !b.isAudiobook {
                        BookStore.shared.deleteFilesOnly(bookId: b.id)
                    }
                    refresh()
                }
            }
            Section("책별 파일 용량") {
                ForEach(db.books.sorted { $0.fileBytes > $1.fileBytes }) { b in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(b.title).lineLimit(1)
                            Text(b.pinned ? "보관 중" : "임시").font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: b.fileBytes, countStyle: .file))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .swipeActions {
                        Button("파일만 지우기", role: .destructive) {
                            if b.isAudiobook {
                                AudioDownloadManager.shared.deleteDownloadedAudio(rowId: b.id)
                            } else {
                                BookStore.shared.deleteFilesOnly(bookId: b.id)
                            }
                            refresh()
                        }
                    }
                }
            }
        }
        .navigationTitle("보관함 관리")
        .onAppear { refresh() }
    }

    private func refresh() {
        totalBytes = BookStore.shared.totalBooksStorageBytes() + BookStore.shared.directorySize(AudioDownloadManager.shared.rootDir)
    }
}

struct DownloadsHubView: View {
    private let dm = DownloadManager.shared
    private let adm = AudioDownloadManager.shared

    var body: some View {
        List {
            Section("책 받기 (\(dm.jobs.count))") {
                if dm.jobs.isEmpty { Text("진행 중인 받기가 없습니다").foregroundStyle(.secondary) }
                ForEach(dm.jobs) { job in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(job.title).font(.subheadline.bold())
                        if let err = job.error {
                            Text(err).font(.caption).foregroundStyle(.red)
                        } else {
                            ProgressView(value: job.progress)
                            Text(job.status).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section("오디오북 받기 (\(adm.jobs.count))") {
                if adm.jobs.isEmpty { Text("진행 중인 오디오북 받기가 없습니다").foregroundStyle(.secondary) }
                ForEach(adm.jobs) { job in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(job.bookTitle) · \(job.trackTitle)").font(.subheadline)
                        if let err = job.error {
                            Text(err).font(.caption).foregroundStyle(.red)
                        } else {
                            Text(job.done ? "완료" : "받는 중...").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("받기 관리")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("완료 지우기") { dm.removeFinishedJobs() }
            }
        }
    }
}

// MARK: - Book Info Sheet

struct BookInfoSheet: View {
    let book: BookEntity
    let onOpen: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        BookCoverView(book: book)
                            .frame(width: 72, height: 104)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        VStack(alignment: .leading, spacing: 6) {
                            Text(book.title).font(.headline)
                            if let author = book.author { Text(author).font(.subheadline).foregroundStyle(.secondary) }
                            Text("\(book.format.uppercased()) · \(ByteCountFormatter.string(fromByteCount: book.fileBytes, countStyle: .file))")
                                .font(.caption).foregroundStyle(.secondary)
                            Button("열기") {
                                dismiss()
                                onOpen()
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                }

                if book.format == BookFormat.epub {
                    let meta = EpubParser.extraMeta(root: BookStore.shared.contentDir(for: book.id))
                    if !meta.isEmpty {
                        Section("책 상세") {
                            ForEach(meta.sorted(by: { $0.key < $1.key }), id: \.key) { k, v in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(k).font(.caption).foregroundStyle(.secondary)
                                    Text(v).font(.subheadline)
                                }
                            }
                        }
                    }
                }

                Section("기록") {
                    NavigationLink("독후감 쓰기 / 보기") {
                        BookReviewEditor(bookId: book.id, bookTitle: book.title)
                    }
                }
            }
            .navigationTitle("책 정보")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("닫기") { dismiss() } } }
        }
    }
}
