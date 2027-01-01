import PDFKit
import SwiftUI
import UIKit

struct ComicPdfReaderView: View {
    let bookId: String
    var streamTarget: BookOasisStreamTarget? = nil
    var onOpenNextBook: ((BookEntity) -> Void)? = nil
    var onOpenNextStream: ((BookOasisStreamTarget) -> Void)? = nil
    var onClose: (() -> Void)?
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
    @State private var streamError: String?
    @State private var streamPdfTempURL: URL?
    @State private var pdfProgressText: String = "불러오는 중..."

    @State private var lastActive = Date()
    @State private var timer: Timer?
    @State private var resolvedBookId: String?
    @State private var nextVolumeCandidate: NextVolumeCandidate?
    @State private var isLoadingNextVolume = false
    @State private var didPrefetchNext = false

    private var effectiveBookId: String {
        resolvedBookId ?? bookId
    }

    init(
        bookId: String,
        onOpenNextBook: ((BookEntity) -> Void)? = nil,
        onOpenNextStream: ((BookOasisStreamTarget) -> Void)? = nil,
        onClose: (() -> Void)? = nil
    ) {
        self.bookId = bookId
        self.streamTarget = nil
        self.onOpenNextBook = onOpenNextBook
        self.onOpenNextStream = onOpenNextStream
        self.onClose = onClose
        _prefs = State(initialValue: BookReaderPrefs(bookId: bookId))
    }

    init(
        streamTarget: BookOasisStreamTarget,
        onOpenNextBook: ((BookEntity) -> Void)? = nil,
        onOpenNextStream: ((BookOasisStreamTarget) -> Void)? = nil,
        onClose: (() -> Void)? = nil
    ) {
        self.bookId = streamTarget.id
        self.streamTarget = streamTarget
        self.onOpenNextBook = onOpenNextBook
        self.onOpenNextStream = onOpenNextStream
        self.onClose = onClose
        _prefs = State(initialValue: BookReaderPrefs(bookId: streamTarget.id))
    }

    private var isPdfMode: Bool {
        book?.isPdf == true || streamTarget?.book.fileFormat.lowercased() == "pdf"
    }

