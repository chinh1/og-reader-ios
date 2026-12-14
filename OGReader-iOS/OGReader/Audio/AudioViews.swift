import SwiftUI
import UIKit

struct AudioMiniBar: View {
    let onTap: () -> Void
    private let mgr = AudioPlaybackManager.shared

    var body: some View {
        if let book = mgr.book {
            HStack(spacing: 12) {
                Button(action: onTap) {
                    HStack(spacing: 10) {
                        Image(systemName: "headphones")
                            .font(.title3)
                            .foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(book.title)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            let trackName = mgr.trackIndex < book.tracks.count ? book.tracks[mgr.trackIndex].title : ""
                            Text(trackName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                    }
                }
                .buttonStyle(.plain)

                Button {
                    mgr.togglePlayPause()
                } label: {
                    Image(systemName: mgr.playing ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .padding(6)
                }

                Button {
                    mgr.close()
                } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(6)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.regularMaterial)
            .overlay(alignment: .top) { Divider() }
        }
    }
}

struct AudioPlayerScreen: View {
    @Environment(\.dismiss) private var dismiss
    private let mgr = AudioPlaybackManager.shared

    @State private var showTracks = false
    @State private var showMarks = false
    @State private var showSleep = false
    @State private var newMarkNote = ""
    @State private var showAddMark = false
    @State private var draggingSec: Double?

    var body: some View {
        NavigationStack {
            VStack(spacing: 22) {
                Spacer()

                if let book = mgr.book {
                    coverView(book: book)

                    VStack(spacing: 6) {
                        Text(book.title)
                            .font(.title3.bold())
                            .multilineTextAlignment(.center)
                        if let author = book.author {
                            Text(author).font(.subheadline).foregroundStyle(.secondary)
                        }
                        if mgr.trackIndex < book.tracks.count {
                            Text(book.tracks[mgr.trackIndex].title)
                                .font(.footnote)
                                .foregroundStyle(Color.accentColor)
                                .padding(.top, 2)
                        }
                    }
                    .padding(.horizontal)

                    if let err = mgr.error {
                        Text(err).font(.caption).foregroundStyle(.red)
                    } else if let note = mgr.statusNote {
                        Text(note).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal)
                    }

                    // Scrubber
                    VStack(spacing: 6) {
                        let shownSec = draggingSec ?? mgr.positionSec
                        Slider(
                            value: Binding(
                                get: { min(max(0, shownSec), max(1, mgr.durationSec)) },
                                set: { draggingSec = $0 }
                            ),
                            in: 0...max(1, mgr.durationSec),
                            onEditingChanged: { editing in
                                if !editing, let sec = draggingSec {
                                    draggingSec = nil
                                    mgr.seek(toSeconds: sec)
                                }
                            }
                        )
                        HStack {
                            Text(formatTime(shownSec))
                            Spacer()
                            Text(formatTime(mgr.durationSec))
                        }
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 24)

                    // Main Controls
                    HStack(spacing: 28) {
                        Button { mgr.prevTrack() } label: {
                            Image(systemName: "backward.end.fill").font(.title2)
                        }
                        Button { mgr.seekBy(deltaSec: -15) } label: {
                            Image(systemName: "gobackward.15").font(.title)
                        }
                        Button { mgr.togglePlayPause() } label: {
                            Image(systemName: mgr.playing ? "pause.circle.fill" : "play.circle.fill")
                                .font(.system(size: 64))
                        }
                        Button { mgr.seekBy(deltaSec: 30) } label: {
                            Image(systemName: "goforward.30").font(.title)
                        }
                        Button { mgr.nextTrack() } label: {
                            Image(systemName: "forward.end.fill").font(.title2)
                        }
                    }
                    .foregroundStyle(.primary)

                    // Secondary Row
                    HStack(spacing: 26) {
                        Menu {
                            ForEach([0.8, 1.0, 1.15, 1.25, 1.5, 1.75, 2.0], id: \.self) { r in
                                Button(String(format: "%.2fx", r)) { mgr.rate = Float(r) }
                            }
                        } label: {
                            Label(String(format: "%.2fx", mgr.rate), systemImage: "speedometer")
                                .font(.caption)
                        }

                        Button { showSleep = true } label: {
                            Label(mgr.sleepAt != nil || mgr.sleepAtTrackEnd ? "타이머 켜짐" : "수면 타이머", systemImage: "moon")
                                .font(.caption)
                        }

                        Button { showAddMark = true } label: {
                            Label("책갈피", systemImage: "bookmark")
                                .font(.caption)
                        }

                        Button { showMarks = true } label: {
                            Label("목록", systemImage: "bookmark.square")
                                .font(.caption)
                        }

                        Button { showTracks = true } label: {
                            Label("트랙(\(book.tracks.count))", systemImage: "list.bullet")
                                .font(.caption)
                        }
                    }
                    .padding(.top, 8)
                }

                Spacer()
            }
            .navigationTitle("오디오북")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "chevron.down") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("끝내기") {
                        mgr.close()
                        dismiss()
                    }
                }
            }
            .confirmationDialog("수면 타이머", isPresented: $showSleep) {
                Button("끄기") { mgr.setSleepTimer(minutes: 0) }
                Button("이 트랙 끝나면 멈춤") { mgr.setSleepAtTrackEnd() }
                ForEach([15, 30, 45, 60], id: \.self) { m in
                    Button("\(m)분 뒤") { mgr.setSleepTimer(minutes: m) }
                }
            }
            .alert("오디오북 책갈피", isPresented: $showAddMark) {
                TextField("메모 (선택)", text: $newMarkNote)
                Button("저장") {
                    if let book = mgr.book {
                        let tTitle = mgr.trackIndex < book.tracks.count ? book.tracks[mgr.trackIndex].title : ""
                        let mark = AudioMarkEntity(
                            id: UUID().uuidString,
                            bookId: book.rowId,
                            track: mgr.trackIndex,
                            startSec: mgr.positionSec,
                            lengthSec: 0,
                            trackTitle: tTitle,
                            note: newMarkNote.isEmpty ? nil : newMarkNote,
                            text: nil,
                            createdAt: Int64(Date().timeIntervalSince1970 * 1000)
                        )
                        AppDatabase.shared.upsertAudioMark(mark)
                        newMarkNote = ""
                    }
                }
                Button("취소", role: .cancel) { newMarkNote = "" }
            }
            .sheet(isPresented: $showTracks) {
                NavigationStack {
                    List {
                        if let book = mgr.book {
                            ForEach(Array(book.tracks.enumerated()), id: \.offset) { idx, t in
                                Button {
                                    mgr.selectTrack(idx)
                                    showTracks = false
                                } label: {
                                    HStack {
                                        Text("\(idx + 1). \(t.title)")
                                        Spacer()
                                        if idx == mgr.trackIndex {
                                            Image(systemName: "speaker.wave.2.fill").foregroundStyle(Color.accentColor)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .navigationTitle("트랙 목록")
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("닫기") { showTracks = false } } }
                }
            }
            .sheet(isPresented: $showMarks) {
                NavigationStack {
                    List {
                        if let book = mgr.book {
                            let marks = AppDatabase.shared.audioMarks.filter { $0.bookId == book.rowId }
                            ForEach(marks) { m in
                                Button {
                                    mgr.selectTrack(m.track)
                                    mgr.seek(toSeconds: m.startSec)
                                    showMarks = false
                                } label: {
                                    VStack(alignment: .leading) {
                                        Text("\(m.trackTitle) · \(formatTime(m.startSec))")
                                        if let note = m.note, !note.isEmpty {
                                            Text(note).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                            .onDelete { idx in
                                for i in idx { AppDatabase.shared.deleteAudioMark(id: marks[i].id) }
                            }
                        }
                    }
                    .navigationTitle("들은 자리 책갈피")
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("닫기") { showMarks = false } } }
                }
            }
        }
    }

    @ViewBuilder
    private func coverView(book: AudioBook) -> some View {
        let fileURL = BookStore.shared.coverURL(for: book.rowId)
        if let img = UIImage(contentsOfFile: fileURL.path) {
            Image(uiImage: img)
                .resizable()
                .scaledToFill()
                .frame(width: 220, height: 220)
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .shadow(radius: 10)
        } else {
            RoundedRectangle(cornerRadius: 18)
                .fill(Color.accentColor.opacity(0.15))
                .frame(width: 220, height: 220)
                .overlay(Image(systemName: "headphones").font(.system(size: 64)).foregroundStyle(Color.accentColor))
        }
    }

    private func formatTime(_ sec: Double) -> String {
        let s = max(0, Int(sec))
        let h = s / 3600
        let m = (s % 3600) / 60
        let r = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, r) : String(format: "%02d:%02d", m, r)
    }
}

struct AudiobookCatalogScreen: View {
    let server: Server
    var embedded: Bool = false
    @State private var items: [AudioItem] = []
    @State private var libraries: [AudioLibrary] = []
    @State private var selectedLib = "all"
    @State private var query = ""
    @State private var sort: AudioSort = .name
    @State private var sortDesc = false
    @State private var page = 1
    @State private var hasMore = false
    @State private var loading = false
    @State private var error: String?
    @State private var detailBook: (book: AudioBook, summary: String?)?

    var body: some View {
        let web = BookOasisWeb.of(server: server)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !libraries.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            audioChip(title: "전체", id: "all")
                            ForEach(libraries) { lib in
                                audioChip(title: lib.name, id: lib.id)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }

                if let error {
                    Text(error)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 16)
                }

                if items.isEmpty && !loading && error == nil {
                    Text(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                         ? "등록된 오디오북이 없습니다."
                         : "\"\(query)\" 검색 결과가 없습니다.")
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 24)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 105), spacing: 12, alignment: .top)], spacing: 16) {
                        ForEach(items, id: \.key) { item in
                            Button {
                                Task { await openDetail(item) }
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    ZStack(alignment: .bottom) {
                                        BookOasisCoverImage(web: web, path: item.cover, title: item.title)
                                        if let p = item.progress, p > 0 {
                                            GeometryReader { g in
                                                ZStack(alignment: .leading) {
                                                    Rectangle().fill(Color.black.opacity(0.35))
                                                    Rectangle()
                                                        .fill(Color(red: 0.94, green: 0.68, blue: 0.22))
                                                        .frame(width: g.size.width * CGFloat(min(1, p / 100.0)))
                                                }
                                            }
                                            .frame(height: 3)
                                        }
                                    }
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay(alignment: .topLeading) {
                                        Image(systemName: "headphones")
                                            .font(.system(size: 9, weight: .bold))
                                            .padding(5)
                                            .background(.ultraThinMaterial, in: Circle())
                                            .padding(5)
                                    }

                                    Text(item.title)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)

                                    if let a = item.author, !a.isEmpty {
                                        Text(a)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .onAppear {
                                if item.key == items.last?.key && hasMore && !loading {
                                    Task { await load(reset: false) }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            .padding(.vertical, 10)
        }
        .navigationTitle(embedded ? server.name : server.name)
        .searchable(text: $query, prompt: "제목 · 작가:이름 · 주제:키워드")
        .onSubmit(of: .search) { Task { await load(reset: true) } }
        .onChange(of: selectedLib) { _, _ in Task { await load(reset: true) } }
        .toolbar {
            if !embedded {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("정렬", selection: $sort) {
                            ForEach(AudioSort.allCases) { s in Text(s.rawValue).tag(s) }
                        }
                        Toggle("내림차순", isOn: $sortDesc)
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                    }
                }
            }
        }
        .onChange(of: sort) { _, _ in Task { await load(reset: true) } }
        .onChange(of: sortDesc) { _, _ in Task { await load(reset: true) } }
        .onChange(of: query) { _, newVal in
            if newVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Task { await load(reset: true) }
            }
        }
        .overlay { if loading { ProgressView() } }
        .task {
            let web = BookOasisWeb.of(server: server)
            libraries = (try? await web.libraries()) ?? []
            await load(reset: true)
        }
        .sheet(isPresented: Binding(
            get: { detailBook != nil },
            set: { if !$0 { detailBook = nil } }
        )) {
            if let d = detailBook {
                AudiobookDetailSheet(book: d.book, summary: d.summary, web: BookOasisWeb.of(server: server))
            }
        }
    }

    private func audioChip(title: String, id: String) -> some View {
        let selected = (selectedLib == id)
        return Button {
            selectedLib = id
        } label: {
            Text(title)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(selected ? Color(red: 0.12, green: 0.31, blue: 0.24) : Color.secondary.opacity(0.12))
                .foregroundStyle(selected ? .white : .primary)
                .clipShape(Capsule())
        }
    }

    private func load(reset: Bool) async {
        if reset { page = 1 }
        loading = true; error = nil
        defer { loading = false }
        do {
            let res = try await BookOasisWeb.of(server: server).list(
                libraryId: selectedLib,
                search: query.isEmpty ? nil : query,
                sort: sort,
                desc: sortDesc,
                page: page
            )
            if reset { items = res.items } else { items.append(contentsOf: res.items) }
            hasMore = res.hasMore
            page += 1
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func openDetail(_ item: AudioItem) async {
        do {
            let res = try await BookOasisWeb.of(server: server).detail(aid: item.id, title: item.title, libraryId: item.libraryId)
            detailBook = (res.book, res.summary)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct AudiobookDetailSheet: View {
    let book: AudioBook
    let summary: String?
    let web: BookOasisWeb
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(book.title).font(.title3.bold())
                        if let author = book.author { Text(author).foregroundStyle(.secondary) }
                        Text("트랙 \(book.tracks.count)개").font(.caption).foregroundStyle(.secondary)
                    }
                    if let summary {
                        Text(summary).font(.subheadline)
                    }
                }
                Section {
                    Button {
                        AudioPlaybackManager.shared.open(book: book, web: web)
                        dismiss()
                    } label: {
                        Label("바로 듣기 (스트리밍)", systemImage: "play.fill")
                    }
                    Button {
                        AudioDownloadManager.shared.downloadBook(book, web: web)
                    } label: {
                        Label(AudioDownloadManager.shared.isBookKept(rowId: book.rowId) ? "폰에 보관됨" : "폰에 모두 받기 (암호화)", systemImage: "arrow.down.circle")
                    }
                }
                Section("트랙") {
                    ForEach(Array(book.tracks.enumerated()), id: \.offset) { idx, t in
                        Button("\(idx + 1). \(t.title)") {
                            AudioPlaybackManager.shared.open(book: book, web: web, startTrack: idx, startSec: 0)
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle("오디오북 정보")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("닫기") { dismiss() } } }
        }
    }
}
