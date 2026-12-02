import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct LibraryView: View {
    @Binding var openingBook: BookEntity?
    @Binding var showAudioPlayer: Bool

    private let db = AppDatabase.shared
    private let settings = AppSettings.shared

    @State private var selectedTab: ShelfTab = .all
    @State private var sort: ShelfSort = .lastRead
    @State private var sortDesc = true
    @State private var tileView = true
    @State private var groupByCollection = false
    @State private var selectedCollectionId: String?
    @State private var searchText = ""

    @State private var selecting = false
    @State private var selectedIds: Set<String> = []

    @State private var showFileImporter = false
    @State private var showAudioFolderImporter = false
    @State private var showCreateCollection = false
    @State private var newCollectionName = ""
    @State private var activeBookInfo: BookEntity?
    @State private var navPath = NavigationPath()
    @State private var errorMsg: String?

    enum Dest: Hashable {
        case servers, highlights, reviews, stats, storage, downloads, settings
    }

    private var filteredBooks: [BookEntity] {
        var list = db.books.filter { b in
            switch selectedTab {
            case .all: return true
            case .book: return b.isTextBook
            case .comic: return b.isComic
            case .pdf: return b.isPdf
            case .audio: return b.isAudiobook
            }
        }
        if let cid = selectedCollectionId {
            let ids = db.bookIds(in: cid)
            list = list.filter { ids.contains($0.id) }
        }
        if !searchText.trimmingCharacters(in: .whitespaces).isEmpty {
            list = list.filter { b in
                ShelfSearch.matches(b.title, query: searchText) || ShelfSearch.matches(b.author, query: searchText)
            }
        }
        list.sort { a, b in
            let asc: Bool
            switch sort {
            case .lastRead:
                asc = (a.lastReadAt ?? a.addedAt) < (b.lastReadAt ?? b.addedAt)
            case .added:
                asc = a.addedAt < b.addedAt
            case .title:
                asc = ShelfSearch.naturalCompare(a.title, b.title) == .orderedAscending
            case .author:
                asc = ShelfSearch.naturalCompare(a.author ?? "", b.author ?? "") == .orderedAscending
            case .progress:
                asc = a.progress < b.progress
            case .kind:
                asc = a.format < b.format
            }
            return sortDesc ? !asc : asc
        }
        return list
    }

    var body: some View {
        NavigationStack(path: $navPath) {
            VStack(spacing: 0) {
                tabBar
                filterBar

                if filteredBooks.isEmpty {
                    ContentUnavailableView {
                        Label("책이 없습니다", systemImage: "books.vertical")
                    } description: {
                        Text("상단 + 버튼이나 메뉴에서 서버·파일을 가져와 보세요.")
                    } actions: {
                        Button("서버에서 찾기") { navPath.append(Dest.servers) }
                            .buttonStyle(.borderedProminent)
                        Button("파일 가져오기") { showFileImporter = true }
                            .buttonStyle(.bordered)
                    }
                } else if tileView {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 14)], spacing: 16) {
                            ForEach(filteredBooks) { book in
                                BookTileView(
                                    book: book,
                                    isSelected: selectedIds.contains(book.id),
                                    selecting: selecting,
                                    aheadPct: KoSyncService.shared.aheadByBookId[book.id]
                                )
                                .onTapGesture { handleBookTap(book) }
                                .onLongPressGesture {
                                    selecting = true
                                    toggleSelection(book.id)
                                }
                                .contextMenu { bookContextMenu(book) }
                            }
                        }
                        .padding()
                    }
                } else {
                    List {
                        ForEach(filteredBooks) { book in
                            BookRowView(
                                book: book,
                                isSelected: selectedIds.contains(book.id),
                                selecting: selecting,
                                aheadPct: KoSyncService.shared.aheadByBookId[book.id]
                            )
                            .contentShape(Rectangle())
                            .onTapGesture { handleBookTap(book) }
                            .contextMenu { bookContextMenu(book) }
                        }
                    }
                    .listStyle(.plain)
                }

                if selecting {
                    batchActionBar
                }
            }
            .navigationTitle("OG Reader")
            .searchable(text: $searchText, prompt: "제목 · 저자 · 초성(ㅇㅍㅅ)")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button { navPath.append(Dest.servers) } label: { Label("서버에서 책 찾기", systemImage: "server.rack") }
                        Button { showFileImporter = true } label: { Label("파일 가져오기 (EPUB·CBZ·PDF·TXT)", systemImage: "doc.badge.plus") }
                        Button { showAudioFolderImporter = true } label: { Label("오디오북 파일 가져오기", systemImage: "headphones") }
                        Divider()
                        Button { navPath.append(Dest.highlights) } label: { Label("하이라이트 모음", systemImage: "highlighter") }
                        Button { navPath.append(Dest.reviews) } label: { Label("독후감", systemImage: "square.and.pencil") }
                        Button { navPath.append(Dest.stats) } label: { Label("독서 통계", systemImage: "chart.bar") }
                        Divider()
                        Button { navPath.append(Dest.storage) } label: { Label("보관함 관리", systemImage: "internaldrive") }
                        Button { navPath.append(Dest.downloads) } label: { Label("받기 관리", systemImage: "arrow.down.circle") }
                        Button { navPath.append(Dest.settings) } label: { Label("설정", systemImage: "gearshape") }
                    } label: {
                        Image(systemName: "line.3.horizontal")
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if selecting {
                        Button("완료") {
                            selecting = false
                            selectedIds.removeAll()
                        }
                    } else {
                        Button {
                            navPath.append(Dest.servers)
                        } label: {
                            Image(systemName: "plus")
                        }
                        Menu {
                            Picker("정렬", selection: $sort) {
                                ForEach(ShelfSort.allCases) { s in Text(s.rawValue).tag(s) }
                            }
                            Toggle("내림차순", isOn: $sortDesc)
                            Divider()
                            Button(tileView ? "목록으로 보기" : "타일로 보기") { tileView.toggle() }
                            Button("여러 권 고르기") { selecting = true }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
            }
            .navigationDestination(for: Dest.self) { dest in
                switch dest {
                case .servers: ServerListView()
                case .highlights: HighlightsHubView()
                case .reviews: ReviewsHubView()
                case .stats: StatsView()
                case .storage: StorageManagerView()
                case .downloads: DownloadsHubView()
                case .settings: SettingsView()
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.epub, .pdf, .plainText, .zip, UTType(filenameExtension: "cbz") ?? .zip],
                allowsMultipleSelection: true
            ) { res in
                handleFileImport(res)
            }
            .fileImporter(
                isPresented: $showAudioFolderImporter,
                allowedContentTypes: [.audio, .mp3, .mpeg4Audio],
                allowsMultipleSelection: true
            ) { res in
                handleAudioImport(res)
            }
            .alert("새 컬렉션", isPresented: $showCreateCollection) {
                TextField("이름 (예: 출퇴근용)", text: $newCollectionName)
                Button("만들기") {
                    let name = newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !name.isEmpty { _ = db.createCollection(name: name) }
                    newCollectionName = ""
                }
                Button("취소", role: .cancel) { newCollectionName = "" }
            }
            .sheet(item: $activeBookInfo) { book in
                BookInfoSheet(book: book) {
                    openBook(book)
                }
            }
            .alert("오류", isPresented: Binding(get: { errorMsg != nil }, set: { if !$0 { errorMsg = nil } })) {
                Button("확인", role: .cancel) {}
            } message: {
                Text(errorMsg ?? "")
            }
            .task {
                await KoSyncService.shared.refreshLibrary(books: db.books)
            }
        }
    }

    private var tabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ShelfTab.allCases) { tab in
                    Button {
                        selectedTab = tab
                    } label: {
                        Text(tab.rawValue)
                            .font(.subheadline.weight(selectedTab == tab ? .semibold : .regular))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(selectedTab == tab ? Color.accentColor : Color.secondary.opacity(0.12), in: Capsule())
                            .foregroundStyle(selectedTab == tab ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Menu {
                    Button("전체 책") { selectedCollectionId = nil }
                    ForEach(db.collections) { c in
                        Button(c.name) { selectedCollectionId = c.id }
                    }
                    Divider()
                    Button("새 컬렉션 만들기...") { showCreateCollection = true }
                } label: {
                    let label = db.collections.first(where: { $0.id == selectedCollectionId })?.name ?? "컬렉션"
                    Label(label, systemImage: "books.vertical")
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(selectedCollectionId != nil ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.1), in: Capsule())
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 6)
        }
    }

    private var batchActionBar: some View {
        HStack(spacing: 16) {
            Button("컬렉션") {
                if let firstCol = db.collections.first {
                    for id in selectedIds { db.linkBook(id, to: firstCol.id) }
                } else {
                    showCreateCollection = true
                }
            }
            Button("다 읽음") {
                let now = Int64(Date().timeIntervalSince1970 * 1000)
                for id in selectedIds { db.setFinished(bookId: id, finishedAt: now) }
                selecting = false; selectedIds.removeAll()
            }
            Button("파일 정리") {
                for id in selectedIds { BookStore.shared.deleteFilesOnly(bookId: id) }
                selecting = false; selectedIds.removeAll()
            }
            Button("삭제", role: .destructive) {
                for id in selectedIds { BookStore.shared.removeFromLibrary(bookId: id, keepAnnotations: true) }
                selecting = false; selectedIds.removeAll()
            }
        }
        .font(.subheadline.weight(.medium))
        .padding()
        .frame(maxWidth: .infinity)
        .background(.regularMaterial)
    }

    @ViewBuilder
    private func bookContextMenu(_ book: BookEntity) -> some View {
        Button { activeBookInfo = book } label: { Label("책 정보 · 독후감", systemImage: "info.circle") }
        Button {
            db.setPinned(bookId: book.id, pinned: !book.pinned)
        } label: {
            Label(book.pinned ? "임시 보관으로 전환" : "서재에 계속 보관", systemImage: book.pinned ? "pin.slash" : "pin")
        }
        Button {
            let next: Int64? = book.isFinished ? nil : Int64(Date().timeIntervalSince1970 * 1000)
            db.setFinished(bookId: book.id, finishedAt: next)
        } label: {
            Label(book.isFinished ? "다 읽음 해제" : "다 읽음 표시", systemImage: "checkmark.circle")
        }
        Menu("컬렉션에 넣기") {
            ForEach(db.collections) { col in
                let inCol = db.bookIds(in: col.id).contains(book.id)
                Button(inCol ? "✓ \(col.name)" : col.name) {
                    if inCol { db.unlinkBook(book.id, from: col.id) } else { db.linkBook(book.id, to: col.id) }
                }
            }
            Button("새 컬렉션...") { showCreateCollection = true }
        }
        Divider()
        Button(role: .destructive) {
            BookStore.shared.removeFromLibrary(bookId: book.id, keepAnnotations: true)
        } label: {
            Label("서재에서 지우기", systemImage: "trash")
        }
    }

    private func toggleSelection(_ id: String) {
        if selectedIds.contains(id) { selectedIds.remove(id) } else { selectedIds.insert(id) }
    }

    private func handleBookTap(_ book: BookEntity) {
        if selecting {
            toggleSelection(book.id)
            return
        }
        openBook(book)
    }

    private func openBook(_ book: BookEntity) {
        if book.isAudiobook {
            if let own = OwnAudioImporter.loadOwnBook(rowId: book.id), own.own {
                AudioPlaybackManager.shared.open(book: own, startTrack: book.spineIndex, startSec: Double(book.chapterFraction))
                showAudioPlayer = true
                return
            }
            if let opdsId = book.opdsId, opdsId.hasPrefix("audiobook:") {
                let parts = opdsId.dropFirst("audiobook:".count).split(separator: ":")
                if let aidStr = parts.last, let aid = Int(aidStr) {
                    let sid = parts.dropLast().joined(separator: ":")
                    if let srv = ServerSettings.shared.get(sid) {
                        Task {
                            let web = BookOasisWeb.of(server: srv)
                            if let d = try? await web.detail(aid: aid, title: book.title, libraryId: nil) {
                                await MainActor.run {
                                    AudioPlaybackManager.shared.open(book: d.book, web: web)
                                    showAudioPlayer = true
                                }
                            } else if let local = OwnAudioImporter.loadOwnBook(rowId: book.id) {
                                await MainActor.run {
                                    AudioPlaybackManager.shared.open(book: local)
                                    showAudioPlayer = true
                                }
                            }
                        }
                    }
                }
            }
            return
        }

        if !BookStore.shared.hasBookFiles(book.id), let src = book.sourceUrl {
            DownloadManager.shared.enqueueBook(
                url: src, title: book.title, author: book.author, opdsId: book.opdsId,
                pinned: book.pinned, openWhenDone: true
            )
            return
        }
        openingBook = book
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else { return }
        for u in urls {
            do {
                _ = try BookStore.shared.importBook(from: u, pinned: true)
            } catch {
                errorMsg = error.localizedDescription
            }
        }
    }

    private func handleAudioImport(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, !urls.isEmpty else { return }
        let title = urls.first?.deletingLastPathComponent().lastPathComponent ?? "내 오디오북"
        _ = OwnAudioImporter.importFolder(urls: urls, title: title)
    }
}

