import SwiftUI
import UserNotifications

private final class HabitNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = HabitNotificationDelegate()
    var onOpenHabitBook: (() -> Void)?

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if response.notification.request.identifier == "og_habit" {
            DispatchQueue.main.async {
                self.onOpenHabitBook?()
            }
        }
        completionHandler()
    }
}

@main
struct OGReaderApp: App {
    @Namespace private var readerNamespace
    @State private var selectedTab = 0
    @State private var openingBook: BookEntity?
    @State private var pendingHighlight: (bookId: String, spineIndex: Int, highlightId: String)?
    @State private var showAudioPlayer = false
    @State private var openAlertMessage: String?
    @State private var didAutoResume = false
    private let settings = AppSettings.shared
    private let downloads = DownloadManager.shared

    var body: some Scene {
        WindowGroup {
            rootView
        }
    }

    private var rootView: some View {
        ZStack(alignment: .bottom) {
            mainTabs

            if AudioPlaybackManager.shared.book != nil {
                AudioMiniBar {
                    showAudioPlayer = true
                }
                .padding(.bottom, 49)
            }
        }
        .preferredColorScheme(settings.themeMode.preferredColorScheme)
        .fullScreenCover(item: $openingBook, onDismiss: {
            pendingHighlight = nil
        }) { book in
            readerDestination(for: book)
        }
        .fullScreenCover(isPresented: $showAudioPlayer) {
            AudioPlayerScreen()
        }
        .onChange(of: downloads.activeBookIdToOpen) { _, newId in
            if let newId, let b = AppDatabase.shared.getBook(newId) {
                downloads.clearOpenSignal()
                openingBook = b
            }
        }
        .onOpenURL(perform: handleIncomingURL)
        .alert("알림", isPresented: Binding(get: { openAlertMessage != nil }, set: { if !$0 { openAlertMessage = nil } })) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(openAlertMessage ?? "")
        }
        .onAppear {
            UNUserNotificationCenter.current().delegate = HabitNotificationDelegate.shared
            HabitNotificationDelegate.shared.onOpenHabitBook = {
                openLastReadBook()
            }
            handleAutoResume()
        }
    }

    private var mainTabs: some View {
        TabView(selection: $selectedTab) {
            LibraryView(
                openingBook: $openingBook,
                showAudioPlayer: $showAudioPlayer,
                readerNamespace: readerNamespace,
                onGoServers: { selectedTab = 1 }
            )
            .tabItem { Label("라이브러리", systemImage: "books.vertical") }
            .tag(0)

            NavigationStack {
                ServerListView()
            }
            .tabItem { Label("서버", systemImage: "server.rack") }
            .tag(1)

            NavigationStack {
                HighlightsHubView { bookId, spineIndex, hlId in
                    if let b = AppDatabase.shared.getBook(bookId) {
                        pendingHighlight = (bookId: bookId, spineIndex: spineIndex, highlightId: hlId)
                        openingBook = b
                    }
                }
            }
            .tabItem { Label("하이라이트", systemImage: "highlighter") }
            .tag(2)

            NavigationStack {
                SettingsView()
            }
            .tabItem { Label("설정", systemImage: "gearshape") }
            .tag(3)
        }
        .tint(Color(red: 0.12, green: 0.31, blue: 0.24))
    }

    @ViewBuilder
    private func readerDestination(for book: BookEntity) -> some View {
        let content = Group {
            if let src = book.sourceUrl, src.hasPrefix("bookoasis-stream://"),
               let bo = BookOasisSyncHelper.parse(book.opdsId),
               let srv = ServerSettings.shared.get(bo.serverId) {
                let raw = String(src.dropFirst("bookoasis-stream://".count)).split(separator: "/")
                let fmt = raw.first.map(String.init) ?? (book.isPdf ? "pdf" : "zip")
                let tot = raw.dropFirst().first.flatMap { Int($0) } ?? 0
                let boBook = BookOasisBook(
                    id: bo.bookId,
                    title: book.title,
                    titleAlias: nil,
                    seriesName: book.author,
                    libraryId: book.parsedOrigin?.libraryId.flatMap(Int.init),
                    fileFormat: fmt,
                    totalPages: tot,
                    pagesRead: book.spineIndex,
                    isCompleted: book.isFinished,
                    isFavorite: false,
                    coverImage: nil,
                    lastReadAt: nil
                )
                ComicPdfReaderView(
                    streamTarget: BookOasisStreamTarget(server: srv, dbType: bo.dbType, book: boBook),
                    onOpenNextBook: { next in
                        pendingHighlight = nil
                        openingBook = next
                    },
                    onOpenNextStream: { nextStream in
                        let oid = BookOasisSyncHelper.opdsId(serverId: nextStream.server.id, dbType: nextStream.dbType, bookId: nextStream.book.id)
                        if let nextBook = AppDatabase.shared.findBookBySource(opdsId: oid, sourceUrl: nil) {
                            pendingHighlight = nil
                            openingBook = nextBook
                        }
                    }
                )
                .id(book.id)
            } else if book.isComic || book.isPdf {
                ComicPdfReaderView(
                    bookId: book.id,
                    onOpenNextBook: { next in
                        pendingHighlight = nil
                        openingBook = next
                    },
                    onOpenNextStream: { nextStream in
                        let oid = BookOasisSyncHelper.opdsId(serverId: nextStream.server.id, dbType: nextStream.dbType, bookId: nextStream.book.id)
                        if let nextBook = AppDatabase.shared.findBookBySource(opdsId: oid, sourceUrl: nil) {
                            pendingHighlight = nil
                            openingBook = nextBook
                        }
                    }
                )
                .id(book.id)
            } else {
                let jump = (pendingHighlight?.bookId == book.id) ? pendingHighlight : nil
                EpubReaderView(
                    bookId: book.id,
                    initialSpineIndex: jump?.spineIndex,
                    initialHighlightId: jump?.highlightId,
                    onOpenNextVolume: { next in
                        pendingHighlight = nil
                        openingBook = next
                    }
                )
                .id(book.id)
            }
        }
        if #available(iOS 18.0, *) {
            content.navigationTransition(.zoom(sourceID: book.id, in: readerNamespace))
        } else {
            content
        }
    }

    private func handleIncomingURL(_ url: URL) {
        let ext = url.pathExtension.lowercased()
        if ["ttf", "otf", "woff", "woff2"].contains(ext) {
            do {
                let opt = try FontManager.shared.importFont(from: url)
                openAlertMessage = "글꼴이 추가되었습니다: \(opt.label)"
            } catch {
                openAlertMessage = "글꼴 가져오기 실패: \(error.localizedDescription)"
            }
        } else if RemoteFileHelper.audioExts.contains(ext) {
            let title = url.deletingPathExtension().lastPathComponent
            let entity = OwnAudioImporter.importFolder(urls: [url], title: title)
            if let own = OwnAudioImporter.loadOwnBook(rowId: entity.id) {
                AudioPlaybackManager.shared.open(book: own)
                showAudioPlayer = true
            } else {
                openAlertMessage = "오디오북이 추가되었습니다: \(entity.title)"
            }
        } else if let imported = try? BookStore.shared.importBook(from: url, pinned: true) {
            openingBook = imported
        }
    }

    private func openLastReadBook() {
        let target = settings.lastOpenBookId.flatMap { AppDatabase.shared.getBook($0) }
            ?? AppDatabase.shared.books.filter { ($0.lastReadAt ?? 0) > 0 && !$0.isAudiobook }.max(by: { ($0.lastReadAt ?? 0) < ($1.lastReadAt ?? 0) })
        if let target, openingBook == nil {
            openingBook = target
        }
    }

    private func handleAutoResume() {
        guard !didAutoResume else { return }
        didAutoResume = true
        if settings.autoResumeLastBook,
           let lastId = settings.lastOpenBookId,
           let b = AppDatabase.shared.getBook(lastId) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                if openingBook == nil { openingBook = b }
            }
        }
    }
}
