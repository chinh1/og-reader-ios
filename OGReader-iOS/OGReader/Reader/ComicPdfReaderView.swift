import PDFKit
import SwiftUI
import UIKit

struct ComicPdfReaderView: View {
    let bookId: String
    @Environment(\.dismiss) private var dismiss

    @State private var book: BookEntity?
    @State private var comicPkg: ComicPackage?
    @State private var pdfDoc: PDFDocument?
    @State private var prefs: BookReaderPrefs

    @State private var currentPage = 0
    @State private var totalPages = 1
    @State private var showBars = false
    @State private var showAa = false
    @State private var showBookmarks = false
    @State private var toastMsg: String?

    @State private var lastActive = Date()
    @State private var timer: Timer?

    init(bookId: String) {
        self.bookId = bookId
        _prefs = State(initialValue: BookReaderPrefs(bookId: bookId))
    }

    private var slicePaths: [(path: String, half: Int?)] {
        guard let pkg = comicPkg else { return [] }
        if !prefs.splitDoublePage {
            return pkg.pages.map { ($0.path, nil) }
        }
        var out: [(String, Int?)] = []
        for p in pkg.pages {
            if p.w > p.h {
                if prefs.comicMode == .rtl {
                    out.append((p.path, 1))
                    out.append((p.path, 0))
                } else {
                    out.append((p.path, 0))
                    out.append((p.path, 1))
                }
            } else {
                out.append((p.path, nil))
            }
        }
        return out
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if book?.isPdf == true, let pdfDoc {
                PdfKitRepresentable(
                    document: pdfDoc,
                    currentPage: $currentPage,
                    horizontal: prefs.comicMode != .webtoon,
                    rtl: prefs.comicMode == .rtl
                )
                .ignoresSafeArea()
                .onTapGesture {
                    withAnimation { showBars.toggle() }
                }
            } else if comicPkg != nil {
                comicContent
            } else {
                ProgressView("불러오는 중...")
                    .tint(.white)
            }

            if showBars {
                VStack {
                    topBar
                    Spacer()
                    bottomBar
                }
                .transition(.opacity)
            }

            if showAa {
                VStack {
                    Spacer()
                    aaSheet
                }
                .background(Color.black.opacity(0.4).ignoresSafeArea().onTapGesture {
                    withAnimation { showAa = false }
                })
            }

            if let toastMsg {
                VStack {
                    Spacer()
                    Text(toastMsg)
                        .font(.footnote)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 90)
                }
            }
        }
        .statusBarHidden(AppSettings.shared.hideStatusBar && !showBars)
        .onAppear { setup() }
        .onDisappear { cleanup() }
        .onChange(of: currentPage) { _, newVal in
            lastActive = Date()
            savePosition(page: newVal)
        }
        .sheet(isPresented: $showBookmarks) {
            NavigationStack {
                List {
                    ForEach(AppDatabase.shared.bookmarks(for: bookId)) { bm in
                        Button {
                            currentPage = min(max(0, bm.spineIndex), max(0, totalPages - 1))
                            showBookmarks = false
                        } label: {
                            Text(bm.snippet)
                        }
                    }
                }
                .navigationTitle("책갈피")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) { Button("닫기") { showBookmarks = false } }
                }
            }
        }
    }

    @ViewBuilder
    private var comicContent: some View {
        let slices = slicePaths
        if prefs.comicMode == .webtoon {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(slices.enumerated()), id: \.offset) { idx, item in
                            ComicImageCell(bookId: bookId, relPath: item.path, half: item.half)
                                .id(idx)
                                .onAppear {
                                    if abs(currentPage - idx) <= 2 || idx > currentPage {
                                        currentPage = idx
                                    }
                                }
                        }
                    }
                }
                .onAppear {
                    proxy.scrollTo(currentPage, anchor: .top)
                }
                .onTapGesture {
                    withAnimation { showBars.toggle() }
                }
            }
        } else {
            TabView(selection: $currentPage) {
                ForEach(Array(slices.enumerated()), id: \.offset) { idx, item in
                    ZoomableComicPage(bookId: bookId, relPath: item.path, half: item.half)
                        .tag(idx)
                        .onTapGesture { loc in
                            let w = UIScreen.main.bounds.width
                            if loc.x < w * 0.28 {
                                let next = prefs.comicMode == .rtl ? idx + 1 : idx - 1
                                if (0..<slices.count).contains(next) { currentPage = next }
                            } else if loc.x > w * 0.72 {
                                let next = prefs.comicMode == .rtl ? idx - 1 : idx + 1
                                if (0..<slices.count).contains(next) { currentPage = next }
                            } else {
                                withAnimation { showBars.toggle() }
                            }
                        }
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .environment(\.layoutDirection, prefs.comicMode == .rtl ? .rightToLeft : .leftToRight)
        }
    }

    private var topBar: some View {
        HStack(spacing: 14) {
            Button {
                cleanup()
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
            }
            Text(book?.title ?? "")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Spacer()
            Button {
                toggleBookmark()
            } label: {
                Image(systemName: "bookmark")
            }
            Button {
                showBookmarks = true
            } label: {
                Image(systemName: "list.bullet")
            }
            Button {
                withAnimation {
                    showBars = false
                    showAa = true
                }
            } label: {
                Text("Aa").font(.headline.bold())
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(Color.black.opacity(0.82))
    }

    private var bottomBar: some View {
        VStack(spacing: 8) {
            HStack {
                Text("\(currentPage + 1) / \(max(1, totalPages))쪽")
                    .font(.caption.monospacedDigit())
                Spacer()
                Text("\(Int(Float(currentPage + 1) / Float(max(1, totalPages)) * 100))%")
                    .font(.caption.monospacedDigit())
            }
            .foregroundStyle(.white.opacity(0.8))

            Slider(
                value: Binding(
                    get: { Double(currentPage) },
                    set: { currentPage = Int($0.rounded()) }
                ),
                in: 0...Double(max(1, totalPages - 1))
            )
            .tint(.white)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(Color.black.opacity(0.82))
    }

    private var aaSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("보기 설정").font(.headline)
            Picker("보기 방향", selection: Binding(
                get: { prefs.comicMode },
                set: { prefs.comicMode = $0 }
            )) {
                ForEach(ComicMode.allCases, id: \.self) { m in
                    Text(m.label).tag(m)
                }
            }
            .pickerStyle(.segmented)

            if book?.isComic == true {
                Toggle("두 쪽 스캔 이미지 반으로 나누기", isOn: Binding(
                    get: { prefs.splitDoublePage },
                    set: {
                        prefs.splitDoublePage = $0
                        totalPages = max(1, slicePaths.count)
                    }
                ))
            }
            Toggle("읽는 동안 화면 켜짐 유지", isOn: Binding(
                get: { AppSettings.shared.keepScreenOn },
                set: { AppSettings.shared.keepScreenOn = $0; UIApplication.shared.isIdleTimerDisabled = $0 }
            ))
        }
        .padding(18)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .padding()
    }

    private func setup() {
        let b = AppDatabase.shared.getBook(bookId)
        book = b
        if b?.isPdf == true, let pdfURL = BookStore.shared.originalURL(for: bookId), let doc = PDFDocument(url: pdfURL) {
            pdfDoc = doc
            totalPages = max(1, doc.pageCount)
        } else {
            comicPkg = BookStore.shared.loadComicPackage(bookId: bookId)
            totalPages = max(1, slicePaths.count)
        }
        currentPage = min(max(0, b?.spineIndex ?? 0), max(0, totalPages - 1))
        if AppSettings.shared.keepScreenOn { UIApplication.shared.isIdleTimerDisabled = true }
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            if Date().timeIntervalSince(lastActive) < 180 {
                let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"
                AppDatabase.shared.addReadingSeconds(day: df.string(from: Date()), bookId: bookId, add: 5)
            }
        }
    }

    private func cleanup() {
        timer?.invalidate()
        timer = nil
        UIApplication.shared.isIdleTimerDisabled = false
        savePosition(page: currentPage)
    }

    private func savePosition(page: Int) {
        let prog = Float(page + 1) / Float(max(1, totalPages))
        AppDatabase.shared.savePosition(bookId: bookId, spineIndex: page, fraction: 0, progress: min(1, prog))
        if page + 1 >= totalPages {
            AppDatabase.shared.setFinished(bookId: bookId, finishedAt: Int64(Date().timeIntervalSince1970 * 1000))
        }
    }

    private func toggleBookmark() {
        let bm = BookmarkEntity(
            id: UUID().uuidString,
            bookId: bookId,
            spineIndex: currentPage,
            fraction: 0,
            snippet: "\(currentPage + 1)쪽",
            createdAt: Int64(Date().timeIntervalSince1970 * 1000)
        )
        AppDatabase.shared.upsertBookmark(bm)
        toastMsg = "책갈피 추가됨 (\(currentPage + 1)쪽)"
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { toastMsg = nil }
    }
}

