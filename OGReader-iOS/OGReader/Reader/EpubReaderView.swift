import PDFKit
import SwiftUI
#if canImport(Translation)
import Translation
#endif
import UIKit
import UniformTypeIdentifiers

struct EpubReaderView: View {
    let bookId: String
    var initialSpineIndex: Int? = nil
    var initialHighlightId: String? = nil
    var onOpenNextVolume: ((BookEntity) -> Void)?
    var onClose: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    @State private var book: BookEntity?
    @State private var pkg: EpubPackage?
    @State private var prefs: BookReaderPrefs

    @State private var spineIndex = 0
    @State private var chapterFraction: Float = 0
    @State private var currentPage = 1
    @State private var totalPages = 1
    @State private var anchorId: String?
    @State private var focusHighlightId: String?
    @State private var findQuery: String?
    @State private var findNth = 0
    @State private var jumpBackStack: [(spine: Int, fraction: Float)] = []

    @State private var htmlContent = ""
    @State private var baseURL: URL?
    @State private var loadToken = UUID().uuidString

    @State private var showBars = false
    @State private var activeSheet: ReaderSheet?
    @State private var showAaPanel = false
    @State private var aaTab = 0
    @State private var showFontImporter = false

    @State private var lookupText: String?
    @State private var dictionaryTerm: String?
    @State private var translateSelectionText: String = ""
    @State private var showSystemTranslate = false
    @State private var shareSelectionText: String?
    @State private var editingHighlight: HighlightEntity?
    @State private var viewingImageURL: String?
    @State private var toastMsg: String?

    // AI Translation State
    @State private var translationMap: [String: String]?
    @State private var isTranslating = false
    @State private var translateProgressText = ""

    // AI Summary / Story / Q&A
    @State private var summaryText = ""
    @State private var storyText = ""
    @State private var qaTurns: [BookQuestionTurn] = []
    @State private var qaInput = ""
    @State private var aiBusy = false
    @State private var aiError: String?

    // Search
    @State private var searchQuery = ""
    @State private var isSearchingBook = false
    @State private var searchResults: [(spine: Int, chapterTitle: String, snippet: String, nth: Int)] = []

    // Reading Time
    @State private var lastActiveTime = Date()
    @State private var timeTimer: Timer?
    @State private var lastEdgeTime = Date.distantPast
    @State private var preloadGen = 0
    @State private var nextVolumeCandidate: NextVolumeCandidate?
    @State private var isLoadingNextVolume = false
    @State private var didPrefetchNext = false

    @StateObject private var bridge = ReaderWebBridgeController()

    enum ReaderSheet: Identifiable {
        case menu, tts, aiSummary, aiStory, aiQuestion, pronDict
        var id: Int { hashValue }
    }

    init(bookId: String, initialSpineIndex: Int? = nil, initialHighlightId: String? = nil, onOpenNextVolume: ((BookEntity) -> Void)? = nil, onClose: (() -> Void)? = nil) {
        self.bookId = bookId
        self.initialSpineIndex = initialSpineIndex
        self.initialHighlightId = initialHighlightId
        self.onOpenNextVolume = onOpenNextVolume
        self.onClose = onClose
        _prefs = State(initialValue: BookReaderPrefs(bookId: bookId))
    }

    private var resolvedTheme: ReaderTheme {
        if let appTheme = AppSettings.shared.themeMode.readerTheme, prefs.theme == .auto {
            return appTheme
        }
        return prefs.theme.resolved(appDark: colorScheme == .dark)
    }

    private var currentChapterTitle: String {
        guard let pkg, spineIndex < pkg.spine.count else { return "" }
        let path = pkg.spine[spineIndex].path
        return pkg.toc.first(where: { $0.path == path })?.title ?? "제 \(spineIndex + 1)장"
    }

    var body: some View {
        ZStack {
            resolvedTheme.bgColor.ignoresSafeArea()

            if pkg != nil {
                ReaderWebView(
                    html: htmlContent,
                    baseURL: baseURL,
                    loadToken: loadToken,
                    turnStyle: prefs.turnStyle,
                    controller: bridge
                )
                .ignoresSafeArea()
            } else {
                ProgressView("책 여는 중...")
            }

            // Corner Bookmark Tap Target
            VStack {
                HStack {
                    Spacer()
                    Button {
                        toggleCornerBookmark()
                    } label: {
                        Image(systemName: hasBookmarkHere ? "bookmark.fill" : "bookmark")
                            .font(.callout)
                            .foregroundStyle(hasBookmarkHere ? resolvedTheme.accentColor : resolvedTheme.mutedColor.opacity(0.45))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(hasBookmarkHere ? "책갈피 해제" : "책갈피 추가")
                }
                Spacer()
            }
            .padding(.top, AppSettings.shared.hideStatusBar ? 14 : 46)
            .padding(.trailing, 4)
            .ignoresSafeArea()

            // Read-Aloud Mini Bar
            if ReadAloudEngine.shared.isActive {
                VStack {
                    Spacer()
                    ReadAloudOverlayBar(theme: resolvedTheme) {
                        activeSheet = .tts
                    }
                    .padding(.bottom, showBars ? 88 : 16)
                }
            }

            // Top & Bottom Chrome
            if showBars {
                VStack(spacing: 0) {
                    topBar
                    Spacer()
                    bottomBar
                }
                .transition(.opacity)
            }

            // Aa Settings Bottom Card
            if showAaPanel {
                VStack {
                    Spacer()
                    aaCard
                }
                .background(Color.black.opacity(0.25).ignoresSafeArea().onTapGesture {
                    withAnimation { showAaPanel = false }
                })
                .transition(.move(edge: .bottom))
            }

            // Jump Back Pill (after footnote / internal link jump)
            if let prevLoc = jumpBackStack.last, !showBars, !showAaPanel {
                VStack {
                    Spacer()
                    HStack {
                        Button {
                            _ = jumpBackStack.popLast()
                            loadChapter(prevLoc.spine, start: prevLoc.fraction)
                        } label: {
                            Label("원래 위치로", systemImage: "arrow.uturn.backward")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(resolvedTheme.fgColor)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(resolvedTheme.bgColor.opacity(0.95), in: Capsule())
                                .overlay(Capsule().stroke(resolvedTheme.ruleColor, lineWidth: 1))
                                .shadow(color: .black.opacity(0.16), radius: 6, y: 2)
                        }
                        Spacer()
                    }
                    .padding(.leading, 16)
                    .padding(.bottom, ReadAloudEngine.shared.isActive ? 78 : 26)
                }
                .transition(.opacity)
            }

            // Next Volume Floating Pill
            if let cand = nextVolumeCandidate,
               let pkg,
               spineIndex >= max(0, pkg.spine.count - 1),
               !showAaPanel,
               (showBars || chapterFraction >= 0.85) {
                VStack {
                    Spacer()
                    Button {
                        openNextVolume(cand)
                    } label: {
                        HStack(spacing: 8) {
                            if isLoadingNextVolume {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: cand.isLocal ? "forward.end.fill" : "arrow.down.circle.fill")
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text("다음 권")
                                    .font(.caption.weight(.bold))
                                Text(cand.title)
                                    .font(.caption2)
                                    .lineLimit(1)
                                    .opacity(0.8)
                            }
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(resolvedTheme.fgColor)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(resolvedTheme.bgColor.opacity(0.96), in: Capsule())
                        .overlay(Capsule().stroke(resolvedTheme.ruleColor, lineWidth: 1))
                        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                    }
                    .disabled(isLoadingNextVolume)
                    .padding(.bottom, showBars ? 92 : (ReadAloudEngine.shared.isActive ? 78 : 28))
                }
                .transition(.opacity)
            }

            // Toast
            if let toastMsg {
                VStack {
                    Spacer()
                    Text(toastMsg)
                        .font(.footnote.weight(.medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 100)
                }
            }
        }
        .statusBarHidden(AppSettings.shared.hideStatusBar && !showBars)
        .persistentSystemOverlays(AppSettings.shared.hideStatusBar && !showBars ? .hidden : .automatic)
        .onAppear { setupReader() }
        .onDisappear { cleanupReader() }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active {
                bridge.cancelActiveDrag()
            } else if pkg != nil {
                bridge.cancelActiveDrag()
                bridge.webView?.evaluateJavaScript("document.getElementById('content') ? 'ok' : ''") { res, err in
                    DispatchQueue.main.async {
                        let ok = (res as? String) == "ok" && err == nil
                        if !ok {
                            self.reloadCurrentChapter(start: self.chapterFraction)
                        }
                    }
                }
            }
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .menu: menuSheet
            case .tts: ttsSheet
            case .aiSummary: aiSummarySheet
            case .aiStory: aiStorySheet
            case .aiQuestion: aiQuestionSheet
            case .pronDict: PronDictView()
            }
        }
        .sheet(item: Binding(
            get: { lookupText.map { LookupBox(text: $0) } },
            set: { lookupText = $0?.text }
        )) { box in
            LookupSheetView(text: box.text)
        }
        .sheet(item: Binding(
            get: { dictionaryTerm.map { LookupBox(text: $0) } },
            set: { dictionaryTerm = $0?.text }
        )) { box in
            DictionarySheet(term: box.text)
        }
        .sheet(item: Binding(
            get: { shareSelectionText.map { LookupBox(text: $0) } },
            set: { shareSelectionText = $0?.text }
        )) { box in
            SelectionShareSheet(items: [box.text])
        }
        .modifier(SystemTranslateModifier(isPresented: $showSystemTranslate, text: translateSelectionText))
        .sheet(item: $editingHighlight) { hl in
            HighlightEditSheet(highlight: hl) { updated in
                AppDatabase.shared.upsertHighlight(updated)
                reloadCurrentChapter(start: chapterFraction)
            } onDelete: {
                AppDatabase.shared.deleteHighlight(id: hl.id)
                reloadCurrentChapter(start: chapterFraction)
            }
        }
        .fullScreenCover(item: Binding(
            get: { viewingImageURL.map { ImageBox(url: $0) } },
            set: { viewingImageURL = $0?.url }
        )) { box in
            FullImageViewer(urlString: box.url)
        }
    }

