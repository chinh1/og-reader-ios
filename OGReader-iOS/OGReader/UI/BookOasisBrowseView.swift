import AVKit
import SwiftUI
import UIKit

final class BookOasisCoverCache {
    static let shared = BookOasisCoverCache()
    private let cache = NSCache<NSString, UIImage>()

    private init() {
        cache.countLimit = 240
    }

    func image(for key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    func set(_ img: UIImage, for key: String) {
        cache.setObject(img, forKey: key as NSString)
    }
}

struct BookOasisCoverImage: View {
    let web: BookOasisWeb
    let path: String?
    let title: String

    @State private var image: UIImage?

    var body: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color(red: 0.93, green: 0.91, blue: 0.87))
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Text(title)
                        .font(.system(size: 11, weight: .medium, design: .serif))
                        .foregroundStyle(Color(red: 0.35, green: 0.31, blue: 0.26))
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .padding(8)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.black.opacity(0.08), lineWidth: 0.5)
            )
        .task(id: path ?? "") {
            guard let path, !path.isEmpty else { return }
            let key = "\(web.base)|\(path)"
            if let cached = BookOasisCoverCache.shared.image(for: key) {
                self.image = cached
                return
            }
            if let data = try? await web.bytes(path), let ui = UIImage(data: data) {
                BookOasisCoverCache.shared.set(ui, for: key)
                self.image = ui
            }
        }
    }
}

enum BookOasisSyncHelper {
    static func opdsId(serverId: String, dbType: String, bookId: Int) -> String {
        "bookoasis:\(serverId):\(dbType):\(bookId)"
    }

    static func parse(_ opdsId: String?) -> (serverId: String, dbType: String, bookId: Int)? {
        guard let opdsId, opdsId.hasPrefix("bookoasis:") else { return nil }
        let parts = opdsId.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count >= 4, let bid = Int(parts[3]) else { return nil }
        return (String(parts[1]), String(parts[2]), bid)
    }

    static func canStreamDirectly(_ book: BookOasisBook) -> Bool {
        let fmt = book.fileFormat.lowercased()
        return ["pdf", "zip", "cbz", "cbr", "rar", "imgdir"].contains(fmt)
    }