private struct ComicImageCell: View {
    let bookId: String
    let relPath: String
    let half: Int?

    var body: some View {
        if let img = loadSlicedImage(bookId: bookId, relPath: relPath, half: half) {
            Image(uiImage: img)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity)
        }
    }
}

private struct ZoomableComicPage: View {
    let bookId: String
    let relPath: String
    let half: Int?
    @State private var scale: CGFloat = 1

    var body: some View {
        GeometryReader { geo in
            if let img = loadSlicedImage(bookId: bookId, relPath: relPath, half: half) {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .scaleEffect(scale)
                    .gesture(MagnificationGesture().onChanged { scale = max(1, min(4, $0)) })
                    .onTapGesture(count: 2) {
                        withAnimation { scale = scale > 1 ? 1 : 2 }
                    }
            }
        }
    }
}

private func loadSlicedImage(bookId: String, relPath: String, half: Int?) -> UIImage? {
    let url = BookStore.shared.contentDir(for: bookId).appendingPathComponent(relPath)
    guard let img = UIImage(contentsOfFile: url.path) else { return nil }
    guard let half, let cg = img.cgImage else { return img }
    let w = cg.width
    let h = cg.height
    let rect = CGRect(x: half == 0 ? 0 : w / 2, y: 0, width: w / 2, height: h)
    return cg.cropping(to: rect).map { UIImage(cgImage: $0, scale: img.scale, orientation: img.imageOrientation) } ?? img
}

private struct PdfKitRepresentable: UIViewRepresentable {
    let document: PDFDocument
    @Binding var currentPage: Int
    let horizontal: Bool
    let rtl: Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.document = document
        view.autoScales = true
        view.backgroundColor = .black
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.pageChanged(_:)), name: .PDFViewPageChanged, object: view)
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        uiView.displayMode = horizontal ? .singlePage : .singlePageContinuous
        uiView.displayDirection = horizontal ? .horizontal : .vertical
        uiView.displaysRTL = rtl
        if let target = document.page(at: currentPage), uiView.currentPage != target {
            uiView.go(to: target)
        }
    }

    class Coordinator: NSObject {
        var parent: PdfKitRepresentable
        init(_ parent: PdfKitRepresentable) { self.parent = parent }
        @objc func pageChanged(_ note: Notification) {
            guard let pv = note.object as? PDFView,
                  let cur = pv.currentPage,
                  let idx = pv.document?.index(for: cur) else { return }
            DispatchQueue.main.async {
                if self.parent.currentPage != idx {
                    self.parent.currentPage = idx
                }
            }
        }
    }
}
