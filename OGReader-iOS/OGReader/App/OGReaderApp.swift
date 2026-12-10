import SwiftUI

@main
struct OGReaderApp: App {
    @State private var selectedTab = 0
    @State private var openingBook: BookEntity?
    @State private var presentedBook: BookEntity?
    @State private var readerExpanded = false
    @State private var readerVisible = false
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

            if let book = presentedBook {
                readerOverlay(for: book)
                    .zIndex(50)
            }
        }
        .preferredColorScheme(settings.themeMode.preferredColorScheme)
        .onChange(of: openingBook?.id) { _, _ in
            if let book = openingBook {
                presentReader(book)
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
        .onOpenURL(perform: handleIncomingURL)
        .alert("알림", isPresented: Binding(get: { openAlertMessage != nil }, set: { if !$0 { openAlertMessage = nil } })) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(openAlertMessage ?? "")
        }
        .onAppear(perform: handleAutoResume)
    }

    private var mainTabs: some View {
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
    }

    @ViewBuilder
    private func readerOverlay(for book: BookEntity) -> some View {
        ZStack {
            Color.black
                .opacity(readerExpanded ? 0.28 : 0)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            Group {
                if book.isComic || book.isPdf {
                    ComicPdfReaderView(bookId: book.id, onClose: closePresentedReader)
                } else {
                    EpubReaderView(bookId: book.id, onClose: closePresentedReader)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: readerExpanded ? 0 : 36, style: .continuous))
            .shadow(color: .black.opacity(readerExpanded ? 0 : 0.28), radius: 24, y: 12)
            .scaleEffect(readerExpanded ? 1.0 : 0.34)
            .offset(y: readerExpanded ? 0 : 64)
            .opacity(readerVisible ? 1.0 : 0.0)
            .ignoresSafeArea()
            .animation(.spring(response: 0.40, dampingFraction: 0.86), value: readerExpanded)
            .animation(.easeOut(duration: 0.14), value: readerVisible)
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
        } else if let imported = try? BookStore.shared.importBook(from: url, pinned: true) {
            openingBook = imported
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

    private func presentReader(_ book: BookEntity) {
        if presentedBook?.id == book.id && readerExpanded { return }
        presentedBook = book
        readerExpanded = false
        readerVisible = true
        DispatchQueue.main.async {
            withAnimation(.spring(response: 0.40, dampingFraction: 0.88)) {
                readerExpanded = true
            }
        }
    }

    private func closePresentedReader() {
        withAnimation(.spring(response: 0.40, dampingFraction: 0.86)) {
            readerExpanded = false
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) {
            if !readerExpanded {
                withAnimation(.easeOut(duration: 0.14)) {
                    readerVisible = false
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.40) {
            if !readerExpanded {
                presentedBook = nil
                openingBook = nil
            }
        }
    }
}
