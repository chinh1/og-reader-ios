import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct LibraryView: View {
    @Binding var openingBook: BookEntity?
    @Binding var showAudioPlayer: Bool
    var readerNamespace: Namespace.ID? = nil
    var onGoServers: (() -> Void)? = nil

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

    @State private var showAddSheet = false
    @State private var showFileImporter = false
    @State private var showAudioFolderImporter = false
    @State private var showCreateCollection = false
    @State private var newCollectionName = ""
    @State private var activeBookInfo: BookEntity?
    @State private var navPath = NavigationPath()
    @State private var errorMsg: String?

    private var shelfBg: Color {
        if let t = settings.themeMode.readerTheme {
            return t.bgColor
        }
        return Color(uiColor: UIColor { tc in
            tc.userInterfaceStyle == .dark
                ? .systemBackground
                : UIColor(red: 0.980, green: 0.973, blue: 0.957, alpha: 1) // #FAF8F4
        })
    }

    private var chipBg: Color {
        if let t = settings.themeMode.readerTheme {
            return t.dark ? Color.white.opacity(0.12) : Color.black.opacity(0.06)
        }
        return Color(uiColor: UIColor { tc in
            tc.userInterfaceStyle == .dark
                ? UIColor.secondarySystemBackground
                : UIColor(red: 0.937, green: 0.925, blue: 0.894, alpha: 1) // #EFECE4
        })
    }

    private let brandGreen = Color(red: 0.12, green: 0.31, blue: 0.24)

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

    private var continueBook: BookEntity? {
        db.books
            .filter { ($0.lastReadAt ?? 0) > 0 }
            .max(by: { ($0.lastReadAt ?? 0) < ($1.lastReadAt ?? 0) })
    }

    var body: some View {
        NavigationStack(path: $navPath) {
            VStack(spacing: 0) {
                tabBar

                if filteredBooks.isEmpty {
                    ContentUnavailableView {
                        Label("책이 없습니다", systemImage: "books.vertical")
                    } description: {
                        Text("오른쪽 위 + 버튼을 눌러 책이나 서버를 추가해 보세요.")
                    } actions: {
                        Button("책 추가하기") { showAddSheet = true }
                            .buttonStyle(.borderedProminent)
                            .tint(brandGreen)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if tileView {
                    ScrollView {
                        if searchText.isEmpty && !selecting && selectedTab == .all, let cb = continueBook {
                            continueReadingCard(cb)
                                .padding(.horizontal, 16)
                                .padding(.top, 8)
                                .padding(.bottom, 4)
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 14, alignment: .top)], spacing: 18) {
                            ForEach(filteredBooks) { book in
                                BookTileView(
                                    book: book,
                                    isSelected: selectedIds.contains(book.id),
                                    selecting: selecting,
                                    aheadPct: KoSyncService.shared.aheadByBookId[book.id]
                                )
                                .modifier(ZoomSourceModifier(id: book.id, namespace: readerNamespace))
                                .onTapGesture { handleBookTap(book) }
                                .onLongPressGesture {
                                    selecting = true
                                    toggleSelection(book.id)
                                }
                                .contextMenu { bookContextMenu(book) }
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .padding(.bottom, AudioPlaybackManager.shared.book != nil ? 64 : 10)
                    }
                } else {
                    List {
                        if searchText.isEmpty && !selecting && selectedTab == .all, let cb = continueBook {
                            continueReadingCard(cb)
                                .listRowBackground(shelfBg)
                                .listRowSeparator(.hidden)
                                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                        }
                        ForEach(filteredBooks) { book in
                            BookRowView(
                                book: book,
                                isSelected: selectedIds.contains(book.id),
                                selecting: selecting,
                                aheadPct: KoSyncService.shared.aheadByBookId[book.id]
                            )
                            .modifier(ZoomSourceModifier(id: book.id, namespace: readerNamespace))
                            .listRowBackground(shelfBg)
                            .contentShape(Rectangle())
                            .onTapGesture { handleBookTap(book) }
                            .contextMenu { bookContextMenu(book) }
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }

                if selecting {
                    batchActionBar
                }
            }
            .background(shelfBg.ignoresSafeArea())
            .navigationTitle("서재")
            .searchable(text: $searchText, prompt: "제목 · 저자 · 초성(ㅇㅍㅅ)")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if selecting {
                        Button("완료") {
                            selecting = false
                            selectedIds.removeAll()
                        }
                    } else {
                        Button {
                            showAddSheet = true
                        } label: {
                            Image(systemName: "plus")
                                .fontWeight(.medium)
                        }
                        .accessibilityLabel("책 추가")
                        Menu {
                            Picker("정렬", selection: $sort) {
                                ForEach(ShelfSort.allCases) { s in Text(s.rawValue).tag(s) }
                            }
                            Toggle("내림차순", isOn: $sortDesc)
                            Divider()
                            Button(tileView ? "목록으로 보기" : "타일로 보기") { tileView.toggle() }
                            Button("여러 권 고르기") { selecting = true }
                            Divider()
                            Button { navPath.append(Dest.reviews) } label: { Label("독후감", systemImage: "square.and.pencil") }
                            Button { navPath.append(Dest.stats) } label: { Label("독서 통계", systemImage: "chart.bar") }
                            Button { navPath.append(Dest.storage) } label: { Label("보관함 관리", systemImage: "internaldrive") }
                            Button { navPath.append(Dest.downloads) } label: { Label("받기 관리", systemImage: "arrow.down.circle") }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .accessibilityLabel("더 보기")
                    }
                }
            }
            .sheet(isPresented: $showAddSheet) {
                addBookSheet
                    .presentationDetents([.height(310)])
                    .presentationDragIndicator(.visible)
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
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(selectedTab == tab ? brandGreen : chipBg, in: Capsule())
                            .foregroundStyle(selectedTab == tab ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                }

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
                        .font(.subheadline.weight(selectedCollectionId != nil ? .semibold : .regular))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(selectedCollectionId != nil ? brandGreen : chipBg, in: Capsule())
                        .foregroundStyle(selectedCollectionId != nil ? Color.white : Color.primary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private var addBookSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("책 추가")
                .font(.system(.title3, design: .serif).bold())
                .padding(.top, 8)

            addSheetRow(
                icon: "doc.badge.plus",
                title: "파일 가져오기",
                subtitle: "EPUB · CBZ · PDF · TXT"
            ) {
                showAddSheet = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { showFileImporter = true }
            }

            addSheetRow(
                icon: "headphones",
                title: "오디오북 가져오기",
                subtitle: "기기에서 음성 파일 선택"
            ) {
                showAddSheet = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { showAudioFolderImporter = true }
            }

            addSheetRow(
                icon: "server.rack",
                title: "서버에서 책 찾기",
                subtitle: "OPDS · 북오아시스 서버 탐색"
            ) {
                showAddSheet = false
                if let onGoServers {
                    onGoServers()
                } else {
                    navPath.append(Dest.servers)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shelfBg.ignoresSafeArea())
    }

    private func continueReadingCard(_ book: BookEntity) -> some View {
        let split = TitleDisplay.split(book.title, author: book.author, progress: book.progress, aheadPct: nil)
        let pct = Int((max(0, min(1, book.progress)) * 100).rounded())
        return Button {
            handleBookTap(book)
        } label: {
            HStack(spacing: 14) {
                BookCoverView(book: book, displayTitle: split.title)
                    .frame(width: 52, height: 78)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .shadow(color: .black.opacity(0.10), radius: 4, y: 2)

                VStack(alignment: .leading, spacing: 5) {
                    Text("이어 읽기")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(brandGreen)
                    Text(split.title)
                        .font(.system(size: 16, weight: .semibold, design: .serif))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    HStack(spacing: 8) {
                        ProgressView(value: Double(max(0, min(1, book.progress))))
                            .tint(brandGreen)
                        Text("\(pct)%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 4)

                Image(systemName: "play.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(brandGreen, in: Circle())
            }
            .padding(12)
            .background(chipBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(color: .black.opacity(0.05), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
    }

    private func addSheetRow(icon: String, title: String, subtitle: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                RoundedRectangle(cornerRadius: 10)
                    .fill(chipBg)
                    .frame(width: 42, height: 42)
                    .overlay(Image(systemName: icon).font(.body.weight(.medium)).foregroundStyle(brandGreen))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
        Button {
            selecting = true
            selectedIds.insert(book.id)
        } label: {
            Label("여러 권 선택 (체크 삭제)", systemImage: "checkmark.circle")
        }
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

        if book.sourceUrl?.hasPrefix("bookoasis-stream://") == true {
            openingBook = book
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

private enum TitleDisplay {
    static func split(_ raw: String, author: String?, progress: Float, aheadPct: Float?) -> (title: String, meta: String?) {
        var working = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var extras: [String] = []
        if let regex = try? NSRegularExpression(pattern: #"\[([^\]]+)\]"#) {
            let ns = working as NSString
            let matches = regex.matches(in: working, range: NSRange(location: 0, length: ns.length))
            for (idx, m) in matches.enumerated() {
                if m.numberOfRanges > 1 {
                    let inner = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
                    if idx > 0 && !inner.isEmpty { extras.append(inner) }
                }
            }
            let stripped = regex.stringByReplacingMatches(in: working, range: NSRange(location: 0, length: ns.length), withTemplate: " ")
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !stripped.isEmpty { working = stripped }
        }
        if let volRange = working.range(of: #"#\d+$"#, options: .regularExpression) {
            let vol = String(working[volRange])
            let base = working[..<volRange.lowerBound].trimmingCharacters(in: .whitespaces)
            if !base.isEmpty {
                working = base
                extras.append(vol)
            }
        }
        var metaParts: [String] = []
        if let a = author?.trimmingCharacters(in: .whitespaces), !a.isEmpty {
            metaParts.append(a)
        }
        for e in extras where !metaParts.contains(e) {
            metaParts.append(e)
        }
        if let aheadPct {
            metaParts.append("다른 기기 \(Int(aheadPct * 100))%")
        } else if progress > 0 {
            metaParts.append("\(Int(progress * 100))%")
        }
        return (working, metaParts.isEmpty ? nil : metaParts.joined(separator: " · "))
    }
}

private struct BookTileView: View {
    let book: BookEntity
    let isSelected: Bool
    let selecting: Bool
    let aheadPct: Float?

    var body: some View {
        let parsed = TitleDisplay.split(book.title, author: book.author, progress: book.progress, aheadPct: aheadPct)
        let isDownloaded = BookStore.shared.hasBookFiles(book.id) || AudioDownloadManager.shared.isBookKept(rowId: book.id)

        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                Color.clear
                    .aspectRatio(2 / 3, contentMode: .fit)
                    .overlay(
                        BookCoverView(book: book, displayTitle: parsed.title)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(alignment: .bottom) {
                        if book.progress > 0 {
                            GeometryReader { g in
                                ZStack(alignment: .leading) {
                                    Rectangle().fill(Color.black.opacity(0.18))
                                    Rectangle()
                                        .fill(book.isFinished ? Color.green : Color(red: 0.12, green: 0.31, blue: 0.24))
                                        .frame(width: g.size.width * CGFloat(min(1, max(0, book.progress))))
                                }
                            }
                            .frame(height: 2.5)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(isSelected ? Color.accentColor : Color.black.opacity(0.06), lineWidth: isSelected ? 3 : 0.5))
                    .shadow(color: .black.opacity(0.08), radius: 5, x: 0, y: 2)
                    .overlay(alignment: .topLeading) {
                        if !book.format.isEmpty {
                            Text(book.format.uppercased())
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(.ultraThinMaterial, in: Capsule())
                                .padding(6)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if selecting {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(isSelected ? Color.accentColor : Color.white)
                                .padding(7)
                        } else if book.sourceUrl?.hasPrefix("bookoasis-stream://") == true {
                            Text("실시간")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2.5)
                                .background(Color(red: 0.12, green: 0.31, blue: 0.24).opacity(0.9), in: Capsule())
                                .padding(6)
                        } else if !isDownloaded {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.primary)
                                .frame(width: 24, height: 24)
                                .background(.ultraThinMaterial, in: Circle())
                                .padding(6)
                        }
                    }
            }

            Text(parsed.title)
                .font(.system(.caption, design: .serif).weight(.semibold))
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            if let meta = parsed.meta {
                Text(meta)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

private struct BookRowView: View {
    let book: BookEntity
    let isSelected: Bool
    let selecting: Bool
    let aheadPct: Float?

    var body: some View {
        let parsed = TitleDisplay.split(book.title, author: book.author, progress: book.progress, aheadPct: aheadPct)
        HStack(spacing: 12) {
            if selecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }
            BookCoverView(book: book, displayTitle: parsed.title)
                .frame(width: 48, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 4) {
                Text(parsed.title).font(.system(.subheadline, design: .serif).weight(.semibold)).lineLimit(2)
                if let meta = parsed.meta { Text(meta).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                Text(book.format.uppercased()).font(.caption2).padding(.horizontal, 6).padding(.vertical, 2).background(Color.secondary.opacity(0.15), in: Capsule())
            }
            Spacer()
        }
    }
}

private final class LocalBookCoverCache {
    static let shared = LocalBookCoverCache()
    private let cache = NSCache<NSString, UIImage>()

    private init() {
        cache.countLimit = 240
    }

    func thumbnail(at url: URL, bookId: String, maxPixel: CGFloat = 360) -> UIImage? {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        guard size > 0 else { return nil }
        let key = "\(bookId)|\(size)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
           let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
            let ui = UIImage(cgImage: cg)
            cache.setObject(ui, forKey: key)
            return ui
        }
        if let ui = UIImage(contentsOfFile: url.path) {
            cache.setObject(ui, forKey: key)
            return ui
        }
        return nil
    }
}

struct BookCoverView: View {
    let book: BookEntity
    var displayTitle: String? = nil

    private static let palette: [(bg: Color, fg: Color)] = [
        (Color(red: 0.77, green: 0.81, blue: 0.77), Color(red: 0.14, green: 0.21, blue: 0.17)), // sage
        (Color(red: 0.85, green: 0.78, blue: 0.73), Color(red: 0.25, green: 0.16, blue: 0.13)), // warm clay
        (Color(red: 0.75, green: 0.79, blue: 0.85), Color(red: 0.14, green: 0.19, blue: 0.27)), // slate blue
        (Color(red: 0.82, green: 0.78, blue: 0.84), Color(red: 0.22, green: 0.16, blue: 0.25)), // muted plum
        (Color(red: 0.85, green: 0.82, blue: 0.72), Color(red: 0.24, green: 0.20, blue: 0.12)), // parchment
        (Color(red: 0.75, green: 0.81, blue: 0.82), Color(red: 0.13, green: 0.21, blue: 0.22)), // eucalyptus
    ]

    private var autoTheme: (bg: Color, fg: Color) {
        let h = book.title.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        return Self.palette[abs(h) % Self.palette.count]
    }

    var body: some View {
        let coverURL = BookStore.shared.coverURL(for: book.id)
        if let img = LocalBookCoverCache.shared.thumbnail(at: coverURL, bookId: book.id) {
            GeometryReader { g in
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: g.size.width, height: g.size.height)
                    .clipped()
            }
        } else {
            let theme = autoTheme
            let shown = displayTitle ?? book.title
            ZStack {
                theme.bg
                RoundedRectangle(cornerRadius: 6)
                    .stroke(theme.fg.opacity(0.22), lineWidth: 1)
                    .padding(6)
                VStack(spacing: 8) {
                    Text(shown)
                        .font(.system(.subheadline, design: .serif).weight(.medium))
                        .foregroundStyle(theme.fg)
                        .multilineTextAlignment(.center)
                        .lineLimit(4)
                        .padding(.horizontal, 14)
                    if book.isAudiobook {
                        Image(systemName: "headphones")
                            .font(.caption)
                            .foregroundStyle(theme.fg.opacity(0.65))
                    }
                }
            }
        }
    }
}

private struct ZoomSourceModifier: ViewModifier {
    let id: String
    let namespace: Namespace.ID?

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), let namespace {
            content.matchedTransitionSource(id: id, in: namespace)
        } else {
            content
        }
    }
}