private struct BookTileView: View {
    let book: BookEntity
    let isSelected: Bool
    let selecting: Bool
    let aheadPct: Float?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomTrailing) {
                BookCoverView(book: book)
                    .aspectRatio(2 / 3, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(isSelected ? Color.accentColor : Color.gray.opacity(0.2), lineWidth: isSelected ? 3 : 0.5))

                if selecting {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? Color.accentColor : Color.white)
                        .padding(6)
                } else {
                    Image(systemName: book.pinned && (BookStore.shared.hasBookFiles(book.id) || AudioDownloadManager.shared.isBookKept(rowId: book.id)) ? "arrow.down.circle.fill" : "cloud")
                        .font(.caption)
                        .foregroundStyle(book.pinned ? Color.green : Color.secondary)
                        .padding(5)
                        .background(.ultraThinMaterial, in: Circle())
                        .padding(5)
                }
            }

            if book.progress > 0 {
                ProgressView(value: Double(book.progress))
                    .tint(book.isFinished ? .green : .accentColor)
            }

            Text(book.title)
                .font(.caption.weight(.medium))
                .lineLimit(2)

            if let aheadPct {
                Text("다른 기기 \(Int(aheadPct * 100))%")
                    .font(.caption2)
                    .foregroundStyle(Color.accentColor)
            } else if let author = book.author, !author.isEmpty {
                Text(author)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

private struct BookRowView: View {
    let book: BookEntity
    let isSelected: Bool
    let selecting: Bool
    let aheadPct: Float?

    var body: some View {
        HStack(spacing: 12) {
            if selecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }
            BookCoverView(book: book)
                .frame(width: 48, height: 68)
                .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 4) {
                Text(book.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                if let author = book.author { Text(author).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                HStack(spacing: 8) {
                    Text(book.format.uppercased()).font(.caption2).padding(.horizontal, 6).padding(.vertical, 2).background(Color.secondary.opacity(0.15), in: Capsule())
                    if book.progress > 0 {
                        Text("\(Int(book.progress * 100))%").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    if let aheadPct {
                        Text("다른 기기 \(Int(aheadPct * 100))%").font(.caption2).foregroundStyle(Color.accentColor)
                    }
                }
            }
            Spacer()
        }
    }
}

struct BookCoverView: View {
    let book: BookEntity

    var body: some View {
        let coverURL = BookStore.shared.coverURL(for: book.id)
        if let img = UIImage(contentsOfFile: coverURL.path) {
            Image(uiImage: img).resizable().scaledToFill()
        } else {
            ZStack {
                Color.accentColor.opacity(0.14)
                VStack(spacing: 6) {
                    Image(systemName: book.isAudiobook ? "headphones" : (book.isComic ? "photo.on.rectangle" : (book.isPdf ? "doc.richtext" : "book.closed")))
                        .font(.title2)
                        .foregroundStyle(Color.accentColor)
                    Text(book.title)
                        .font(.caption2)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .padding(.horizontal, 6)
                }
            }
        }
    }
}