    private var displayTitle: String {
        streamTarget?.book.displayTitle ?? book?.title ?? ""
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

            if isPdfMode, let pdfDoc {
                GeometryReader { geo in
                    PdfKitRepresentable(
                        document: pdfDoc,
                        currentPage: $currentPage,
                        horizontal: prefs.comicMode != .webtoon,
                        rtl: prefs.comicMode == .rtl,
                        twoUp: prefs.comicMode != .webtoon && geo.size.width > geo.size.height
                    )
                }
                .ignoresSafeArea()
                .onTapGesture {
                    withAnimation { showBars.toggle() }
                }
            } else if comicPkg != nil || (streamTarget != nil && !isPdfMode) {
                comicContent
            } else if let streamError {
                VStack(spacing: 12) {
                    Text(streamError)
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                    Button("닫기") {
                        if let onClose { onClose() } else { dismiss() }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding()
            } else {
                VStack(spacing: 14) {
                    ProgressView()
                        .tint(.white)
                    Text(pdfProgressText)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                    Button("닫기") {
                        if let onClose { onClose() } else { dismiss() }
                    }
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.8))
                    .padding(.top, 6)
                }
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

            if let cand = nextVolumeCandidate, !showAa, (showBars || currentPage >= max(0, totalPages - 1)) {
                VStack {
                    Spacer()
                    Button {
                        openNextVolume(cand)
                    } label: {
                        HStack(spacing: 8) {
                            if isLoadingNextVolume {
                                ProgressView().tint(.white).controlSize(.small)
                            } else {
                                Image(systemName: cand.isLocal ? "forward.end.fill" : (cand.isStream ? "play.circle.fill" : "arrow.down.circle.fill"))
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text("다음 권")
                                    .font(.caption.weight(.bold))
                                Text(cand.title)
                                    .font(.caption2)
                                    .lineLimit(1)
                                    .opacity(0.85)
                            }
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.black.opacity(0.84), in: Capsule())
                        .overlay(Capsule().stroke(Color.white.opacity(0.24), lineWidth: 1))
                        .shadow(color: .black.opacity(0.35), radius: 10, y: 3)
                    }
                    .disabled(isLoadingNextVolume)
                    .padding(.bottom, showBars ? 104 : 28)
                }
                .transition(.opacity)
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
        .persistentSystemOverlays(AppSettings.shared.hideStatusBar && !showBars ? .hidden : .automatic)
        .onAppear { setup() }
        .onDisappear { cleanup() }
        .onChange(of: currentPage) { _, newVal in
            lastActive = Date()
            savePosition(page: newVal)
            if !didPrefetchNext && totalPages > 1 && Float(newVal + 1) / Float(totalPages) >= 0.85 {
                didPrefetchNext = true
                NextVolumeService.shared.prefetchIfNeeded(nextVolumeCandidate)
            }
        }
        .sheet(isPresented: $showBookmarks) {
            NavigationStack {
                List {
                    ForEach(AppDatabase.shared.bookmarks(for: effectiveBookId)) { bm in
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
        if let target = streamTarget {
            let count = max(1, totalPages)
            if prefs.comicMode == .webtoon {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(0..<count, id: \.self) { idx in
                                StreamComicImageCell(target: target, page: idx)
                                    .id(idx)
                                    .onAppear {
                                        if abs(currentPage - idx) <= 2 || idx > currentPage {
                                            currentPage = idx
                                        }
                                        BookOasisStreamPageCache.shared.prefetch(target: target, from: idx + 1, count: 2, total: count)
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
                    ForEach(0..<count, id: \.self) { idx in
                        ZoomableStreamComicPage(target: target, page: idx) { xRatio in
                            if xRatio < 0.28 {
                                let next = prefs.comicMode == .rtl ? idx + 1 : idx - 1
                                if (0..<count).contains(next) {
                                    withAnimation(.easeOut(duration: 0.22)) { currentPage = next }
                                }
                            } else if xRatio > 0.72 {
                                let next = prefs.comicMode == .rtl ? idx - 1 : idx + 1
                                if (0..<count).contains(next) {
                                    withAnimation(.easeOut(duration: 0.22)) { currentPage = next }
                                }
                            } else {
                                withAnimation { showBars.toggle() }
                            }
                        }
                        .onAppear {
                            BookOasisStreamPageCache.shared.prefetch(target: target, from: idx + 1, count: 2, total: count)
                        }
                        .tag(idx)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .environment(\.layoutDirection, prefs.comicMode == .rtl ? .rightToLeft : .leftToRight)
            }
        } else {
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
                        ZoomableComicPage(bookId: bookId, relPath: item.path, half: item.half) { xRatio in
                            if xRatio < 0.28 {
                                let next = prefs.comicMode == .rtl ? idx + 1 : idx - 1
                                if (0..<slices.count).contains(next) {
                                    withAnimation(.easeOut(duration: 0.22)) { currentPage = next }
                                }
                            } else if xRatio > 0.72 {
                                let next = prefs.comicMode == .rtl ? idx - 1 : idx + 1
                                if (0..<slices.count).contains(next) {
                                    withAnimation(.easeOut(duration: 0.22)) { currentPage = next }
                                }
                            } else {
                                withAnimation { showBars.toggle() }
                            }
                        }
                        .tag(idx)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .environment(\.layoutDirection, prefs.comicMode == .rtl ? .rightToLeft : .leftToRight)
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 4) {
            Button {
                AppSettings.shared.lastOpenBookId = nil
                cleanup()
                if let onClose { onClose() } else { dismiss() }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.headline)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("닫기")
            Text(displayTitle)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Spacer()
            Button {
                toggleBookmark()
            } label: {
                Image(systemName: "bookmark")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("책갈피 추가")
            Button {
                showBookmarks = true
            } label: {
                Image(systemName: "list.bullet")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("책갈피 목록")
            Button {
                withAnimation {
                    showBars = false
                    showAa = true
                }
            } label: {
                Text("Aa").font(.headline.bold())
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("보기 설정")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(.ultraThinMaterial.opacity(0.95))
        .background(Color.black.opacity(0.55))
        .environment(\.colorScheme, .dark)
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
            .foregroundStyle(.white.opacity(0.85))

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
        .background(.ultraThinMaterial.opacity(0.95))
        .background(Color.black.opacity(0.55))
        .environment(\.colorScheme, .dark)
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
            Toggle("상태바 숨기기 (전체 화면)", isOn: Binding(
                get: { AppSettings.shared.hideStatusBar },
                set: { AppSettings.shared.hideStatusBar = $0 }
            ))
        }
        .padding(18)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
        .padding()
    }

    private func setup() {
        if AppSettings.shared.keepScreenOn { UIApplication.shared.isIdleTimerDisabled = true }
        if let target = streamTarget {
            let oid = BookOasisSyncHelper.opdsId(serverId: target.server.id, dbType: target.dbType, bookId: target.book.id)
            if let localBook = AppDatabase.shared.findBookBySource(opdsId: oid, sourceUrl: nil) {
                resolvedBookId = localBook.id
                AppSettings.shared.lastOpenBookId = localBook.id
                startReadingTimer(for: localBook.id)
            }
            totalPages = max(1, target.book.totalPages)
            currentPage = min(max(0, target.book.pagesRead), max(0, totalPages - 1))
            if target.book.fileFormat.lowercased() == "pdf" {
                Task {
                    do {
                        let tmpURL = try await BookOasisWeb.of(server: target.server).streamPdfToTemp(dbType: target.dbType, bookId: target.book.id) { rec, tot in
                            let mb = Double(rec) / (1024 * 1024)
                            let msg: String
                            if tot > 0 {
                                let totMb = Double(tot) / (1024 * 1024)
                                let pct = Int(min(100, (Double(rec) / Double(tot)) * 100))
                                msg = String(format: "PDF 불러오는 중... %d%% (%.1f / %.1f MB)", pct, mb, totMb)
                            } else {
                                msg = String(format: "PDF 불러오는 중... %.1f MB", mb)
                            }
                            Task { @MainActor in self.pdfProgressText = msg }
                        }
                        if let doc = PDFDocument(url: tmpURL) {
                            await MainActor.run {
                                self.streamPdfTempURL = tmpURL
                                self.pdfDoc = doc
                                self.totalPages = max(1, doc.pageCount)
                                self.currentPage = min(max(0, self.currentPage), max(0, self.totalPages - 1))
                            }
                        } else {
                            try? FileManager.default.removeItem(at: tmpURL)
                            await MainActor.run { self.streamError = "PDF 문서를 열 수 없습니다." }
                        }
                    } catch {
                        await MainActor.run { self.streamError = "PDF 불러오기 실패: \(error.localizedDescription)" }
                    }
                }
            }
            Task {
                if target.book.totalPages <= 0,
                   let info = try? await BookOasisWeb.of(server: target.server).readerInfo(dbType: target.dbType, bookId: target.book.id),
                   info.totalPages > 0 {
                    await MainActor.run {
                        self.totalPages = info.totalPages
                        if info.pagesRead > 0 {
                            self.currentPage = min(max(0, info.pagesRead), max(0, info.totalPages - 1))
                        }
                    }
                }
                if let st = try? await BookOasisWeb.of(server: target.server).getProgressState(dbType: target.dbType, bookId: target.book.id),
                   st.pageIdx > 0 {
                    await MainActor.run {
                        if st.totalPages > 0 { totalPages = max(totalPages, st.totalPages) }
                        currentPage = min(max(0, st.pageIdx), max(0, totalPages - 1))
                    }
                }
                let nextCand = await NextVolumeService.shared.findNext(for: target)
                await MainActor.run { self.nextVolumeCandidate = nextCand }
            }
            return
        }

        AppSettings.shared.lastOpenBookId = bookId
        let b = AppDatabase.shared.getBook(bookId)
        book = b
        if b?.isPdf == true {
            if let pdfURL = BookStore.shared.originalURL(for: bookId), let doc = PDFDocument(url: pdfURL) {
                pdfDoc = doc
                totalPages = max(1, doc.pageCount)
            } else {
                streamError = "PDF 파일을 열 수 없습니다."
            }
        } else {
            comicPkg = BookStore.shared.loadComicPackage(bookId: bookId)
            if comicPkg == nil {
                streamError = "만화 파일을 열 수 없습니다."
            }
            totalPages = max(1, slicePaths.count)
        }
        currentPage = min(max(0, b?.spineIndex ?? 0), max(0, totalPages - 1))
        startReadingTimer(for: bookId)
        if let b {
            Task {
                let nextCand = await NextVolumeService.shared.findNext(for: b)
                await MainActor.run { self.nextVolumeCandidate = nextCand }
            }
        }
        if let bo = BookOasisSyncHelper.parse(b?.opdsId),
           let srv = ServerSettings.shared.get(bo.serverId) {
            Task {
                if let st = try? await BookOasisWeb.of(server: srv).getProgressState(dbType: bo.dbType, bookId: bo.bookId),
                   st.pageIdx > 0,
                   abs(st.progress - (b?.progress ?? 0)) > 0.02 {
                    await MainActor.run {
                        currentPage = min(max(0, st.pageIdx), max(0, totalPages - 1))
                        toastMsg = "북오아시스 위치(\(currentPage + 1)쪽)로 이동했습니다"
                    }
                }
            }
        }
    }

    private func openNextVolume(_ cand: NextVolumeCandidate) {
        guard !isLoadingNextVolume else { return }
        isLoadingNextVolume = true
        Task {
            do {
                let target = try await NextVolumeService.shared.prepare(cand)
                await MainActor.run {
                    isLoadingNextVolume = false
                    switch target {
                    case .local(let nextBook):
                        if let onOpenNextBook {
                            onOpenNextBook(nextBook)
                        } else {
                            if let onClose { onClose() } else { dismiss() }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                DownloadManager.shared.signalOpenBook(nextBook.id)
                            }
                        }
                    case .bookOasisStream(let nextStream):
                        if let onOpenNextStream {
                            onOpenNextStream(nextStream)
                        } else if let oid = AppDatabase.shared.findBookBySource(
                            opdsId: BookOasisSyncHelper.opdsId(serverId: nextStream.server.id, dbType: nextStream.dbType, bookId: nextStream.book.id),
                            sourceUrl: nil
                        ) {
                            if let onOpenNextBook {
                                onOpenNextBook(oid)
                            } else {
                                if let onClose { onClose() } else { dismiss() }
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                    DownloadManager.shared.signalOpenBook(oid.id)
                                }
                            }
                        }
                    }
                }
            } catch {
                await MainActor.run {
                    isLoadingNextVolume = false
                    toastMsg = "다음 권 열기 실패: \(error.localizedDescription)"
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                        toastMsg = nil
                    }
                }
            }
        }
    }

    private func cleanup() {
        timer?.invalidate()
        timer = nil
        UIApplication.shared.isIdleTimerDisabled = false
        savePosition(page: currentPage)
        if let tmp = streamPdfTempURL {
            try? FileManager.default.removeItem(at: tmp)
            streamPdfTempURL = nil
        }
        if let target = streamTarget {
            let page = currentPage
            let tot = max(1, totalPages)
            Task {
                await BookOasisWeb.of(server: target.server).saveProgress(
                    dbType: target.dbType,
                    bookId: target.book.id,
                    pageIdx: page,
                    totalPages: tot,
                    flush: true
                )
            }
            return
        }
        if let bo = BookOasisSyncHelper.parse(book?.opdsId),
           let srv = ServerSettings.shared.get(bo.serverId) {
            let page = currentPage
            let tot = max(1, totalPages)
            Task {
                await BookOasisWeb.of(server: srv).saveProgress(
                    dbType: bo.dbType,
                    bookId: bo.bookId,
                    pageIdx: page,
                    totalPages: tot,
                    flush: true
                )
            }
        }
    }

    private static let saveQueue = DispatchQueue(label: "og.comic.savepos", qos: .utility)

    private func savePosition(page: Int) {
        if let target = streamTarget {
            let tot = max(1, totalPages)
            let oid = BookOasisSyncHelper.opdsId(serverId: target.server.id, dbType: target.dbType, bookId: target.book.id)
            let prog = min(1, Float(page + 1) / Float(tot))
            if let localBook = AppDatabase.shared.findBookBySource(opdsId: oid, sourceUrl: nil) {
                let id = localBook.id
                Self.saveQueue.async {
                    AppDatabase.shared.savePosition(bookId: id, spineIndex: page, fraction: 0, progress: prog)
                }
            }
            Task {
                await BookOasisWeb.of(server: target.server).saveProgress(
                    dbType: target.dbType,
                    bookId: target.book.id,
                    pageIdx: page,
                    totalPages: tot,
                    flush: false
                )
            }
            return
        }
        let prog = Float(page + 1) / Float(max(1, totalPages))
        let id = bookId
        let isLast = page + 1 >= totalPages
        Self.saveQueue.async {
            AppDatabase.shared.savePosition(bookId: id, spineIndex: page, fraction: 0, progress: min(1, prog))
            if isLast {
                AppDatabase.shared.setFinished(bookId: id, finishedAt: Int64(Date().timeIntervalSince1970 * 1000))
            }
        }
    }

    private func startReadingTimer(for id: String) {
        timer?.invalidate()
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            if Date().timeIntervalSince(lastActive) < 180 {
                AppDatabase.shared.addReadingSeconds(day: df.string(from: Date()), bookId: id, add: 5)
            }
        }
    }

    private func toggleBookmark() {
        let bm = BookmarkEntity(
            id: UUID().uuidString,
            bookId: effectiveBookId,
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

private struct ZoomableComicPage: UIViewRepresentable {
    let bookId: String
    let relPath: String
    let half: Int?
    let onSingleTap: (CGFloat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onSingleTap: onSingleTap) }

    func makeUIView(context: Context) -> UIScrollView {
        let sv = UIScrollView()
        sv.backgroundColor = .black
        sv.minimumZoomScale = 1.0
        sv.maximumZoomScale = 4.0
        sv.showsVerticalScrollIndicator = false
        sv.showsHorizontalScrollIndicator = false
        sv.bouncesZoom = true
        sv.delegate = context.coordinator

        let iv = UIImageView(frame: sv.bounds)
        iv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        iv.contentMode = .scaleAspectFit
        iv.isUserInteractionEnabled = true
        sv.addSubview(iv)
        context.coordinator.imageView = iv
        context.coordinator.scrollView = sv

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        sv.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        sv.addGestureRecognizer(singleTap)

        return sv
    }

    func updateUIView(_ uiView: UIScrollView, context: Context) {
        context.coordinator.onSingleTap = onSingleTap
        let key = "\(bookId)|\(relPath)|\(half ?? -1)"
        if context.coordinator.loadedKey != key {
            context.coordinator.loadedKey = key
            context.coordinator.imageView?.image = loadSlicedImage(bookId: bookId, relPath: relPath, half: half)
            uiView.zoomScale = 1.0
        }
        if let iv = context.coordinator.imageView, iv.frame.size != uiView.bounds.size, uiView.bounds.size.width > 0 {
            iv.frame = uiView.bounds
            uiView.contentSize = uiView.bounds.size
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var onSingleTap: (CGFloat) -> Void
        weak var imageView: UIImageView?
        weak var scrollView: UIScrollView?
        var loadedKey: String = ""

        init(onSingleTap: @escaping (CGFloat) -> Void) {
            self.onSingleTap = onSingleTap
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            imageView
        }

        @objc func handleDoubleTap(_ gr: UITapGestureRecognizer) {
            guard let sv = scrollView else { return }
            if sv.zoomScale > 1.05 {
                sv.setZoomScale(1.0, animated: true)
            } else {
                let pt = gr.location(in: imageView)
                let w = sv.bounds.width / 2.2
                let h = sv.bounds.height / 2.2
                let rect = CGRect(x: pt.x - w / 2, y: pt.y - h / 2, width: w, height: h)
                sv.zoom(to: rect, animated: true)
            }
        }

        @objc func handleSingleTap(_ gr: UITapGestureRecognizer) {
            guard let sv = scrollView, sv.bounds.width > 0 else { return }
            let pt = gr.location(in: sv)
            onSingleTap(pt.x / sv.bounds.width)
        }
    }
}

private final class LocalComicImageCache {
    static let shared = LocalComicImageCache()
    private let cache = NSCache<NSString, UIImage>()

    private init() {
        cache.countLimit = 40
    }

    func image(for key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    func set(_ image: UIImage, for key: String) {
        cache.setObject(image, forKey: key as NSString)
    }
}

private func loadSlicedImage(bookId: String, relPath: String, half: Int?) -> UIImage? {
    let key = "\(bookId)|\(relPath)|\(half ?? -1)" as String
    if let hit = LocalComicImageCache.shared.image(for: key) { return hit }
    let url = BookStore.shared.contentDir(for: bookId).appendingPathComponent(relPath)
    guard let img = UIImage(contentsOfFile: url.path) else { return nil }
    let result: UIImage
    if let half, let cg = img.cgImage {
        let w = cg.width
        let h = cg.height
        let rect = CGRect(x: half == 0 ? 0 : w / 2, y: 0, width: w / 2, height: h)
        result = cg.cropping(to: rect).map { UIImage(cgImage: $0, scale: img.scale, orientation: img.imageOrientation) } ?? img
    } else {
        result = img
    }
    LocalComicImageCache.shared.set(result, for: key)
    return result
}

private struct PdfKitRepresentable: UIViewRepresentable {
    let document: PDFDocument
    @Binding var currentPage: Int
    let horizontal: Bool
    let rtl: Bool
    let twoUp: Bool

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
        if horizontal {
            uiView.displayMode = twoUp ? .twoUp : .singlePage
            uiView.displayDirection = .horizontal
            uiView.usePageViewController(true, withViewOptions: nil)
        } else {
            uiView.usePageViewController(false, withViewOptions: nil)
            uiView.displayMode = .singlePageContinuous
            uiView.displayDirection = .vertical
        }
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

final class BookOasisStreamPageCache {
    static let shared = BookOasisStreamPageCache()
    private let cache = NSCache<NSString, UIImage>()
    private var inFlight: Set<String> = []
    private let lock = NSLock()

    private init() {
        cache.countLimit = 60
    }

    func key(target: BookOasisStreamTarget, page: Int) -> String {
        "\(target.id)|\(page)"
    }

    func image(for key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    func load(target: BookOasisStreamTarget, page: Int) async -> UIImage? {
        let k = key(target: target, page: page)
        if let hit = cache.object(forKey: k as NSString) { return hit }
        let web = BookOasisWeb.of(server: target.server)
        if let data = try? await web.streamComicPageData(dbType: target.dbType, bookId: target.book.id, page: page),
           let img = UIImage(data: data) {
            cache.setObject(img, forKey: k as NSString)
            return img
        }
        return nil
    }

    private func beginInFlight(_ k: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if inFlight.contains(k) { return false }
        inFlight.insert(k)
        return true
    }

    private func endInFlight(_ k: String) {
        lock.lock()
        inFlight.remove(k)
        lock.unlock()
    }

    func prefetch(target: BookOasisStreamTarget, from: Int, count: Int, total: Int) {
        for p in from..<min(total, from + count) where p >= 0 {
            let k = key(target: target, page: p)
            if cache.object(forKey: k as NSString) != nil { continue }
            guard beginInFlight(k) else { continue }
            Task {
                _ = await load(target: target, page: p)
                endInFlight(k)
            }
        }
    }
}

private struct StreamComicImageCell: View {
    let target: BookOasisStreamTarget
    let page: Int
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
            } else {
                ZStack {
                    Color.black
                    ProgressView().tint(.white)
                }
                .frame(height: 360)
            }
        }
        .task(id: "\(target.id)|\(page)") {
            image = await BookOasisStreamPageCache.shared.load(target: target, page: page)
        }
    }
}

private struct ZoomableStreamComicPage: UIViewRepresentable {
    let target: BookOasisStreamTarget
    let page: Int
    let onSingleTap: (CGFloat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onSingleTap: onSingleTap) }

    func makeUIView(context: Context) -> UIScrollView {
        let sv = UIScrollView()
        sv.backgroundColor = .black
        sv.minimumZoomScale = 1.0
        sv.maximumZoomScale = 4.0
        sv.showsVerticalScrollIndicator = false
        sv.showsHorizontalScrollIndicator = false
        sv.bouncesZoom = true
        sv.delegate = context.coordinator

        let iv = UIImageView(frame: sv.bounds)
        iv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        iv.contentMode = .scaleAspectFit
        iv.isUserInteractionEnabled = true
        sv.addSubview(iv)
        context.coordinator.imageView = iv
        context.coordinator.scrollView = sv

        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.color = .white
        spinner.hidesWhenStopped = true
        spinner.translatesAutoresizingMaskIntoConstraints = false
        sv.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: sv.frameLayoutGuide.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: sv.frameLayoutGuide.centerYAnchor)
        ])
        context.coordinator.spinner = spinner

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        sv.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        sv.addGestureRecognizer(singleTap)

        return sv
    }

    func updateUIView(_ uiView: UIScrollView, context: Context) {
        context.coordinator.onSingleTap = onSingleTap
        let key = BookOasisStreamPageCache.shared.key(target: target, page: page)
        if context.coordinator.loadedKey != key {
            context.coordinator.loadedKey = key
            uiView.zoomScale = 1.0
            if let cached = BookOasisStreamPageCache.shared.image(for: key) {
                context.coordinator.imageView?.image = cached
                context.coordinator.spinner?.stopAnimating()
            } else {
                context.coordinator.imageView?.image = nil
                context.coordinator.spinner?.startAnimating()
                let t = target
                let p = page
                Task {
                    let img = await BookOasisStreamPageCache.shared.load(target: t, page: p)
                    await MainActor.run {
                        if context.coordinator.loadedKey == key {
                            context.coordinator.imageView?.image = img
                            context.coordinator.spinner?.stopAnimating()
                        }
                    }
                }
            }
        }
        if let iv = context.coordinator.imageView, iv.frame.size != uiView.bounds.size, uiView.bounds.size.width > 0 {
            iv.frame = uiView.bounds
            uiView.contentSize = uiView.bounds.size
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var onSingleTap: (CGFloat) -> Void
        weak var imageView: UIImageView?
        weak var scrollView: UIScrollView?
        weak var spinner: UIActivityIndicatorView?
        var loadedKey: String = ""

        init(onSingleTap: @escaping (CGFloat) -> Void) {
            self.onSingleTap = onSingleTap
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            imageView
        }

        @objc func handleDoubleTap(_ gr: UITapGestureRecognizer) {
            guard let sv = scrollView else { return }
            if sv.zoomScale > 1.05 {
                sv.setZoomScale(1.0, animated: true)
            } else {
                let pt = gr.location(in: imageView)
                let w = sv.bounds.width / 2.2
                let h = sv.bounds.height / 2.2
                sv.zoom(to: CGRect(x: pt.x - w / 2, y: pt.y - h / 2, width: w, height: h), animated: true)
            }
        }

        @objc func handleSingleTap(_ gr: UITapGestureRecognizer) {
            guard let sv = scrollView else { return }
            let x = gr.location(in: sv).x
            onSingleTap(x / max(1, sv.bounds.width))
        }
    }
}