    // MARK: - Top & Bottom Bars

    private var topBar: some View {
        HStack(spacing: 4) {
            Button {
                AppSettings.shared.lastOpenBookId = nil
                cleanupReader()
                if let onClose { onClose() } else { dismiss() }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.headline)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("닫기")

            Text(book?.title ?? "")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)

            Spacer()

            Button {
                startOrShowTts()
            } label: {
                Image(systemName: ReadAloudEngine.shared.isActive ? "headphones.circle.fill" : "headphones")
                    .font(.title3)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("소리 내 읽기")

            if AiPrefs.shared.hasKey {
                Menu {
                    Button(prefs.translateEnabled && !prefs.pairView ? "✓ 번역만 보기" : "번역만 보기") {
                        prefs.translateEnabled = true
                        prefs.pairView = false
                        Task { await translateAndReload() }
                    }
                    Button(prefs.translateEnabled && prefs.pairView ? "✓ 대역 보기 (원문+번역)" : "대역 보기 (원문+번역)") {
                        prefs.translateEnabled = true
                        prefs.pairView = true
                        Task { await translateAndReload() }
                    }
                    Button(!prefs.translateEnabled ? "✓ 원문 보기" : "원문 보기") {
                        prefs.translateEnabled = false
                        translationMap = nil
                        reloadCurrentChapter(start: chapterFraction)
                    }
                    Divider()
                    Picker("번역 언어", selection: Binding(
                        get: { prefs.translateLang },
                        set: { prefs.translateLang = $0; if prefs.translateEnabled { Task { await translateAndReload() } } }
                    )) {
                        ForEach(TranslateLang.allCases) { l in
                            Text(l.label).tag(l)
                        }
                    }
                } label: {
                    Group {
                        if isTranslating {
                            ProgressView().scaleEffect(0.8)
                        } else {
                            Image(systemName: prefs.translateEnabled ? "globe.asia.australia.fill" : "globe")
                                .font(.title3)
                        }
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("AI 번역")
            }

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showBars = false
                    showAaPanel = true
                }
            } label: {
                Text("Aa")
                    .font(.headline.weight(.bold))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("글자 및 화면 설정")

            Button {
                activeSheet = .menu
            } label: {
                Image(systemName: "line.3.horizontal")
                    .font(.title3)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("메뉴")
        }
        .foregroundStyle(resolvedTheme.fgColor)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(resolvedTheme.bgColor.opacity(0.95))
        .overlay(alignment: .bottom) {
            Divider().background(resolvedTheme.ruleColor)
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 8) {
            HStack {
                Text(currentChapterTitle)
                    .font(.caption)
                    .lineLimit(1)
                Spacer()
                if prefs.mode == .page {
                    Text("\(currentPage) / \(totalPages)쪽")
                        .font(.caption.monospacedDigit())
                } else {
                    Text("\(Int((book?.progress ?? 0) * 100))%")
                        .font(.caption.monospacedDigit())
                }
            }
            .foregroundStyle(resolvedTheme.mutedColor)

            if let pkg, !pkg.spine.isEmpty {
                HStack(spacing: 12) {
                    Button {
                        if spineIndex > 0 { loadChapter(spineIndex - 1, start: 0) }
                    } label: {
                        Image(systemName: "backward.end.fill")
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("이전 장")
                    .disabled(spineIndex == 0)

                    Slider(
                        value: Binding(
                            get: { Double(spineIndex) },
                            set: { v in
                                let idx = Int(v.rounded())
                                if idx != spineIndex { loadChapter(idx, start: 0) }
                            }
                        ),
                        in: 0...Double(max(1, pkg.spine.count - 1))
                    )
                    .tint(resolvedTheme.accentColor)

                    Button {
                        if spineIndex + 1 < pkg.spine.count { loadChapter(spineIndex + 1, start: 0) }
                    } label: {
                        Image(systemName: "forward.end.fill")
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("다음 장")
                    .disabled(spineIndex + 1 >= pkg.spine.count)
                }
                .foregroundStyle(resolvedTheme.fgColor)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(resolvedTheme.bgColor.opacity(0.95))
        .overlay(alignment: .top) {
            Divider().background(resolvedTheme.ruleColor)
        }
    }

    // MARK: - Aa Settings Card

    private var aaCard: some View {
        VStack(spacing: 14) {
            Picker("", selection: $aaTab) {
                Text("화면").tag(0)
                Text("글자").tag(1)
                Text("쪽").tag(2)
            }
            .pickerStyle(.segmented)

            if aaTab == 0 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(ReaderTheme.allCases) { t in
                            Button {
                                prefs.theme = t
                                let res = (t == .auto ? (AppSettings.shared.themeMode.readerTheme ?? t.resolved(appDark: colorScheme == .dark)) : t)
                                bridge.evalAll("window.Reader && window.Reader.setTheme(\(res.jsThemeObject), \(res.dark));")
                            } label: {
                                VStack(spacing: 4) {
                                    Circle()
                                        .fill(t.bgColor)
                                        .frame(width: 34, height: 34)
                                        .overlay(
                                            Group {
                                                if prefs.theme == t {
                                                    Image(systemName: "checkmark")
                                                        .font(.caption.bold())
                                                        .foregroundStyle(t.fgColor)
                                                }
                                            }
                                        )
                                        .overlay(Circle().stroke(prefs.theme == t ? resolvedTheme.accentColor : Color.gray.opacity(0.35), lineWidth: prefs.theme == t ? 2.5 : 1))
                                    Text(t.label)
                                        .font(.caption2)
                                        .foregroundStyle(resolvedTheme.fgColor)
                                }
                            }
                        }
                    }
                }
                Toggle("읽는 동안 화면 켜짐 유지", isOn: Binding(
                    get: { AppSettings.shared.keepScreenOn },
                    set: { AppSettings.shared.keepScreenOn = $0; UIApplication.shared.isIdleTimerDisabled = $0 }
                ))
                .font(.subheadline)
                Toggle("상태바 숨기기 (전체 화면)", isOn: Binding(
                    get: { AppSettings.shared.hideStatusBar },
                    set: { AppSettings.shared.hideStatusBar = $0; applyLiveInsets() }
                ))
                .font(.subheadline)
                Toggle("상단 목차 제목 표시", isOn: Binding(
                    get: { AppSettings.shared.showHead },
                    set: {
                        AppSettings.shared.showHead = $0
                        bridge.evalAll("window.Reader && window.Reader.setHead(\($0 ? "true" : "false"));")
                        applyLiveInsets()
                    }
                ))
                .font(.subheadline)
            } else if aaTab == 1 {
                HStack {
                    Text("글꼴")
                    Spacer()
                    Picker("", selection: Binding(
                        get: { prefs.fontId },
                        set: {
                            prefs.fontId = $0
                            let opt = FontManager.shared.option(for: $0)
                            let href = FontManager.shared.cssHref(for: $0)
                            let famJS = opt.cssFamily.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
                            let hrefJS = href.map { "'\($0.replacingOccurrences(of: "'", with: "\\'"))'" } ?? "null"
                            bridge.evalAll("window.Reader && window.Reader.setFontFamily('\(famJS)', \(hrefJS));")
                        }
                    )) {
                        ForEach(FontManager.shared.all) { f in
                            Text(f.label).tag(f.id)
                        }
                    }
                    Button {
                        showFontImporter = true
                    } label: {
                        Image(systemName: "plus.circle")
                    }
                }
                HStack {
                    Text("크기 (\(prefs.fontPx)px)")
                    Spacer()
                    Stepper("", value: Binding(
                        get: { prefs.fontPx },
                        set: { prefs.fontPx = $0; bridge.evalAll("window.Reader && window.Reader.setFont(\($0));") }
                    ), in: 12...34)
                    .labelsHidden()
                }
                HStack {
                    Text("줄간격 (\(String(format: "%.1f", Float(prefs.lineHeight) / 10.0)))")
                    Spacer()
                    Stepper("", value: Binding(
                        get: { prefs.lineHeight },
                        set: { prefs.lineHeight = $0; bridge.evalAll("window.Reader && window.Reader.setLineHeight(\(String(format: "%.1f", Float($0) / 10.0)));") }
                    ), in: 13...24)
                    .labelsHidden()
                }
                Picker("굵기", selection: Binding(
                    get: { prefs.weight },
                    set: { prefs.weight = $0; bridge.evalAll("window.Reader && window.Reader.setWeight(\($0));") }
                )) {
                    Text("보통").tag(0)
                    Text("약간 굵게").tag(1)
                    Text("굵게").tag(2)
                }
                .pickerStyle(.segmented)
            } else {
                Picker("보기 방식", selection: Binding(
                    get: { prefs.mode },
                    set: {
                        prefs.mode = $0
                        bridge.pagedMode = ($0 == .page)
                        bridge.evalAll("window.Reader && window.Reader.setView('\($0 == .page ? "page" : "scroll")');")
                    }
                )) {
                    ForEach(ReaderMode.allCases, id: \.self) { m in
                        Text(m.label).tag(m)
                    }
                }
                .pickerStyle(.segmented)

                if prefs.mode == .page {
                    Picker("넘김 효과", selection: Binding(
                        get: { prefs.turnStyle },
                        set: { prefs.turnStyle = $0; bridge.turnStyle = $0; bridge.evalAll("window.Reader && window.Reader.setTurn('\($0.rawValue)');") }
                    )) {
                        ForEach(TurnStyle.allCases, id: \.self) { ts in
                            Text(ts.label).tag(ts)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                HStack {
                    Text("좌우 여백 (\(prefs.marginH))")
                    Spacer()
                    Stepper("", value: Binding(
                        get: { prefs.marginH },
                        set: { prefs.marginH = $0; applyLiveInsets() }
                    ), in: 8...56, step: 4)
                    .labelsHidden()
                }

                HStack {
                    Text("상하 여백 (\(prefs.marginV))")
                    Spacer()
                    Stepper("", value: Binding(
                        get: { prefs.marginV },
                        set: { prefs.marginV = $0; applyLiveInsets() }
                    ), in: 0...48, step: 4)
                    .labelsHidden()
                }

                Toggle("출판사 스타일 사용", isOn: Binding(
                    get: { prefs.publisherStyle },
                    set: { prefs.publisherStyle = $0; reloadCurrentChapter(start: chapterFraction) }
                ))
                .font(.subheadline)

                if prefs.mode == .page {
                    Toggle("맞쪽 (두 쪽 보기)", isOn: Binding(
                        get: { prefs.doubleSpread },
                        set: {
                            prefs.doubleSpread = $0
                            bridge.evalAll("window.Reader && window.Reader.setSpread(\($0 ? "true" : "false"));")
                            preloadAdjacentChapters(for: spineIndex)
                        }
                    ))
                    .font(.subheadline)
                }
            }
        }
        .padding(18)
        .background(resolvedTheme.bgColor.opacity(0.96))
        .foregroundStyle(resolvedTheme.fgColor)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(resolvedTheme.ruleColor.opacity(0.85), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(resolvedTheme.dark ? 0.42 : 0.16), radius: 18, y: 8)
        .padding()
        .sheet(isPresented: $showFontImporter) {
            FontDocumentPicker { urls in
                var importedCount = 0
                for u in urls {
                    if let opt = try? FontManager.shared.importFont(from: u) {
                        prefs.fontId = opt.id
                        importedCount += 1
                    }
                }
                if importedCount > 0 {
                    toastMsg = "글꼴 \(importedCount)개 추가됨"
                    reloadCurrentChapter(start: chapterFraction)
                } else {
                    toastMsg = "지원하지 않는 글꼴 파일입니다 (.ttf/.otf)"
                }
            }
        }
    }

    // MARK: - Menu Sheet (TOC, Search, Bookmarks, Highlights, AI)

    private var menuSheet: some View {
        NavigationStack {
            List {
                if let cand = nextVolumeCandidate {
                    Section("다음 권") {
                        Button {
                            activeSheet = nil
                            openNextVolume(cand)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: cand.isLocal ? "forward.end.fill" : "arrow.down.circle.fill")
                                    .foregroundStyle(Color.accentColor)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(cand.title)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                    Text(cand.isLocal ? "서재에서 바로 열기" : "\(cand.sourceBadge)에서 받아서 열기")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if isLoadingNextVolume {
                                    ProgressView().controlSize(.small)
                                }
                            }
                        }
                        .disabled(isLoadingNextVolume)
                    }
                }

                if AiPrefs.shared.hasKey {
                    Section("AI 읽기 도우미") {
                        Button {
                            activeSheet = .aiSummary
                        } label: {
                            Label("이 장 요약", systemImage: "sparkles")
                        }
                        Button {
                            activeSheet = .aiStory
                        } label: {
                            Label("여기까지 줄거리", systemImage: "text.book.closed")
                        }
                        Button {
                            activeSheet = .aiQuestion
                        } label: {
                            Label("읽은 데까지로 묻기", systemImage: "bubble.left.and.bubble.right")
                        }
                    }
                }

                Section("목차 (\(pkg?.toc.count ?? 0))") {
                    if let toc = pkg?.toc, !toc.isEmpty {
                        ForEach(toc) { item in
                            Button {
                                if let idx = pkg?.spineIndex(of: item.path), idx >= 0 {
                                    anchorId = item.fragment
                                    loadChapter(idx, start: 0)
                                    activeSheet = nil
                                }
                            } label: {
                                HStack {
                                    Text(item.title)
                                        .padding(.leading, CGFloat(item.level * 12))
                                    Spacer()
                                    if pkg?.spineIndex(of: item.path) == spineIndex {
                                        Image(systemName: "bookmark.circle.fill").foregroundStyle(Color.accentColor)
                                    }
                                }
                            }
                        }
                    } else if let spine = pkg?.spine {
                        ForEach(Array(spine.enumerated()), id: \.offset) { idx, _ in
                            Button("제 \(idx + 1)장") {
                                loadChapter(idx, start: 0)
                                activeSheet = nil
                            }
                        }
                    }
                }

                Section("본문 검색") {
                    HStack {
                        TextField("검색어 입력", text: $searchQuery)
                            .onSubmit { runBookSearch() }
                        if isSearchingBook {
                            ProgressView().scaleEffect(0.8)
                        } else {
                            Button("검색") { runBookSearch() }
                        }
                    }
                    ForEach(Array(searchResults.enumerated()), id: \.offset) { _, res in
                        Button {
                            findQuery = searchQuery
                            findNth = res.nth
                            loadChapter(res.spine, start: 0)
                            activeSheet = nil
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(res.chapterTitle).font(.caption).foregroundStyle(.secondary)
                                Text(res.snippet).font(.subheadline).lineLimit(2)
                            }
                        }
                    }
                }

                Section("책갈피 (\(AppDatabase.shared.bookmarks(for: bookId).count))") {
                    ForEach(AppDatabase.shared.bookmarks(for: bookId)) { bm in
                        Button {
                            loadChapter(bm.spineIndex, start: bm.fraction)
                            activeSheet = nil
                        } label: {
                            VStack(alignment: .leading) {
                                Text(bm.snippet.isEmpty ? "책갈피" : bm.snippet).lineLimit(2)
                                Text("\(bm.spineIndex + 1)장 · \(Int(bm.fraction * 100))%").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                Section("하이라이트 (\(AppDatabase.shared.highlights(for: bookId).count))") {
                    ForEach(AppDatabase.shared.highlights(for: bookId)) { hl in
                        Button {
                            focusHighlightId = hl.id
                            loadChapter(hl.spineIndex, start: 0)
                            activeSheet = nil
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(hl.text).lineLimit(2)
                                if let note = hl.note, !note.isEmpty {
                                    Text(note).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                Section("읽기 관리") {
                    Button(book?.isFinished == true ? "다 읽음 해제" : "다 읽음으로 표시") {
                        let next: Int64? = (book?.isFinished == true) ? nil : Int64(Date().timeIntervalSince1970 * 1000)
                        AppDatabase.shared.setFinished(bookId: bookId, finishedAt: next)
                        book = AppDatabase.shared.getBook(bookId)
                        activeSheet = nil
                    }
                }
            }
            .navigationTitle("이동 및 도구")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("닫기") { activeSheet = nil }
                }
            }
        }
    }

    // MARK: - TTS Sheet

    private var ttsSheet: some View {
        NavigationStack {
            Form {
                Section("재생 속도 및 높낮이") {
                    HStack {
                        Text("빠르기: \(String(format: "%.2fx", ReadAloudEngine.shared.rate))")
                        Slider(value: Binding(
                            get: { ReadAloudEngine.shared.rate },
                            set: { ReadAloudEngine.shared.rate = $0 }
                        ), in: 0.5...2.0, step: 0.05)
                    }
                    HStack {
                        Text("높낮이: \(String(format: "%.2f", ReadAloudEngine.shared.pitch))")
                        Slider(value: Binding(
                            get: { ReadAloudEngine.shared.pitch },
                            set: { ReadAloudEngine.shared.pitch = $0 }
                        ), in: 0.75...1.5, step: 0.05)
                    }
                    Picker("문장 사이 쉬기", selection: Binding(
                        get: { ReadAloudEngine.shared.pauseLevel },
                        set: { ReadAloudEngine.shared.pauseLevel = $0 }
                    )) {
                        Text("없음").tag(0)
                        Text("짧게").tag(1)
                        Text("보통").tag(2)
                        Text("길게").tag(3)
                    }
                    Toggle("대화 톤·호흡 살리기 (무료·로컬)", isOn: Binding(
                        get: { ReadAloudEngine.shared.dialogueProsody },
                        set: { ReadAloudEngine.shared.dialogueProsody = $0 }
                    ))
                    Toggle("소리 내 읽는 동안 스크롤 보기", isOn: Binding(
                        get: { ReadAloudEngine.shared.scrollWhileAloud },
                        set: { ReadAloudEngine.shared.scrollWhileAloud = $0 }
                    ))
                }

                Section("수면 타이머") {
                    HStack {
                        ForEach([0, 15, 30, 45, 60], id: \.self) { mins in
                            Button(mins == 0 ? "끔" : "\(mins)분") {
                                ReadAloudEngine.shared.setSleepTimer(minutes: mins)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }

                Section("Phonon 40M 한국어 AI 음성") {
                    Toggle("Phonon 40M 자연스러운 음성 사용", isOn: Binding(
                        get: { ReadAloudEngine.shared.usePhonon },
                        set: { ReadAloudEngine.shared.usePhonon = $0 }
                    ))
                    if ReadAloudEngine.shared.usePhonon {
                        Picker("지문 목소리", selection: Binding(
                            get: { ReadAloudEngine.shared.phononVoice },
                            set: { ReadAloudEngine.shared.phononVoice = $0 }
                        )) {
                            ForEach(PhononVoice.allCases) { v in
                                Text(v.displayName).tag(v.rawValue)
                            }
                        }
                        Toggle("대사(“ ”) 목소리 다르게", isOn: Binding(
                            get: { ReadAloudEngine.shared.phononSplitDialogue },
                            set: { ReadAloudEngine.shared.phononSplitDialogue = $0 }
                        ))
                        if ReadAloudEngine.shared.phononSplitDialogue {
                            Picker("대사 목소리", selection: Binding(
                                get: { ReadAloudEngine.shared.phononDialogueVoice },
                                set: { ReadAloudEngine.shared.phononDialogueVoice = $0 }
                            )) {
                                ForEach(PhononVoice.allCases) { v in
                                    Text(v.displayName).tag(v.rawValue)
                                }
                            }
                        }
                        if let st = PhononTTSEngine.shared.statusText {
                            Text(st).font(.caption).foregroundStyle(.secondary)
                        } else if PhononTTSEngine.shared.isModelCached {
                            HStack {
                                Text("모델 캐시됨 (~75MB, 오프라인 사용 가능)")
                                    .font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Button("캐시 삭제", role: .destructive) {
                                    PhononTTSEngine.shared.clearCache()
                                }
                                .font(.caption)
                            }
                        } else {
                            Text("첫 재생 시 모델(~75MB)을 한 번만 자동 다운로드합니다.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }

                Section("시스템 목소리 선택") {
                    Picker("시스템 목소리", selection: Binding(
                        get: { ReadAloudEngine.shared.selectedVoiceId },
                        set: { ReadAloudEngine.shared.selectedVoiceId = $0 }
                    )) {
                        Text("기본 한국어").tag("")
                        ForEach(ReadAloudEngine.shared.availableSystemVoices(), id: \.identifier) { v in
                            Text("\(v.name) (\(v.language))").tag(v.identifier)
                        }
                    }
                }

                Section("Azure AI 음성 (선택)") {
                    Toggle("Azure 신경망 음성 사용", isOn: Binding(
                        get: { ReadAloudEngine.shared.useAzure },
                        set: { ReadAloudEngine.shared.useAzure = $0 }
                    ))
                    SecureField("Azure Speech Key", text: Binding(
                        get: { ReadAloudEngine.shared.azureKey },
                        set: { ReadAloudEngine.shared.azureKey = $0 }
                    ))
                    TextField("리전 (예: koreacentral)", text: Binding(
                        get: { ReadAloudEngine.shared.azureRegion },
                        set: { ReadAloudEngine.shared.azureRegion = $0 }
                    ))
                    TextField("음성 이름 (예: ko-KR-SunHiNeural)", text: Binding(
                        get: { ReadAloudEngine.shared.azureVoice },
                        set: { ReadAloudEngine.shared.azureVoice = $0 }
                    ))
                }

                Section {
                    Button("발음 사전 관리") {
                        activeSheet = .pronDict
                    }
                }
            }
            .navigationTitle("소리 내 읽기 설정")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("닫기") { activeSheet = nil }
                }
            }
        }
    }

    // MARK: - AI Sheets

    private var aiSummarySheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if aiBusy {
                        ProgressView("이 장을 요약하는 중...")
                    } else if let aiError {
                        Text(aiError).foregroundStyle(.red)
                    } else if !summaryText.isEmpty {
                        Text(summaryText).textSelection(.enabled)
                    }
                }
                .padding()
            }
            .navigationTitle("이 장 요약")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("다시 요약") { Task { await generateSummary(force: true) } }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("닫기") { activeSheet = nil }
                }
            }
            .task { await generateSummary(force: false) }
        }
    }

    private var aiStorySheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if aiBusy {
                        ProgressView("여기까지 줄거리를 정리하는 중...")
                    } else if let aiError {
                        Text(aiError).foregroundStyle(.red)
                    } else if !storyText.isEmpty {
                        Text(storyText).textSelection(.enabled)
                    }
                }
                .padding()
            }
            .navigationTitle("여기까지 줄거리")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("닫기") { activeSheet = nil }
                }
            }
            .task { await generateStorySoFar() }
        }
    }

    private var aiQuestionSheet: some View {
        NavigationStack {
            VStack {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(qaTurns) { t in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Q. \(t.question)").font(.subheadline.bold())
                                Text(t.answer).font(.body).textSelection(.enabled)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                        }
                        if aiBusy { ProgressView("답변 생성 중...") }
                        if let aiError { Text(aiError).foregroundStyle(.red) }
                    }
                    .padding()
                }
                HStack {
                    TextField("읽은 데까지로 궁금한 점을 물어보세요", text: $qaInput)
                        .textFieldStyle(.roundedBorder)
                    Button("묻기") {
                        Task { await askBookQuestion() }
                    }
                    .disabled(qaInput.trimmingCharacters(in: .whitespaces).isEmpty || aiBusy)
                }
                .padding()
            }
            .navigationTitle("읽은 데까지로 묻기")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("닫기") { activeSheet = nil }
                }
            }
        }
    }

    // MARK: - Logic

    private func setupReader() {
        AppSettings.shared.lastOpenBookId = bookId
        let b = AppDatabase.shared.getBook(bookId)
        book = b
        if let b {
            Task {
                let cand = await NextVolumeService.shared.findNext(for: b)
                await MainActor.run { self.nextVolumeCandidate = cand }
            }
        }
        pkg = BookStore.shared.loadEpubPackage(bookId: bookId)
        let targetSpine = initialSpineIndex ?? b?.spineIndex ?? 0
        spineIndex = min(max(0, targetSpine), max(0, (pkg?.spine.count ?? 1) - 1))
        chapterFraction = (initialSpineIndex != nil) ? 0 : (b?.chapterFraction ?? 0)
        if let initialHighlightId {
            focusHighlightId = initialHighlightId
        }

        if AppSettings.shared.keepScreenOn {
            UIApplication.shared.isIdleTimerDisabled = true
        }

        setupBridgeCallbacks()
        loadChapter(spineIndex, start: chapterFraction)

        if AppSettings.shared.resumeAloudOnReopen,
           UserDefaults.standard.string(forKey: "aloud_resume_book_id") == bookId {
            UserDefaults.standard.removeObject(forKey: "aloud_resume_book_id")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                if !ReadAloudEngine.shared.isActive {
                    self.startOrShowTts()
                }
            }
        }

        // Reading time tracker
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        timeTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            if Date().timeIntervalSince(lastActiveTime) < 180 {
                AppDatabase.shared.addReadingSeconds(day: df.string(from: Date()), bookId: bookId, add: 5)
            }
        }

        // KoSync Pull
        if initialHighlightId == nil {
            Task {
                if let acc = KoSyncService.shared.account(), let doc = b?.kosyncDoc,
                   let remote = await KoSyncService.shared.pull(account: acc, document: doc),
                   let pct = remote.percentage,
                   KoSyncService.shared.isNewerElsewhere(remote, localLastReadAt: b?.lastReadAt, differs: abs(pct - (b?.progress ?? 0)) > 0.01) {
                    KoSyncService.shared.clearAhead(bookId: bookId)
                    jumpToOverallFraction(pct)
                    showToast("다른 기기 위치(\(Int(pct * 100))%)로 이동했습니다")
                }
                if let bo = BookOasisSyncHelper.parse(b?.opdsId),
                   let srv = ServerSettings.shared.get(bo.serverId),
                   let st = try? await BookOasisWeb.of(server: srv).getProgressState(dbType: bo.dbType, bookId: bo.bookId),
                   st.progress > 0,
                   abs(st.progress - (b?.progress ?? 0)) > 0.02 {
                    jumpToOverallFraction(st.progress)
                    showToast("북오아시스 위치(\(Int(st.progress * 100))%)로 이동했습니다")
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
                        if let onOpenNextVolume {
                            onOpenNextVolume(nextBook)
                        } else {
                            if let onClose { onClose() } else { dismiss() }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                DownloadManager.shared.signalOpenBook(nextBook.id)
                            }
                        }
                    case .bookOasisStream(let nextStream):
                        let oid = BookOasisSyncHelper.opdsId(serverId: nextStream.server.id, dbType: nextStream.dbType, bookId: nextStream.book.id)
                        if let nextBook = AppDatabase.shared.findBookBySource(opdsId: oid, sourceUrl: nil) {
                            if let onOpenNextVolume {
                                onOpenNextVolume(nextBook)
                            } else {
                                if let onClose { onClose() } else { dismiss() }
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                    DownloadManager.shared.signalOpenBook(nextBook.id)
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

    private func cleanupReader() {
        timeTimer?.invalidate()
        timeTimer = nil
        UIApplication.shared.isIdleTimerDisabled = false
        if ReadAloudEngine.shared.isPlaying {
            UserDefaults.standard.set(bookId, forKey: "aloud_resume_book_id")
        }
        saveCurrentPlace()
        if let b = AppDatabase.shared.getBook(bookId) {
            KoSyncService.shared.pushInBackground(document: b.kosyncDoc, progress: "\(spineIndex):\(chapterFraction)", percentage: b.progress)
            if let bo = BookOasisSyncHelper.parse(b.opdsId),
               let srv = ServerSettings.shared.get(bo.serverId),
               let pkg {
                let overall = pkg.overall(index: spineIndex, fraction: chapterFraction)
                let pct1000 = Int((overall * 1000).rounded())
                Task {
                    await BookOasisWeb.of(server: srv).saveProgress(
                        dbType: bo.dbType,
                        bookId: bo.bookId,
                        pageIdx: pct1000,
                        totalPages: 1000,
                        flush: true
                    )
                }
            }
        }
    }

    private func setupBridgeCallbacks() {
        bridge.onPage = { cur, tot in
            self.currentPage = cur
            self.totalPages = tot
            self.lastActiveTime = Date()
        }
        bridge.onProgress = { frac, atEnd in
            self.chapterFraction = frac
            self.lastActiveTime = Date()
            self.saveCurrentPlace(atEnd: atEnd)
        }
        bridge.onTapCenter = {
            withAnimation(.easeInOut(duration: 0.15)) {
                self.showBars.toggle()
            }
        }
        bridge.onAddHighlight = { id, text, color, anchor in
            let hl = HighlightEntity(
                id: id, bookId: bookId, spineIndex: spineIndex, text: text,
                color: color, anchor: anchor, note: nil,
                createdAt: Int64(Date().timeIntervalSince1970 * 1000)
            )
            AppDatabase.shared.upsertHighlight(hl)
            self.showToast("하이라이트 저장됨")
        }
        bridge.onTapHighlight = { id in
            if let hl = AppDatabase.shared.highlights(for: bookId).first(where: { $0.id == id }) {
                self.editingHighlight = hl
            }
        }
        bridge.onLookup = { text in
            let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { return }
            if cleaned.count <= 30, !cleaned.contains("\n") {
                if UIReferenceLibraryViewController.dictionaryHasDefinition(forTerm: cleaned) {
                    self.dictionaryTerm = cleaned
                    return
                }
                let particles = ["에서", "으로", "하고", "했다", "하는", "하며", "이다", "였다", "은", "는", "이", "가", "을", "를", "에", "로", "와", "과", "의", "도", "만", "고"]
                for p in particles where cleaned.count > p.count && cleaned.hasSuffix(p) {
                    let stem = String(cleaned.dropLast(p.count))
                    if UIReferenceLibraryViewController.dictionaryHasDefinition(forTerm: stem) {
                        self.dictionaryTerm = stem
                        return
                    }
                    let haForm = stem + "하다"
                    if UIReferenceLibraryViewController.dictionaryHasDefinition(forTerm: haForm) {
                        self.dictionaryTerm = haForm
                        return
                    }
                }
            }
            self.lookupText = cleaned
        }
        bridge.onTranslate = { text in
            if #available(iOS 17.4, *) {
                self.translateSelectionText = text
                self.showSystemTranslate = true
            } else {
                self.lookupText = text
            }
        }
        bridge.onShare = { text in
            self.shareSelectionText = text
        }
        bridge.onOpenImage = { src in
            self.viewingImageURL = src
        }
        bridge.onEdge = { dir, _ in
            guard let pkg else { return }
            let now = Date()
            guard now.timeIntervalSince(lastEdgeTime) > 0.35 else { return }
            lastEdgeTime = now
            if dir > 0 {
                if spineIndex + 1 < pkg.spine.count {
                    bridge.prepareChapterTransition(dir: dir)
                    loadChapter(spineIndex + 1, start: 0)
                } else {
                    showToast("마지막 장입니다")
                }
            } else {
                if spineIndex > 0 {
                    bridge.prepareChapterTransition(dir: dir)
                    loadChapter(spineIndex - 1, start: 1)
                }
            }
        }
        bridge.onChapterPromoted = { newSpine, newPage, newTotal in
            self.spineIndex = newSpine
            self.currentPage = newPage
            self.totalPages = newTotal
            self.chapterFraction = newPage <= 1 ? 0 : 1
            self.lastActiveTime = Date()
            self.bridge.hasPrevChapter = (newSpine > 0)
            if let pkg = self.pkg {
                self.bridge.hasNextChapter = (newSpine + 1 < pkg.spine.count)
            }
            self.saveCurrentPlace()
            self.preloadAdjacentChapters(for: newSpine)
        }
        bridge.onJump = {
            self.jumpBackStack.append((spine: self.spineIndex, fraction: self.chapterFraction))
        }
        bridge.onLink = { urlStr in
            if urlStr.hasPrefix("http://") || urlStr.hasPrefix("https://"), let u = URL(string: urlStr) {
                UIApplication.shared.open(u)
                return
            }
            if urlStr.hasPrefix("ogreader://local/books/"), let pkg = self.pkg {
                let prefix = "ogreader://local/books/\(self.bookId)/content/"
                let noFrag = urlStr.split(separator: "#", maxSplits: 1).first.map(String.init) ?? urlStr
                let frag = urlStr.split(separator: "#", maxSplits: 1).dropFirst().first.map { String($0).removingPercentEncoding ?? String($0) }
                let relPath: String
                if noFrag.hasPrefix(prefix) {
                    relPath = String(noFrag.dropFirst(prefix.count))
                } else if let u = URL(string: noFrag), let r = u.path.range(of: "/content/") {
                    relPath = String(u.path[r.upperBound...])
                } else {
                    return
                }
                let decoded = relPath.removingPercentEncoding ?? relPath
                let targetIdx = pkg.spineIndex(of: decoded)
                if targetIdx >= 0 {
                    self.jumpBackStack.append((spine: self.spineIndex, fraction: self.chapterFraction))
                    self.anchorId = frag
                    self.loadChapter(targetIdx, start: 0)
                } else {
                    self.showToast("연결된 책 내부 페이지를 찾지 못했습니다")
                }
            }
        }
        bridge.onCopy = { _ in
            self.showToast("복사되었습니다")
        }
        bridge.onWebProcessTerminated = {
            self.reloadCurrentChapter(start: self.chapterFraction)
        }
    }

    private static let preloadQueue = DispatchQueue(label: "og.reader.preload", qos: .userInitiated)

    private struct ChapterRenderInputs {
        let bookId: String
        let pkg: EpubPackage
        let paged: Bool
        let fontId: String
        let fontPx: Int
        let lineHeight: Float
        let padTop: Int
        let padBottom: Int
        let marginH: Int
        let turnRaw: String
        let fontFamily: String
        let fontCssHref: String?
        let animate: Bool
        let weight: Int
        let showHead: Bool
        let liftHeads: Bool
        let publisherStyle: Bool
        let theme: ReaderTheme
        let spread: Bool
    }

    private func currentRenderInputs(pkg: EpubPackage) -> ChapterRenderInputs {
        let fontOpt = FontManager.shared.option(for: prefs.fontId)
        return ChapterRenderInputs(
            bookId: bookId,
            pkg: pkg,
            paged: prefs.mode == .page,
            fontId: prefs.fontId,
            fontPx: prefs.fontPx,
            lineHeight: Float(prefs.lineHeight) / 10.0,
            padTop: currentPadTop,
            padBottom: currentPadBottom,
            marginH: prefs.marginH,
            turnRaw: prefs.turnStyle.rawValue,
            fontFamily: fontOpt.cssFamily,
            fontCssHref: FontManager.shared.cssHref(for: prefs.fontId),
            animate: prefs.turnStyle != .none && !AppSettings.shared.eInkMode,
            weight: prefs.weight,
            showHead: AppSettings.shared.showHead,
            liftHeads: prefs.liftHeads,
            publisherStyle: prefs.publisherStyle,
            theme: resolvedTheme,
            spread: prefs.doubleSpread
        )
    }

    private nonisolated static func renderChapterHTML(
        inputs: ChapterRenderInputs,
        index: Int,
        start: Float,
        anchor: String? = nil,
        focus: String? = nil,
        find: String? = nil,
        findNth: Int = 0,
        translationMap: [String: String]? = nil,
        pairView: Bool = false,
        trLang: String = "ko"
    ) -> (html: String, baseURL: URL?) {
        let item = inputs.pkg.spine[index]
        let doc = ChapterLoader.load(bookId: inputs.bookId, path: item.path)
        let hls = AppDatabase.shared.highlights(for: inputs.bookId, spineIndex: index).map {
            PageHighlight(id: $0.id, text: $0.text, color: $0.color, anchor: $0.anchor)
        }
        let chapterTitle = inputs.pkg.toc.first(where: { $0.path == item.path })?.title ?? "제 \(index + 1)장"
        let cfg = ReaderJSConfig(
            paged: inputs.paged,
            fontPx: inputs.fontPx,
            lineHeight: inputs.lineHeight,
            start: start,
            anchor: anchor,
            padTop: inputs.padTop,
            padBottom: inputs.padBottom,
            padLeft: inputs.marginH,
            padRight: inputs.marginH,
            turn: inputs.turnRaw,
            fontFamily: inputs.fontFamily,
            highlights: hls,
            focus: focus,
            find: find,
            findNth: findNth,
            animate: inputs.animate,
            spread: inputs.spread,
            weight: inputs.weight,
            colors: ReaderHtmlBuilder.highlightColors,
            docUrl: doc.url,
            head: inputs.showHead ? chapterTitle : "",
            headShow: inputs.showHead,
            hasPrev: index > 0,
            hasNext: index + 1 < inputs.pkg.spine.count,
            liftHeads: inputs.liftHeads,
            tr: translationMap,
            pair: pairView,
            bookLang: inputs.pkg.language,
            trLang: trLang
        )
        let html = ReaderHtmlBuilder.build(
            doc: doc,
            config: cfg,
            fontCssHref: inputs.fontCssHref,
            publisherStyle: inputs.publisherStyle,
            theme: inputs.theme
        )
        return (html, URL(string: doc.url))
    }

    private func preloadAdjacentChapters(for index: Int) {
        guard let pkg, prefs.mode == .page, prefs.turnStyle == .cover, !prefs.translateEnabled else { return }
        preloadGen += 1
        let gen = preloadGen
        let inputs = currentRenderInputs(pkg: pkg)
        let key = "\(inputs.fontId)|\(inputs.fontPx)|\(inputs.lineHeight)|\(inputs.weight)|\(inputs.marginH)|\(inputs.padTop)|\(inputs.theme.rawValue)|\(inputs.showHead)|\(inputs.spread)"
        let targets: [(dir: Int, idx: Int, start: Float)] = [
            (1, index + 1, 0),
            (-1, index - 1, 1)
        ]
        Self.preloadQueue.async {
            for t in targets {
                guard t.idx >= 0, t.idx < inputs.pkg.spine.count else { continue }
                let rendered = Self.renderChapterHTML(inputs: inputs, index: t.idx, start: t.start)
                DispatchQueue.main.async {
                    guard self.preloadGen == gen else { return }
                    self.bridge.preload(dir: t.dir, spineIndex: t.idx, html: rendered.html, baseURL: rendered.baseURL, key: key)
                }
            }
        }
    }

    private func loadChapter(_ index: Int, start: Float) {
        guard let pkg, index >= 0, index < pkg.spine.count else { return }
        bridge.cancelActiveDrag(keepPendingEdge: true)
        bridge.setActiveSpineIndex(index)
        bridge.pagedMode = (prefs.mode == .page)
        bridge.turnStyle = prefs.turnStyle
        bridge.hasPrevChapter = (index > 0)
        bridge.hasNextChapter = (index + 1 < pkg.spine.count)
        bridge.isSelectionActive = false
        bridge.isPopupOpen = false
        spineIndex = index
        chapterFraction = start

        if prefs.translateEnabled {
            translationMap = AiCacheStore.getTranslation(bookId: bookId, spineIndex: index, lang: prefs.translateLang)
            if translationMap == nil && AiPrefs.shared.hasKey {
                Task { await translateAndReload() }
            }
        } else {
            translationMap = nil
        }

        let inputs = currentRenderInputs(pkg: pkg)
        let rendered = Self.renderChapterHTML(
            inputs: inputs,
            index: index,
            start: start,
            anchor: anchorId,
            focus: focusHighlightId,
            find: findQuery,
            findNth: findNth,
            translationMap: prefs.translateEnabled ? translationMap : nil,
            pairView: prefs.pairView,
            trLang: prefs.translateLang.rawValue
        )

        anchorId = nil
        focusHighlightId = nil
        findQuery = nil

        htmlContent = rendered.html
        baseURL = rendered.baseURL
        loadToken = UUID().uuidString
        saveCurrentPlace()
        preloadAdjacentChapters(for: index)
    }

    private var currentPadTop: Int {
        let head = AppSettings.shared.showHead
        let base = head ? 80 : 62
        return base + prefs.marginV
    }

    private var currentPadBottom: Int {
        max(28, 20 + prefs.marginV)
    }

    private func applyLiveInsets() {
        bridge.evalAll("window.Reader && window.Reader.setInsets(\(currentPadTop), \(currentPadBottom), \(prefs.marginH), \(prefs.marginH));")
    }

    private func reloadCurrentChapter(start: Float) {
        loadChapter(spineIndex, start: start)
    }

    private static let saveQueue = DispatchQueue(label: "og.reader.savepos", qos: .utility)

    private func saveCurrentPlace(atEnd: Bool = false) {
        guard let pkg else { return }
        let idx = spineIndex
        let frac = chapterFraction
        let overall = pkg.overall(index: idx, fraction: frac)
        let id = bookId
        let isLast = atEnd && idx + 1 == pkg.spine.count
        Self.saveQueue.async {
            AppDatabase.shared.savePosition(bookId: id, spineIndex: idx, fraction: frac, progress: overall)
            if overall >= 0.85 && !self.didPrefetchNext {
                self.didPrefetchNext = true
                NextVolumeService.shared.prefetchIfNeeded(self.nextVolumeCandidate)
            }
            if isLast {
                AppDatabase.shared.setFinished(bookId: id, finishedAt: Int64(Date().timeIntervalSince1970 * 1000))
            }
        }
    }

    private func jumpToOverallFraction(_ pct: Float) {
        guard let pkg, !pkg.spine.isEmpty else { return }
        let targetChars = Double(pkg.totalChars) * Double(max(0, min(1, pct)))
        var acc: Double = 0
        for (i, sp) in pkg.spine.enumerated() {
            let len = Double(max(1, sp.chars))
            if acc + len >= targetChars || i == pkg.spine.count - 1 {
                let frac = Float(max(0, min(1, (targetChars - acc) / len)))
                loadChapter(i, start: frac)
                return
            }
            acc += len
        }
    }

    private var hasBookmarkHere: Bool {
        AppDatabase.shared.bookmarks(for: bookId).contains {
            $0.spineIndex == spineIndex && abs($0.fraction - chapterFraction) < 0.03
        }
    }

    private func toggleCornerBookmark() {
        if let existing = AppDatabase.shared.bookmarks(for: bookId).first(where: {
            $0.spineIndex == spineIndex && abs($0.fraction - chapterFraction) < 0.03
        }) {
            AppDatabase.shared.deleteBookmark(id: existing.id)
            showToast("책갈피 삭제됨")
        } else {
            let bm = BookmarkEntity(
                id: UUID().uuidString,
                bookId: bookId,
                spineIndex: spineIndex,
                fraction: chapterFraction,
                snippet: "\(currentChapterTitle) (\(currentPage)/\(totalPages)쪽)",
                createdAt: Int64(Date().timeIntervalSince1970 * 1000)
            )
            AppDatabase.shared.upsertBookmark(bm)
            showToast("책갈피 추가됨")
        }
    }

    private func startOrShowTts() {
        if ReadAloudEngine.shared.isActive {
            activeSheet = .tts
            return
        }
        guard let pkg, spineIndex < pkg.spine.count else { return }
        let doc = ChapterLoader.load(bookId: bookId, path: pkg.spine[spineIndex].path)
        ReadAloudEngine.shared.onHighlightSentence = { idx in
            let snippet = ReadAloudEngine.shared.sentenceText(at: idx) ?? ""
            let frac = ReadAloudEngine.shared.fraction(forSentenceIndex: idx)
            let data = try? JSONSerialization.data(withJSONObject: [snippet], options: [])
            let jsSnippet: String
            if let data, let s = String(data: data, encoding: .utf8), s.count >= 2 {
                jsSnippet = String(s.dropFirst().dropLast())
            } else {
                jsSnippet = "\"\""
            }
            let follow = ReadAloudEngine.shared.scrollWhileAloud ? "true" : "false"
            bridge.eval("window.Reader && window.Reader.followText(\(jsSnippet), \(frac), \(follow));")
        }
        ReadAloudEngine.shared.onStop = {
            bridge.eval("window.Reader && window.Reader.clearTtsHighlight();")
        }
        ReadAloudEngine.shared.onFinishChapter = {
            if spineIndex + 1 < pkg.spine.count {
                loadChapter(spineIndex + 1, start: 0)
                let nextDoc = ChapterLoader.load(bookId: bookId, path: pkg.spine[spineIndex].path)
                ReadAloudEngine.shared.start(bookTitle: book?.title ?? "", chapterTitle: currentChapterTitle, html: nextDoc.bodyHtml, startFraction: 0)
            } else {
                ReadAloudEngine.shared.stop()
            }
        }
        ReadAloudEngine.shared.start(bookTitle: book?.title ?? "", chapterTitle: currentChapterTitle, html: doc.bodyHtml, startFraction: chapterFraction)
    }

    private func runBookSearch() {
        guard let pkg else { return }
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { searchResults = []; isSearchingBook = false; return }
        let bid = bookId
        let spineCopy = pkg.spine
        let tocCopy = pkg.toc
        isSearchingBook = true
        Task.detached(priority: .userInitiated) {
            var hits: [(Int, String, String, Int)] = []
            for (i, sp) in spineCopy.enumerated() {
                let doc = ChapterLoader.load(bookId: bid, path: sp.path)
                let plain = ChapterText.extract(fromHtml: doc.bodyHtml)
                var searchStart = plain.startIndex
                var nth = 0
                while let range = plain.range(of: q, options: .caseInsensitive, range: searchStart..<plain.endIndex) {
                    let snipStart = plain.index(range.lowerBound, offsetBy: -20, limitedBy: plain.startIndex) ?? plain.startIndex
                    let snipEnd = plain.index(range.upperBound, offsetBy: 40, limitedBy: plain.endIndex) ?? plain.endIndex
                    let snip = String(plain[snipStart..<snipEnd]).replacingOccurrences(of: "\n", with: " ")
                    let chapName = tocCopy.first(where: { $0.path == sp.path })?.title ?? "제 \(i + 1)장"
                    hits.append((i, chapName, snip, nth))
                    nth += 1
                    searchStart = range.upperBound
                    if hits.count >= 100 { break }
                }
                if hits.count >= 100 { break }
            }
            await MainActor.run {
                self.searchResults = hits
                self.isSearchingBook = false
            }
        }
    }

    // MARK: - AI Tasks

    private func translateAndReload() async {
        guard let pkg, spineIndex < pkg.spine.count, let cfg = AiPrefs.shared.currentConfig() else {
            showToast("설정 › AI 연결에서 키를 먼저 등록하세요")
            return
        }
        let lang = prefs.translateLang
        if let cached = AiCacheStore.getTranslation(bookId: bookId, spineIndex: spineIndex, lang: lang) {
            translationMap = cached
            reloadCurrentChapter(start: chapterFraction)
            return
        }
        isTranslating = true
        defer { isTranslating = false }
        do {
            let doc = ChapterLoader.load(bookId: bookId, path: pkg.spine[spineIndex].path)
            let paras = ChapterTranslator.paragraphs(fromHtml: doc.bodyHtml, lang: lang)
            let result = try await ChapterTranslator.translate(paragraphs: paras, existing: [:], lang: lang, config: cfg) { done, tot in
                Task { @MainActor in self.translateProgressText = "\(done)/\(tot)" }
            }
            AiCacheStore.saveTranslation(bookId: bookId, spineIndex: spineIndex, lang: lang, map: result)
            await MainActor.run {
                self.translationMap = result
                self.reloadCurrentChapter(start: self.chapterFraction)
            }
        } catch {
            showToast(error.localizedDescription)
        }
    }

    private func generateSummary(force: Bool) async {
        guard let pkg, spineIndex < pkg.spine.count, let cfg = AiPrefs.shared.currentConfig() else {
            aiError = "설정에서 AI API 키를 먼저 등록하세요."
            return
        }
        let lang = prefs.answerLang
        if !force, let cached = AiCacheStore.getSummary(bookId: bookId, spineIndex: spineIndex, lang: lang) {
            summaryText = cached
            return
        }
        aiBusy = true; aiError = nil
        defer { aiBusy = false }
        do {
            let doc = ChapterLoader.load(bookId: bookId, path: pkg.spine[spineIndex].path)
            let text = ChapterText.extract(fromHtml: doc.bodyHtml)
            let res = try await ChapterSummarizer.summarize(text: text, lang: lang, config: cfg)
            AiCacheStore.saveSummary(bookId: bookId, spineIndex: spineIndex, lang: lang, text: res)
            summaryText = res
        } catch {
            aiError = error.localizedDescription
        }
    }

    private func generateStorySoFar() async {
        guard let pkg, spineIndex < pkg.spine.count, let cfg = AiPrefs.shared.currentConfig() else {
            aiError = "설정에서 AI API 키를 먼저 등록하세요."
            return
        }
        aiBusy = true; aiError = nil
        defer { aiBusy = false }
        do {
            let lang = prefs.answerLang
            var earlier: [String] = []
            for i in 0..<spineIndex {
                if let cached = AiCacheStore.getSummary(bookId: bookId, spineIndex: i, lang: lang) {
                    earlier.append(cached)
                } else {
                    let d = ChapterLoader.load(bookId: bookId, path: pkg.spine[i].path)
                    let t = ChapterText.extract(fromHtml: d.bodyHtml)
                    if !t.isEmpty {
                        let s = try await ChapterSummarizer.summarize(text: t, lang: lang, config: cfg)
                        AiCacheStore.saveSummary(bookId: bookId, spineIndex: i, lang: lang, text: s)
                        earlier.append(s)
                    }
                }
            }
            let curDoc = ChapterLoader.load(bookId: bookId, path: pkg.spine[spineIndex].path)
            let curHere = ChapterText.upTo(text: ChapterText.extract(fromHtml: curDoc.bodyHtml), fraction: chapterFraction)
            storyText = try await ChapterSummarizer.storySoFar(earlierSummaries: earlier, currentHere: curHere, lang: lang, config: cfg)
        } catch {
            aiError = error.localizedDescription
        }
    }

    private func askBookQuestion() async {
        guard let pkg, spineIndex < pkg.spine.count, let cfg = AiPrefs.shared.currentConfig() else {
            aiError = "설정에서 AI API 키를 먼저 등록하세요."
            return
        }
        let q = qaInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        qaInput = ""
        aiBusy = true; aiError = nil
        defer { aiBusy = false }
        do {
            let lang = prefs.answerLang
            let curDoc = ChapterLoader.load(bookId: bookId, path: pkg.spine[spineIndex].path)
            let curHere = ChapterText.upTo(text: ChapterText.extract(fromHtml: curDoc.bodyHtml), fraction: chapterFraction)
            let ans = try await ChapterSummarizer.askQuestion(story: storyText, here: curHere, history: qaTurns, question: q, lang: lang, config: cfg)
            qaTurns.append(BookQuestionTurn(question: q, answer: ans))
        } catch {
            aiError = error.localizedDescription
        }
    }

    private func showToast(_ msg: String) {
        toastMsg = msg
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if toastMsg == msg { toastMsg = nil }
        }
    }
}

// MARK: - Supporting Views

private struct LookupBox: Identifiable {
    let text: String
    var id: String { text }
}

private struct ImageBox: Identifiable {
    let url: String
    var id: String { url }
}

struct ReadAloudOverlayBar: View {
    let theme: ReaderTheme
    let onOpenSettings: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            if let st = PhononTTSEngine.shared.statusText {
                Text(st)
                    .font(.caption2)
                    .foregroundStyle(theme.fgColor)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(theme.bgColor.opacity(0.95), in: Capsule())
                    .overlay(Capsule().stroke(theme.ruleColor, lineWidth: 1))
            } else if let err = ReadAloudEngine.shared.statusError {
                Text(err)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(theme.bgColor.opacity(0.95), in: Capsule())
            }
            HStack(spacing: 14) {
                Button { ReadAloudEngine.shared.prevSentence() } label: {
                    Image(systemName: "backward.fill")
                }
                Button { ReadAloudEngine.shared.togglePlayPause() } label: {
                    Image(systemName: ReadAloudEngine.shared.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                }
                Button { ReadAloudEngine.shared.nextSentence() } label: {
                    Image(systemName: "forward.fill")
                }
                Text("\(ReadAloudEngine.shared.currentSentenceIndex + 1)/\(max(1, ReadAloudEngine.shared.totalSentences))")
                    .font(.caption.monospacedDigit())
                Button { onOpenSettings() } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                Button { ReadAloudEngine.shared.stop() } label: {
                    Image(systemName: "xmark")
                }
            }
            .foregroundStyle(theme.fgColor)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(theme.bgColor.opacity(0.95), in: Capsule())
            .overlay(Capsule().stroke(theme.ruleColor, lineWidth: 1))
            .shadow(radius: 6)
        }
    }
}

