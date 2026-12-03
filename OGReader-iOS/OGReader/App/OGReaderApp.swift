import SwiftUI

@main
struct OGReaderApp: App {
    @State private var selectedTab = 0
    @State private var openingBook: BookEntity?
    @State private var showAudioPlayer = false
    private let settings = AppSettings.shared
    private let downloads = DownloadManager.shared

    var body: some Scene {
        WindowGroup {
            ZStack(alignment: .bottom) {
                TabView(selection: $selectedTab) {
                    LibraryView(
                        openingBook: $openingBook,
                        showAudioPlayer: $showAudioPlayer,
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
                        HighlightsHubView()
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

                if AudioPlaybackManager.shared.book != nil {
                    AudioMiniBar {
                        showAudioPlayer = true
                    }
                    .padding(.bottom, 49)
                }
            }
            .preferredColorScheme(settings.themeMode.preferredColorScheme)
            .fullScreenCover(item: $openingBook) { book in
                if book.isComic || book.isPdf {
                    ComicPdfReaderView(bookId: book.id)
                } else {
                    EpubReaderView(bookId: book.id)
                }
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
            .onOpenURL { url in
                if let imported = try? BookStore.shared.importBook(from: url, pinned: true) {
                    openingBook = imported
                }
            }
        }
    }
}