    static func registerStreamBook(server: Server, dbType: String, book: BookOasisBook) {
        let oid = opdsId(serverId: server.id, dbType: dbType, bookId: book.id)
        if let existing = AppDatabase.shared.findBookBySource(opdsId: oid, sourceUrl: nil) {
            if BookStore.shared.hasBookFiles(existing.id) { return }
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            var updated = existing
            updated.lastReadAt = nowMs
            if book.totalPages > 0 {
                updated.sourceUrl = "bookoasis-stream://\(book.fileFormat.lowercased())/\(book.totalPages)"
            }
            AppDatabase.shared.upsertBook(updated)
            return
        }
        let bid = UUID().uuidString
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let fmt = book.fileFormat.lowercased() == "pdf" ? BookFormat.pdf : BookFormat.cbz
        let originJson: String? = {
            let ori = BookOrigin(
                type: "bookoasis",
                serverId: server.id,
                title: book.seriesName ?? server.name,
                libraryId: book.libraryId.map(String.init),
                folderPath: dbType
            )
            guard let d = try? JSONEncoder().encode(ori) else { return nil }
            return String(data: d, encoding: .utf8)
        }()
        let entity = BookEntity(
            id: bid,
            title: book.displayTitle,
            author: book.seriesName,
            language: nil,
            identifier: nil,
            addedAt: nowMs,
            lastReadAt: nowMs,
            finishedAt: book.isCompleted ? nowMs : nil,
            spineIndex: max(0, book.pagesRead),
            chapterFraction: 0,
            progress: book.progressRatio,
            sourceUrl: "bookoasis-stream://\(book.fileFormat.lowercased())/\(max(0, book.totalPages))",
            opdsId: oid,
            fileBytes: 0,
            hasCover: false,
            format: fmt,
            pinned: false,
            kosyncDoc: nil,
            origin: originJson
        )
        AppDatabase.shared.upsertBook(entity)
        if let cov = book.coverImage, !cov.isEmpty {
            let web = BookOasisWeb.of(server: server)
            Task {
                if let data = try? await web.bytes(cov) {
                    let coverDest = BookStore.shared.coverURL(for: bid)
                    try? FileManager.default.createDirectory(at: coverDest.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? data.write(to: coverDest)
                    var withCov = entity
                    withCov.hasCover = FileManager.default.fileExists(atPath: coverDest.path)
                    AppDatabase.shared.upsertBook(withCov)
                }
            }
        }
    }

    @MainActor
    static func openOrDownload(server: Server, dbType: String, book: BookOasisBook, forceDownload: Bool = false, onFinish: @escaping (String?) -> Void) {
        let oid = opdsId(serverId: server.id, dbType: dbType, bookId: book.id)
        if let existing = AppDatabase.shared.findBookBySource(opdsId: oid, sourceUrl: nil) {
            onFinish(nil)
            DownloadManager.shared.signalOpenBook(existing.id)
            return
        }
        let pinLocally = forceDownload || !AppSettings.shared.bookOasisStreamMode
        Task {
            do {
                let web = BookOasisWeb.of(server: server)
                let tmpURL = try await web.downloadBookToTemp(
                    dbType: dbType,
                    bookId: book.id,
                    format: book.fileFormat,
                    title: book.displayTitle
                )
                var coverData: Data?
                if let cov = book.coverImage, !cov.isEmpty {
                    coverData = try? await web.bytes(cov)
                }
                let imported = try BookStore.shared.importBook(
                    from: tmpURL,
                    fileNameHint: tmpURL.lastPathComponent,
                    titleHint: book.displayTitle,
                    authorHint: book.seriesName ?? "",
                    sourceUrl: web.absolute("/api/media/books/\(book.id)/download?type=\(dbType)"),
                    opdsId: oid,
                    pinned: pinLocally,
                    origin: BookOrigin(
                        type: "bookoasis",
                        serverId: server.id,
                        title: book.seriesName ?? server.name,
                        libraryId: book.libraryId.map(String.init),
                        folderPath: dbType
                    ),
                    coverData: coverData,
                    existingId: nil
                )
                try? FileManager.default.removeItem(at: tmpURL)
                if book.progressRatio > 0 {
                    let frac = book.progressRatio
                    let estPage = max(0, book.pagesRead - 1)
                    AppDatabase.shared.savePosition(
                        bookId: imported.id,
                        spineIndex: (imported.isComic || imported.isPdf) ? estPage : 0,
                        fraction: (imported.isComic || imported.isPdf) ? 0 : frac,
                        progress: frac
                    )
                }
                await MainActor.run {
                    onFinish(nil)
                    DownloadManager.shared.signalOpenBook(imported.id)
                }
            } catch {
                await MainActor.run {
                    onFinish(error.localizedDescription)
                }
            }
        }
    }
}

struct BookOasisBrowseView: View {
    let server: Server

    @Namespace private var boNamespace
    @State private var dbType: String = "general"
    @State private var libraries: [BookOasisLibrary] = []
    @State private var selectedLibraryId: String = "home"
    @State private var history: [BookOasisBook] = []
    @State private var series: [BookOasisSeries] = []
    @State private var page = 1
    @State private var hasMore = false
    @State private var sort = "date_desc"
    @State private var searchText = ""
    @State private var activeQuery = ""
    @State private var loading = false
    @State private var loadingMore = false
    @State private var openingBookId: Int?
    @State private var streamingTarget: BookOasisStreamTarget?
    @State private var errorMsg: String?

    private var web: BookOasisWeb { BookOasisWeb.of(server: server) }