struct SystemTranslateModifier: ViewModifier {
    @Binding var isPresented: Bool
    let text: String

    @ViewBuilder
    func body(content: Content) -> some View {
        #if canImport(Translation)
        if #available(iOS 17.4, *) {
            content.translationPresentation(isPresented: $isPresented, text: text)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

struct SelectionShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct DictionarySheet: UIViewControllerRepresentable {
    let term: String

    func makeUIViewController(context: Context) -> UIReferenceLibraryViewController {
        UIReferenceLibraryViewController(term: term)
    }

    func updateUIViewController(_ uiViewController: UIReferenceLibraryViewController, context: Context) {}
}

struct LookupSheetView: View {
    let text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("선택한 글") {
                    Text(text).textSelection(.enabled)
                }
                Section("사전 · 번역 찾아보기") {
                    lookupButton("파파고 번역", url: "https://papago.naver.com/?sk=auto&tk=ko&st=\(encoded)")
                    lookupButton("구글 번역", url: "https://translate.google.com/?sl=auto&tl=ko&text=\(encoded)")
                    lookupButton("네이버 국어/영어사전", url: "https://dict.naver.com/search.dict?query=\(encoded)")
                    lookupButton("위키백과", url: "https://ko.wikipedia.org/wiki/Special:Search?search=\(encoded)")
                    Button("클립보드 복사") {
                        UIPasteboard.general.string = text
                        dismiss()
                    }
                }
            }
            .navigationTitle("찾아보기")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("닫기") { dismiss() }
                }
            }
        }
    }

    private var encoded: String {
        text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
    }

    private func lookupButton(_ title: String, url: String) -> some View {
        Button(title) {
            if let u = URL(string: url) { UIApplication.shared.open(u) }
        }
    }
}

