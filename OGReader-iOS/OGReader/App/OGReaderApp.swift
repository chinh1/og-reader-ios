import SwiftUI

@main
struct OGReaderApp: App {
    @State private var openingBook: BookEntity?
    @State private var showAudioPlayer = false
    private let settings = AppSettings.shared
    private let downloads = DownloadManager.shared

    var body: some Scene {
        WindowGroup {
            ZStack(alignment: .bottom) {
                LibraryView(openingBook: $openingBook, showAudioPlayer: $showAudioPlayer)
                    .padding(.bottom, AudioPlaybackManager.shared.book != nil ? 60 : 0)

                AudioMiniBar {
                    showAudioPlayer = true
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