    var body: some View {
        Group {
            if dbType == "audiobook" {
                AudiobookCatalogScreen(server: server, embedded: true)
            } else if dbType == "video" {
                BookOasisVideoBrowseContent(server: server)
            } else {
                booksContent
            }
        }
        .id(dbType)
        .navigationTitle(server.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if dbType == "general" || dbType == "adult" {
                        Toggle("실시간 스트리밍 (저장 안 함)", isOn: Binding(
                            get: { AppSettings.shared.bookOasisStreamMode },
                            set: { AppSettings.shared.bookOasisStreamMode = $0 }
                        ))
                        Divider()
                    }
                    Picker("보관함", selection: $dbType) {
                        Text("일반 도서").tag("general")
                        Text("성인 도서").tag("adult")
                        Text("오디오북").tag("audiobook")
                        Text("영상 강좌").tag("video")
                    }
                    if dbType == "general" || dbType == "adult" {
                        Divider()
                        Picker("정렬", selection: $sort) {
                            Text("최근 추가순").tag("date_desc")
                            Text("제목순 (가나다)").tag("title_asc")
                            Text("제목 역순").tag("title_desc")
                            Text("오래된순").tag("date_asc")
                        }
                    }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                }
                .accessibilityLabel("보관함 및 정렬")
            }
        }
    }

    private var booksContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                categoryChips

                if activeQuery.isEmpty && selectedLibraryId == "home" && !history.isEmpty {
                    recentSection
                }

                seriesSection
            }
            .padding(.vertical, 10)
        }
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "시리즈 · 책 · 작가 검색")
        .onSubmit(of: .search) {
            activeQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            Task { await reloadAll() }
        }
        .onChange(of: searchText) { _, val in
            if val.isEmpty && !activeQuery.isEmpty {
                activeQuery = ""
                Task { await reloadAll() }
            }
        }
        .fullScreenCover(item: $streamingTarget) { target in
            streamDestination(for: target)
        }
        .onChange(of: streamingTarget?.id) { oldVal, newVal in
            if oldVal != nil && newVal == nil {
                Task { await refreshHistory() }
            }
        }
        .onAppear {
            if !history.isEmpty {
                Task { await refreshHistory() }
            }
        }
        .onChange(of: dbType) { _, val in
            if val == "general" || val == "adult" {
                selectedLibraryId = "home"
                Task { await loadInitial() }
            }
        }
        .onChange(of: sort) { _, _ in
            Task { await reloadAll() }
        }
        .refreshable {
            await loadInitial()
        }
        .task {
            if libraries.isEmpty && series.isEmpty {
                await loadInitial()
            }
        }
        .alert("알림", isPresented: Binding(get: { errorMsg != nil }, set: { if !$0 { errorMsg = nil } })) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(errorMsg ?? "")
        }
    }

    private var categoryChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chipButton(title: "전체", id: "home")
                ForEach(libraries) { lib in
                    chipButton(title: lib.name, id: String(lib.id))
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func chipButton(title: String, id: String) -> some View {
        let selected = (selectedLibraryId == id)
        return Button {
            selectedLibraryId = id
            Task { await reloadAll() }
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

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("최근 읽은 도서")
                .font(.headline)
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(history) { b in
                        Button {
                            if AppSettings.shared.bookOasisStreamMode, BookOasisSyncHelper.canStreamDirectly(b) {
                                BookOasisSyncHelper.registerStreamBook(server: server, dbType: dbType, book: b)
                                streamingTarget = BookOasisStreamTarget(server: server, dbType: dbType, book: b)
                            } else {
                                openingBookId = b.id
                                BookOasisSyncHelper.openOrDownload(server: server, dbType: dbType, book: b) { err in
                                    openingBookId = nil
                                    if let err { errorMsg = err }
                                }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                ZStack(alignment: .bottom) {
                                    BookOasisCoverImage(web: web, path: b.coverImage, title: b.displayTitle)
                                        .frame(width: 96, height: 144)
                                    if b.progressRatio > 0 {
                                        GeometryReader { g in
                                            ZStack(alignment: .leading) {
                                                Rectangle().fill(Color.black.opacity(0.35))
                                                Rectangle()
                                                    .fill(Color(red: 0.94, green: 0.68, blue: 0.22))
                                                    .frame(width: g.size.width * CGFloat(b.progressRatio))
                                            }
                                        }
                                        .frame(height: 3)
                                    }
                                }
                                .frame(width: 96, height: 144)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(alignment: .topLeading) {
                                    if !b.fileFormat.isEmpty {
                                        Text(b.fileFormat == "imgdir" ? "IMG" : b.fileFormat.uppercased())
                                            .font(.caption2.weight(.bold))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background(.ultraThinMaterial, in: Capsule())
                                            .padding(4)
                                    }
                                }
                                .modifier(BookOasisZoomSource(id: "bo_\(b.id)", namespace: boNamespace))
                                .overlay {
                                    if openingBookId == b.id {
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(Color.black.opacity(0.45))
                                            .overlay(ProgressView().tint(.white))
                                    }
                                }
                                Text(b.displayTitle)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .frame(width: 96, alignment: .leading)
                                if b.totalPages > 0 {
                                    Text("\(Int(b.progressRatio * 100))%")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var seriesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(activeQuery.isEmpty ? "서재 목록" : "검색 결과: \(activeQuery)")
                    .font(.headline)
                Spacer()
                if loading { ProgressView().scaleEffect(0.85) }
            }
            .padding(.horizontal, 16)

            if series.isEmpty && !loading {
                Text("표시할 시리즈가 없습니다.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 24)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 105), spacing: 12, alignment: .top)], spacing: 16) {
                    ForEach(series) { s in
                        NavigationLink {
                            BookOasisSeriesDetailView(
                                server: server,
                                dbType: dbType,
                                series: s
                            )
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                ZStack(alignment: .topTrailing) {
                                    BookOasisCoverImage(web: web, path: s.coverImage, title: s.seriesName)
                                        .overlay(alignment: .topLeading) {
                                            if !s.fileFormat.isEmpty {
                                                Text(s.fileFormat == "imgdir" ? "IMG" : s.fileFormat.uppercased())
                                                    .font(.caption2.weight(.bold))
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 2)
                                                    .background(.ultraThinMaterial, in: Capsule())
                                                    .padding(5)
                                            }
                                        }
                                    if s.booksCount > 1 {
                                        Text("\(s.booksCount)권")
                                            .font(.caption2.bold())
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(.ultraThinMaterial, in: Capsule())
                                            .padding(5)
                                    }
                                }
                                Text(s.seriesName)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                if !s.author.isEmpty {
                                    Text(s.author)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                        .onAppear {
                            if s.id == series.last?.id && hasMore && !loadingMore {
                                Task { await loadMore() }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }

            if loadingMore {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .padding(.vertical, 12)
            }
        }
    }

    @ViewBuilder
    private func streamDestination(for target: BookOasisStreamTarget) -> some View {
        let view = ComicPdfReaderView(
            streamTarget: target,
            onOpenNextBook: { nextBook in
                streamingTarget = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    DownloadManager.shared.signalOpenBook(nextBook.id)
                }
            },
            onOpenNextStream: { nextStream in
                streamingTarget = nextStream
            }
        )
        .id(target.id)
        if #available(iOS 18.0, *) {
            view.navigationTransition(.zoom(sourceID: "bo_\(target.book.id)", in: boNamespace))
        } else {
            view
        }
    }

    private func loadInitial() async {
        loading = true
        defer { loading = false }
        do {
            async let libsTask = web.mediaLibraries(dbType: dbType)
            async let histTask = web.mediaHistory(dbType: dbType)
            async let listTask = web.mediaList(dbType: dbType, libraryId: selectedLibraryId, search: activeQuery, page: 1, sort: sort)
            let (libs, hist, res) = try await (libsTask, histTask, listTask)
            libraries = libs
            history = hist
            series = res.series
            hasMore = res.hasMore
            page = 1
        } catch {
            if !isCancelError(error) { errorMsg = error.localizedDescription }
        }
    }

    private func refreshHistory() async {
        if let hist = try? await web.mediaHistory(dbType: dbType) {
            history = hist
        }
    }

    private func reloadAll() async {
        loading = true
        defer { loading = false }
        do {
            let res = try await web.mediaList(dbType: dbType, libraryId: selectedLibraryId, search: activeQuery, page: 1, sort: sort)
            series = res.series
            hasMore = res.hasMore
            page = 1
        } catch {
            if !isCancelError(error) { errorMsg = error.localizedDescription }
        }
    }

    private func loadMore() async {
        guard !loadingMore && hasMore else { return }
        loadingMore = true
        defer { loadingMore = false }
        do {
            let next = page + 1
            let res = try await web.mediaList(dbType: dbType, libraryId: selectedLibraryId, search: activeQuery, page: next, sort: sort)
            series.append(contentsOf: res.series)
            hasMore = res.hasMore
            page = next
        } catch {
            if !isCancelError(error) { errorMsg = error.localizedDescription }
        }
    }

    private func isCancelError(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlErr = error as? URLError, urlErr.code == .cancelled { return true }
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled
    }
}

struct BookOasisSeriesDetailView: View {
    let server: Server
    let dbType: String
    let series: BookOasisSeries

    @Namespace private var detailNamespace
    @State private var books: [BookOasisBook] = []
    @State private var isFavorite: Bool = false
    @State private var loading = false
    @State private var busyBookId: Int?
    @State private var streamingTarget: BookOasisStreamTarget?
    @State private var errorMsg: String?

    private var web: BookOasisWeb { BookOasisWeb.of(server: server) }

    var body: some View {
        List {
            ForEach(books) { b in
                bookRow(b)
            }
        }
        .navigationTitle(series.seriesName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task {
                        if let fav = try? await web.toggleSeriesFavorite(dbType: dbType, series: series.seriesName, libraryId: series.libraryId) {
                            isFavorite = fav
                        }
                    }
                } label: {
                    Image(systemName: isFavorite ? "heart.fill" : "heart")
                        .foregroundStyle(isFavorite ? .red : .primary)
                }
            }
        }
        .overlay {
            if loading && books.isEmpty {
                ProgressView("불러오는 중...")
            }
        }
        .task {
            isFavorite = series.isFavorite
            await loadBooks()
        }
        .fullScreenCover(item: $streamingTarget) { target in
            streamDestination(for: target)
        }
        .onChange(of: streamingTarget?.id) { oldVal, newVal in
            if oldVal != nil && newVal == nil {
                Task { await loadBooks() }
            }
        }
        .alert("알림", isPresented: Binding(get: { errorMsg != nil }, set: { if !$0 { errorMsg = nil } })) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(errorMsg ?? "")
        }
    }

    private func loadBooks() async {
        loading = books.isEmpty
        defer { loading = false }
        do {
            books = try await web.mediaDetail(dbType: dbType, series: series.seriesName, libraryId: String(series.libraryId))
        } catch {
            if !(error is CancellationError) && (error as? URLError)?.code != .cancelled {
                errorMsg = error.localizedDescription
            }
        }
    }

    @ViewBuilder
    private func bookRow(_ b: BookOasisBook) -> some View {
        let oid = BookOasisSyncHelper.opdsId(serverId: server.id, dbType: dbType, bookId: b.id)
        let downloaded = AppDatabase.shared.findBookBySource(opdsId: oid, sourceUrl: nil) != nil
        Button {
            if AppSettings.shared.bookOasisStreamMode, BookOasisSyncHelper.canStreamDirectly(b) {
                BookOasisSyncHelper.registerStreamBook(server: server, dbType: dbType, book: b)
                streamingTarget = BookOasisStreamTarget(server: server, dbType: dbType, book: b)
            } else {
                busyBookId = b.id
                BookOasisSyncHelper.openOrDownload(server: server, dbType: dbType, book: b) { err in
                    busyBookId = nil
                    if let err { errorMsg = err }
                }
            }
        } label: {
            HStack(spacing: 12) {
                BookOasisCoverImage(web: web, path: b.coverImage, title: b.displayTitle)
                    .frame(width: 52)
                    .modifier(BookOasisZoomSource(id: "bo_\(b.id)", namespace: detailNamespace))
                VStack(alignment: .leading, spacing: 5) {
                    Text(b.displayTitle)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        Text(b.fileFormat.uppercased())
                            .font(.caption2.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.14), in: Capsule())
                        if b.totalPages > 0 {
                            Text("\(b.pagesRead) / \(b.totalPages)쪽 (\(Int(b.progressRatio * 100))%)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if b.progressRatio > 0 {
                        ProgressView(value: Double(b.progressRatio))
                            .tint(Color(red: 0.12, green: 0.31, blue: 0.24))
                    }
                }
                Spacer()
                if busyBookId == b.id {
                    ProgressView()
                } else if downloaded {
                    Image(systemName: "book.fill")
                        .foregroundStyle(Color(red: 0.12, green: 0.31, blue: 0.24))
                } else if AppSettings.shared.bookOasisStreamMode && BookOasisSyncHelper.canStreamDirectly(b) {
                    Image(systemName: "play.circle")
                        .foregroundStyle(Color(red: 0.12, green: 0.31, blue: 0.24))
                } else {
                    Image(systemName: "arrow.down.circle")
                        .foregroundStyle(Color(red: 0.12, green: 0.31, blue: 0.24))
                }
            }
            .padding(.vertical, 4)
        }
        .contextMenu {
            Button {
                busyBookId = b.id
                BookOasisSyncHelper.openOrDownload(server: server, dbType: dbType, book: b, forceDownload: true) { err in
                    busyBookId = nil
                    if let err { errorMsg = err }
                }
            } label: {
                Label("기기에 다운로드 후 열기", systemImage: "arrow.down.circle")
            }
        }
    }

    @ViewBuilder
    private func streamDestination(for target: BookOasisStreamTarget) -> some View {
        let view = ComicPdfReaderView(
            streamTarget: target,
            onOpenNextBook: { nextBook in
                streamingTarget = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    DownloadManager.shared.signalOpenBook(nextBook.id)
                }
            },
            onOpenNextStream: { nextStream in
                streamingTarget = nextStream
            }
        )
        .id(target.id)
        if #available(iOS 18.0, *) {
            view.navigationTransition(.zoom(sourceID: "bo_\(target.book.id)", in: detailNamespace))
        } else {
            view
        }
    }
}

private struct BookOasisZoomSource: ViewModifier {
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

struct BookOasisVideoBrowseContent: View {
    let server: Server

    @State private var libraries: [BookOasisLibrary] = []
    @State private var selectedLibId: Int?
    @State private var videos: [BookOasisVideo] = []
    @State private var loading = false
    @State private var errorMsg: String?

    private var web: BookOasisWeb { BookOasisWeb.of(server: server) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !libraries.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(libraries) { lib in
                                let selected = (selectedLibId == lib.id)
                                Button {
                                    selectedLibId = lib.id
                                    Task { await loadVideos(libId: lib.id) }
                                } label: {
                                    Text(lib.name)
                                        .font(.subheadline.weight(selected ? .semibold : .regular))
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 7)
                                        .background(selected ? Color(red: 0.12, green: 0.31, blue: 0.24) : Color.secondary.opacity(0.12))
                                        .foregroundStyle(selected ? .white : .primary)
                                        .clipShape(Capsule())
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }

                if videos.isEmpty && !loading {
                    Text("표시할 영상 강좌가 없습니다.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 24)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 12, alignment: .top)], spacing: 16) {
                        ForEach(videos) { v in
                            NavigationLink {
                                BookOasisVideoDetailView(server: server, video: v)
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    ZStack(alignment: .topTrailing) {
                                        BookOasisCoverImage(web: web, path: v.coverPath, title: v.title)
                                        if v.episodeCount > 0 {
                                            Text("\(v.episodeCount)화")
                                                .font(.caption2.bold())
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(.ultraThinMaterial, in: Capsule())
                                                .padding(5)
                                        }
                                    }
                                    Text(v.title)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            .padding(.vertical, 10)
        }
        .overlay {
            if loading && videos.isEmpty {
                ProgressView("영상 목록 불러오는 중...")
            }
        }
        .task {
            if libraries.isEmpty {
                await loadInitial()
            }
        }
        .alert("알림", isPresented: Binding(get: { errorMsg != nil }, set: { if !$0 { errorMsg = nil } })) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(errorMsg ?? "")
        }
    }

    private func loadInitial() async {
        loading = true
        defer { loading = false }
        do {
            let libs = try await web.videoLibraries()
            libraries = libs
            if let first = libs.first {
                selectedLibId = first.id
                videos = try await web.videos(libraryId: first.id)
            }
        } catch {
            if !(error is CancellationError) && (error as? URLError)?.code != .cancelled {
                errorMsg = error.localizedDescription
            }
        }
    }

    private func loadVideos(libId: Int) async {
        loading = true
        defer { loading = false }
        do {
            videos = try await web.videos(libraryId: libId)
        } catch {
            if !(error is CancellationError) && (error as? URLError)?.code != .cancelled {
                errorMsg = error.localizedDescription
            }
        }
    }
}

struct BookOasisVideoDetailView: View {
    let server: Server
    let video: BookOasisVideo

    @State private var episodes: [BookOasisVideoEpisode] = []
    @State private var lastEpisodeId: Int?
    @State private var lastTime: Double = 0
    @State private var playingEpisode: BookOasisVideoEpisode?
    @State private var playingStartSec: Double = 0
    @State private var loading = false
    @State private var errorMsg: String?

    private var web: BookOasisWeb { BookOasisWeb.of(server: server) }

    var body: some View {
        List {
            ForEach(episodes) { ep in
                Button {
                    playingStartSec = (ep.id == lastEpisodeId) ? lastTime : 0
                    playingEpisode = ep
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: ep.id == lastEpisodeId ? "play.circle.fill" : "play.circle")
                            .font(.title3)
                            .foregroundStyle(Color(red: 0.12, green: 0.31, blue: 0.24))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(ep.title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                            if ep.id == lastEpisodeId && lastTime > 0 {
                                Text("이어보기 \(formatSec(lastTime))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .navigationTitle(video.title)
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if loading && episodes.isEmpty {
                ProgressView("불러오는 중...")
            }
        }
        .task {
            loading = true
            defer { loading = false }
            do {
                async let epsTask = web.videoDetail(vid: video.id)
                async let progTask = web.getVideoProgress(vid: video.id)
                let (eps, prog) = try await (epsTask, progTask)
                episodes = eps
                lastEpisodeId = prog.episodeId
                lastTime = prog.currentTime
            } catch {
                if !(error is CancellationError) && (error as? URLError)?.code != .cancelled {
                    errorMsg = error.localizedDescription
                }
            }
        }
        .fullScreenCover(item: $playingEpisode) { ep in
            BookOasisVideoPlayerSheet(
                server: server,
                videoId: video.id,
                episode: ep,
                startSec: playingStartSec
            ) { savedSec in
                lastEpisodeId = ep.id
                lastTime = savedSec
            }
        }
        .alert("알림", isPresented: Binding(get: { errorMsg != nil }, set: { if !$0 { errorMsg = nil } })) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(errorMsg ?? "")
        }
    }

    private func formatSec(_ s: Double) -> String {
        let sec = max(0, Int(s))
        let h = sec / 3600
        let m = (sec % 3600) / 60
        let r = sec % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, r) : String(format: "%d:%02d", m, r)
    }
}

private struct BookOasisVideoPlayerSheet: View {
    let server: Server
    let videoId: Int
    let episode: BookOasisVideoEpisode
    let startSec: Double
    let onSaved: (Double) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var errorMsg: String?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            if let player {
                AVPlayerControllerView(player: player)
                    .ignoresSafeArea()
            } else if let errorMsg {
                VStack(spacing: 12) {
                    Text(errorMsg).foregroundStyle(.white)
                    Button("닫기") { dismiss() }.buttonStyle(.borderedProminent)
                }
            } else {
                ProgressView("영상 불러오는 중...")
                    .tint(.white)
            }
            Button {
                closeAndSave()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title)
                    .foregroundStyle(.white.opacity(0.85))
                    .padding()
            }
        }
        .task {
            do {
                let asset = try await BookOasisWeb.of(server: server).videoStreamAsset(vid: videoId, episodeId: episode.id)
                let item = AVPlayerItem(asset: asset)
                let p = AVPlayer(playerItem: item)
                if startSec > 1 {
                    await p.seek(to: CMTime(seconds: startSec, preferredTimescale: 600))
                }
                player = p
                p.play()
            } catch {
                errorMsg = error.localizedDescription
            }
        }
    }

    private func closeAndSave() {
        let cur = player?.currentTime().seconds ?? startSec
        player?.pause()
        let saved = cur.isFinite ? max(0, cur) : startSec
        onSaved(saved)
        Task {
            await BookOasisWeb.of(server: server).saveVideoProgress(vid: videoId, episodeId: episode.id, currentTime: saved)
        }
        dismiss()
    }
}

private struct AVPlayerControllerView: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        return vc
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        if uiViewController.player !== player {
            uiViewController.player = player
        }
    }
}