struct HighlightEditSheet: View {
    @State var highlight: HighlightEntity
    let onSave: (HighlightEntity) -> Void
    let onDelete: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("원문") {
                    Text(highlight.text)
                }
                Section("색상") {
                    HStack(spacing: 14) {
                        ForEach(ReaderHtmlBuilder.highlightColors, id: \.self) { hex in
                            Circle()
                                .fill(Color(cssHex: hex) ?? .yellow)
                                .frame(width: 30, height: 30)
                                .overlay(Circle().stroke(highlight.color == hex ? Color.primary : .clear, lineWidth: 2))
                                .onTapGesture { highlight.color = hex }
                        }
                    }
                }
                Section("메모") {
                    TextEditor(text: Binding(
                        get: { highlight.note ?? "" },
                        set: { highlight.note = $0 }
                    ))
                    .frame(minHeight: 100)
                }
                Section {
                    Button("하이라이트 삭제", role: .destructive) {
                        onDelete()
                        dismiss()
                    }
                }
            }
            .navigationTitle("하이라이트 편집")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("취소") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("저장") {
                        onSave(highlight)
                        dismiss()
                    }
                }
            }
        }
    }
}

struct FullImageViewer: View {
    let urlString: String
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1.0

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            if let img = loadLocalImage() {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .gesture(MagnificationGesture().onChanged { scale = max(1, min(4, $0)) })
                    .onTapGesture(count: 2) { scale = scale > 1 ? 1 : 2 }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title)
                    .foregroundStyle(.white)
                    .padding()
            }
        }
    }

    private func loadLocalImage() -> UIImage? {
        guard let u = URL(string: urlString), u.scheme == "ogreader" else { return nil }
        let path = u.path
        if path.hasPrefix("/books/") {
            let rel = String(path.dropFirst("/books/".count))
            return UIImage(contentsOfFile: BookStore.shared.root.appendingPathComponent(rel).path)
        }
        return nil
    }
}

struct PronDictView: View {
    @State private var word = ""
    @State private var reading = ""

    var body: some View {
        NavigationStack {
            List {
                Section("새 발음 추가") {
                    TextField("원래 단어 (예: Ⅲ)", text: $word)
                    TextField("읽을 소리 (예: 삼)", text: $reading)
                    Button("추가") {
                        let w = word.trimmingCharacters(in: .whitespaces)
                        let r = reading.trimmingCharacters(in: .whitespaces)
                        if !w.isEmpty && !r.isEmpty {
                            AppDatabase.shared.upsertPron(PronEntity(word: w, reading: r, updatedAt: Int64(Date().timeIntervalSince1970 * 1000)))
                            word = ""; reading = ""
                        }
                    }
                }
                Section("등록된 발음") {
                    ForEach(AppDatabase.shared.pronEntries) { e in
                        HStack {
                            Text(e.word).bold()
                            Image(systemName: "arrow.right").foregroundStyle(.secondary)
                            Text(e.reading)
                        }
                    }
                    .onDelete { idx in
                        for i in idx {
                            AppDatabase.shared.deletePron(word: AppDatabase.shared.pronEntries[i].word)
                        }
                    }
                }
            }
            .navigationTitle("발음 사전")
        }
    }
}
