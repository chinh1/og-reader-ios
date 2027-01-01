import SwiftUI
import VisionKit
import WebKit

struct ServerListView: View {
    private let settings = ServerSettings.shared
    @State private var editingServer: Server?
    @State private var isNew = false

    var body: some View {
        List {
            if settings.servers.isEmpty {
                ContentUnavailableView("연결된 서버가 없습니다", systemImage: "server.rack", description: Text("OPDS, Kavita, 오디오북, WebDAV·SMB·SFTP·FTP 서버를 추가하세요."))
            }
            ForEach(settings.servers) { srv in
                NavigationLink {
                    destination(for: srv)
                } label: {
                    HStack {
                        Image(systemName: iconName(for: srv))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(srv.name).font(.headline)
                            Text(kindLabel(for: srv) + " · " + srv.url)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) { settings.delete(srv.id) } label: { Label("삭제", systemImage: "trash") }
                    Button { editingServer = srv; isNew = false } label: { Label("편집", systemImage: "pencil") }
                        .tint(.blue)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppSettings.shared.themeMode.readerTheme?.bgColor ?? Color(.systemGroupedBackground))
        .navigationTitle("서버에서 찾기")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editingServer = Server(id: "", name: "", url: "", username: "", password: "", metaUrl: "", metaDb: "general", proto: "")
                    isNew = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("서버 추가")
            }
        }
        .sheet(item: $editingServer) { srv in
            ServerEditSheet(server: srv, isNew: isNew) { saved in
                _ = settings.save(saved)
            }
        }
    }

    @ViewBuilder
    private func destination(for srv: Server) -> some View {
        if srv.is115 {
            Cloud115BrowseView(server: srv, cid: "0", title: srv.name)
        } else if srv.isRemote {
            RemoteBrowseView(server: srv)
        } else if srv.isBookOasis {
            BookOasisBrowseView(server: srv)
        } else if srv.isAudiobook {
            AudiobookCatalogScreen(server: srv)
        } else if srv.hasMeta {
            MetaCatalogView(server: srv)
        } else {
            OpdsBrowseView(server: srv, url: srv.catalogUrl, title: srv.name)
        }
    }

    private func iconName(for s: Server) -> String {
        if s.is115 { return "cloud.fill" }
        if s.isRemote { return "folder.badge.gearshape" }
        if s.isBookOasis { return "books.vertical.circle.fill" }
        if s.isAudiobook { return "headphones" }
        if s.isKavita { return "books.vertical.fill" }
        return "globe"
    }

    private func kindLabel(for s: Server) -> String {
        if s.is115 { return "115 클라우드" }
        if s.isRemote { return s.proto.uppercased() }
        if s.isBookOasis { return "북오아시스 (직접 연동)" }
        if s.isAudiobook { return "북오아시스 오디오북" }
        if s.isKavita { return "Kavita" }
        return s.metaDb == "adult" ? "OPDS (성인)" : "OPDS"
    }
}

struct ServerEditSheet: View {
    @State var server: Server
    let isNew: Bool
    let onSave: (Server) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var kind: String
    @State private var testing = false
    @State private var testResult: String?
    @State private var show115QR = false
    @State private var showCookieScanner = false

    init(server: Server, isNew: Bool, onSave: @escaping (Server) -> Void) {
        self._server = State(initialValue: server)
        self.isNew = isNew
        self.onSave = onSave
        if server.is115 || server.isRemote {
            _kind = State(initialValue: server.proto)
        } else {
            _kind = State(initialValue: server.metaDb)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("종류") {
                    Picker("서버 종류", selection: $kind) {
                        Text("북오아시스 (웹 직접 연동)").tag("bookoasis")
                        Text("일반 OPDS").tag("general")
                        Text("성인 OPDS").tag("adult")
                        Text("Kavita").tag("kavita")
                        Text("북오아시스 오디오북").tag("audiobook")
                        Text("115 클라우드").tag("115")
                        Text("WebDAV").tag("webdav")
                        Text("SMB (Windows/NAS 공유)").tag("smb")
                        Text("SFTP (SSH)").tag("sftp")
                        Text("FTPS").tag("ftps")
                        Text("FTP").tag("ftp")
                    }
                    .onChange(of: kind) { _, val in
                        if val == "115" {
                            server.proto = "115"
                            server.metaDb = "general"
                            if server.url.isEmpty { server.url = "https://115.com" }
                            if server.name.isEmpty { server.name = "115 클라우드" }
                        } else if ["webdav", "smb", "sftp", "ftp", "ftps"].contains(val) {
                            server.proto = val
                            server.metaDb = "general"
                        } else {
                            server.proto = ""
                            server.metaDb = val
                        }
                    }
                }

                Section("접속 정보") {
                    TextField("표시 이름 (예: 내 서재)", text: $server.name)
                    if kind == "115" {
                        Button {
                            show115QR = true
                        } label: {
                            Label("115 웹 로그인 (아이디 · SMS · QR)", systemImage: "safari")
                        }
                        if DataScannerViewController.isSupported {
                            Button {
                                showCookieScanner = true
                            } label: {
                                Label("카메라로 스캔 (PC 화면 쿠키 / QR)", systemImage: "camera.viewfinder")
                            }
                        }
                        TextField("쿠키 (UID=...; CID=...; SEID=...)", text: $server.password)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } else {
                        TextField(urlPlaceholder, text: $server.url)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)

                        if kind != "kavita" {
                            TextField("아이디", text: $server.username)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        SecureField(kind == "kavita" ? "Auth Key (API 키)" : "비밀번호", text: $server.password)
                    }
                }

                if kind == "general" || kind == "adult" {
                    Section("메타 API (선택: oasis-meta)") {
                        TextField("http://서버:포트 (없으면 비워 둠)", text: $server.metaUrl)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }

                Section {
                    Button {
                        Task { await testConnection() }
                    } label: {
                        HStack {
                            Text("연결 확인")
                            Spacer()
                            if testing { ProgressView() }
                        }
                    }
                    .disabled(testing || !server.isComplete)

                    if let testResult {
                        Text(testResult).font(.caption)
                    }
                }
            }
            .navigationTitle(isNew ? "서버 추가" : "서버 편집")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("취소") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("저장") {
                        onSave(server)
                        dismiss()
                    }
                    .disabled(!server.isComplete)
                }
            }
            .sheet(isPresented: $show115QR) {
                Cloud115WebLoginSheet { cookie in
                    server.password = cookie
                    testResult = "115 로그인 완료! '연결 확인' 또는 '저장'을 눌러주세요."
                }
            }
            .sheet(isPresented: $showCookieScanner) {
                CookieCameraScannerSheet { scanned in
                    server.password = scanned.trimmingCharacters(in: .whitespacesAndNewlines)
                    testResult = "스캔 완료! '연결 확인' 또는 '저장'을 눌러주세요."
                }
            }
        }
    }

    private var urlPlaceholder: String {
        switch kind {
        case "bookoasis", "audiobook": return "https://book.example.com"
        case "kavita": return "https://kavita.example.com"
        case "webdav": return "https://nas.example.com/webdav"
        case "smb": return "smb://192.168.0.10/공유폴더"
        case "sftp": return "sftp://192.168.0.10:22/home/books"
        case "ftp", "ftps": return "\(kind)://192.168.0.10:21/books"
        default: return "https://example.com/opds"
        }
    }

    private func testConnection() async {
        testing = true; testResult = nil
        defer { testing = false }
        do {
            if server.is115 {
                let items = try await Cloud115Client.shared.listFiles(cid: "0", cookie: server.password, limit: 10)
                testResult = "115 연결 성공 (루트 항목 \(items.count)개)"
            } else if server.isRemote {
                let fs = try RemoteFactory.open(server: server)
                let items = try await fs.list(path: fs.root)
                await fs.close()
                testResult = "연결 성공 (항목 \(items.count)개)"
            } else if server.isBookOasis {
                let web = BookOasisWeb.of(server: server)
                let libs = try await web.mediaLibraries()
                testResult = "북오아시스 로그인 성공 (카테고리 \(libs.count)개)"
            } else if server.isAudiobook {
                let web = BookOasisWeb.of(server: server)
                let libs = try await web.libraries()
                testResult = "로그인 성공 (라이브러리 \(libs.count)개)"
            } else if server.isKavita {
                let ver = try await KavitaApiClient(server: server).version()
                testResult = "Kavita 연결 성공 (\(ver))"
            } else {
                let feed = try await OpdsClient(server: server).fetch(url: server.catalogUrl)
                testResult = "OPDS 연결 성공 (항목 \(feed.entries.count)개)"
            }
        } catch {
            testResult = "실패: \(error.localizedDescription)"
        }
    }
}

// MARK: - OPDS Browser

struct OpdsBrowseView: View {
    let server: Server
    let url: String
    let title: String
    var rootSearchHref: String? = nil

    @State private var feed: OpdsFeed?
    @State private var entries: [OpdsEntry] = []
    @State private var searchText = ""
    @State private var searchingServer = false
    @State private var lastSearchedQuery = ""
    @State private var loading = false
    @State private var error: String?
    @State private var selectedBook: OpdsEntry?
    @State private var selecting = false
    @State private var selectedEntryIds: Set<String> = []
    @State private var showRangeSheet = false
    @State private var rangeStart = 1
    @State private var rangeEnd = 10

    private var downloadableEntries: [OpdsEntry] {
        displayedEntries.filter { $0.readable != nil }
    }

    private var activeSearchHref: String? {
        feed?.searchHref ?? rootSearchHref
    }

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var displayedEntries: [OpdsEntry] {
        let q = trimmedSearch
        if q.isEmpty || searchingServer { return entries }
        return entries.filter {
            ShelfSearch.matches($0.title, query: q) || ShelfSearch.matches($0.author, query: q)
        }
    }

    var body: some View {
        List {
            if let error {
                Text(error).foregroundStyle(.red)
            }
            if !trimmedSearch.isEmpty && (!searchingServer || trimmedSearch != lastSearchedQuery) {
                Section {
                    Button {
                        Task { await runServerSearch() }
                    } label: {
                        HStack {
                            Label("서버 전체에서 \"\(trimmedSearch)\" 검색", systemImage: "magnifyingglass")
                                .font(.headline)
                            Spacer()
                            if loading { ProgressView() }
                        }
                    }
                    .disabled(loading)
                }
            }
            if searchingServer {
                Section {
                    HStack {
                        Text("서버 검색 \"\(lastSearchedQuery)\" · \(entries.count)건")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("원래 목록") {
                            searchingServer = false
                            lastSearchedQuery = ""
                            searchText = ""
                            Task { await load(targetUrl: url, append: false) }
                        }
                        .font(.caption)
                    }
                    if entries.isEmpty && !loading && error == nil {
                        Text("\"\(lastSearchedQuery)\"에 대한 검색 결과가 없습니다.")
                            .foregroundStyle(.secondary)
                    }
                }
            } else if !trimmedSearch.isEmpty && displayedEntries.isEmpty && !loading && error == nil {
                Text("현재 폴더에 일치하는 항목이 없습니다. 위의 '서버 전체에서 검색'을 누르거나 키보드의 검색을 누르세요.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(displayedEntries) { entry in
                if let nav = entry.navHref, !entry.isBook {
                    NavigationLink {
                        OpdsBrowseView(server: server, url: nav, title: entry.title, rootSearchHref: activeSearchHref)
                    } label: {
                        Label(entry.title, systemImage: "folder")
                    }
                } else {
                    Button {
                        if selecting {
                            if selectedEntryIds.contains(entry.id) { selectedEntryIds.remove(entry.id) }
                            else { selectedEntryIds.insert(entry.id) }
                        } else {
                            selectedBook = entry
                        }
                    } label: {
                        HStack {
                            if selecting && entry.readable != nil {
                                Image(systemName: selectedEntryIds.contains(entry.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selectedEntryIds.contains(entry.id) ? Color.accentColor : Color.secondary)
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.title)
                                    .font(.headline)
                                    .lineLimit(2)
                                if let detail = opdsSubtitle(for: entry) {
                                    Text(detail)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                            Spacer()
                            if let fmt = opdsFormatLabel(for: entry) {
                                Text(fmt)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.secondary.opacity(0.12), in: Capsule())
                            }
                            if !selecting && entry.readable != nil {
                                Image(systemName: "arrow.down.circle").foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            if let next = feed?.next, searchText.isEmpty || searchingServer {
                Button("다음 페이지 불러오기") {
                    Task { await load(targetUrl: next, append: true) }
                }
            }
        }
        .navigationTitle(title)
        .searchable(text: $searchText, prompt: "카탈로그 검색 (엔터 시 서버 검색)")
        .onSubmit(of: .search) {
            Task { await runServerSearch() }
        }
        .onChange(of: searchText) { _, newVal in
            if newVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && searchingServer {
                searchingServer = false
                lastSearchedQuery = ""
                Task { await load(targetUrl: url, append: false) }
            }
        }
        .overlay { if loading { ProgressView() } }
        .safeAreaInset(edge: .bottom) {
            if let job = DownloadManager.shared.jobs.first {
                HStack(spacing: 10) {
                    if let err = job.error {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                        Text("\(job.title): \(err)").font(.caption).lineLimit(2)
                    } else if job.completedBookId != nil {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text("\(job.title) · 서재에 담았습니다").font(.caption).lineLimit(1)
                    } else {
                        ProgressView().scaleEffect(0.8)
                        Text("\(job.title) · \(job.status)").font(.caption).lineLimit(1)
                    }
                    Spacer()
                    Button("닫기") { DownloadManager.shared.removeFinishedJobs() }
                        .font(.caption)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.regularMaterial)
                .overlay(alignment: .top) { Divider() }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if selecting {
                    Button("취소") {
                        selecting = false
                        selectedEntryIds.removeAll()
                    }
                    Button("담기(\(selectedEntryIds.count))") {
                        let picked = downloadableEntries.filter { selectedEntryIds.contains($0.id) }
                        enqueueAll(picked)
                        selecting = false
                        selectedEntryIds.removeAll()
                    }
                    .disabled(selectedEntryIds.isEmpty)
                } else {
                    Menu("담기") {
                        Button("모두 담기 (\(downloadableEntries.count)권)") {
                            enqueueAll(downloadableEntries)
                        }
                        .disabled(downloadableEntries.isEmpty)

                        Button("범위 담기...") {
                            let maxCount = max(1, downloadableEntries.count)
                            rangeStart = 1
                            rangeEnd = min(10, maxCount)
                            showRangeSheet = true
                        }
                        .disabled(downloadableEntries.isEmpty)

                        Button("선택해서 담기") {
                            selectedEntryIds.removeAll()
                            selecting = true
                        }
                        .disabled(downloadableEntries.isEmpty)
                    }
                }
            }
        }
        .sheet(isPresented: $showRangeSheet) {
            NavigationStack {
                let maxCount = max(1, downloadableEntries.count)
                Form {
                    Section("범위 지정 (총 \(downloadableEntries.count)권)") {
                        Stepper("시작: \(rangeStart)번째", value: $rangeStart, in: 1...maxCount)
                            .onChange(of: rangeStart) { _, val in
                                if rangeEnd < val { rangeEnd = val }
                            }
                        Stepper("끝: \(rangeEnd)번째", value: $rangeEnd, in: rangeStart...maxCount)
                    }
                    Section("빠른 선택") {
                        HStack {
                            Button("1~5권") { rangeStart = 1; rangeEnd = min(5, maxCount) }
                            Spacer()
                            Button("1~10권") { rangeStart = 1; rangeEnd = min(10, maxCount) }
                            Spacer()
                            Button("전체") { rangeStart = 1; rangeEnd = maxCount }
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .navigationTitle("범위 담기")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { Button("취소") { showRangeSheet = false } }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("담기 (\(max(0, rangeEnd - rangeStart + 1))권)") {
                            let lo = max(0, rangeStart - 1)
                            let hi = min(downloadableEntries.count, rangeEnd)
                            if lo < hi {
                                enqueueAll(Array(downloadableEntries[lo..<hi]))
                            }
                            showRangeSheet = false
                        }
                    }
                }
            }
            .presentationDetents([.medium])
        }
        .task { await load(targetUrl: url, append: false) }
        .confirmationDialog(selectedBook?.title ?? "", isPresented: Binding(get: { selectedBook != nil }, set: { if !$0 { selectedBook = nil } })) {
            if let e = selectedBook, let acq = e.readable {
                let ori = BookOrigin(type: "opds", serverId: server.id, url: url, title: title)
                Button("바로 읽기 (임시)") {
                    DownloadManager.shared.enqueueBook(url: acq.href, title: e.title, author: e.author, opdsId: e.id, coverUrl: e.thumb, server: server, pinned: false, openWhenDone: true, origin: ori)
                }
                Button("서재에 담기") {
                    DownloadManager.shared.enqueueBook(url: acq.href, title: e.title, author: e.author, opdsId: e.id, coverUrl: e.thumb, server: server, pinned: true, origin: ori)
                }
            }
            Button("취소", role: .cancel) {}
        } message: {
            if let e = selectedBook, let detail = opdsSubtitle(for: e) {
                Text(detail)
            }
        }
    }

    private func opdsSubtitle(for entry: OpdsEntry) -> String? {
        var parts: [String] = []
        let titleNorm = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let author = entry.author?.trimmingCharacters(in: .whitespacesAndNewlines),
           !author.isEmpty, author != titleNorm {
            parts.append(author)
        }
        if let rawSummary = entry.summary {
            let cleaned = cleanOpdsText(rawSummary)
            if !cleaned.isEmpty && cleaned != titleNorm && !parts.contains(cleaned) {
                parts.append(cleaned)
            }
        }
        if parts.isEmpty, let href = entry.readable?.href {
            if let hint = meaningfulFilenameHint(from: href, title: titleNorm) {
                parts.append(hint)
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func opdsFormatLabel(for entry: OpdsEntry) -> String? {
        guard let acq = entry.readable else { return nil }
        let t = acq.type.lowercased()
        if t.contains("epub") { return "EPUB" }
        if t.contains("cbz") || t.contains("comicbook+zip") { return "CBZ" }
        if t.contains("cbr") || t.contains("comicbook-rar") { return "CBR" }
        if t.contains("pdf") { return "PDF" }
        if t.contains("zip") { return "ZIP" }
        if t.contains("text/plain") { return "TXT" }
        let path = acq.href.split(separator: "?").first.map(String.init) ?? ""
        let ext = (path as NSString).pathExtension.uppercased()
        return ["EPUB", "CBZ", "CBR", "PDF", "ZIP", "RAR", "TXT"].contains(ext) ? ext : nil
    }

    private func cleanOpdsText(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: "<br\\s*/?>", with: " ", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "&amp;", with: "&")
        s = s.replacingOccurrences(of: "&lt;", with: "<")
        s = s.replacingOccurrences(of: "&gt;", with: ">")
        s = s.replacingOccurrences(of: "&quot;", with: "\"")
        s = s.replacingOccurrences(of: "&#39;", with: "'")
        s = s.replacingOccurrences(of: "&nbsp;", with: " ")
        s = s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func meaningfulFilenameHint(from href: String, title: String) -> String? {
        guard let u = URL(string: href) else { return nil }
        let comps = u.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        guard let last = comps.last else { return nil }
        let decoded = (last.removingPercentEncoding ?? last).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !decoded.isEmpty else { return nil }
        let stem = (decoded as NSString).deletingPathExtension
        let lower = stem.lowercased()
        let genericNames: Set<String> = ["download", "stream", "file", "book", "open", "get", "read", "content"]
        if genericNames.contains(lower) || stem.allSatisfy({ $0.isNumber }) || stem == title {
            return nil
        }
        return decoded
    }

    private func enqueueAll(_ list: [OpdsEntry]) {
        for e in list {
            if let acq = e.readable {
                DownloadManager.shared.enqueueBook(
                    url: acq.href, title: e.title, author: e.author,
                    opdsId: e.id, coverUrl: e.thumb, server: server, pinned: true,
                    origin: BookOrigin(type: "opds", serverId: server.id, url: url, title: title)
                )
            }
        }
    }

    private func load(targetUrl: String, append: Bool) async {
        loading = true; error = nil
        defer { loading = false }
        do {
            let res = try await OpdsClient(server: server).fetch(url: targetUrl)
            feed = res
            if append { entries.append(contentsOf: res.entries) } else { entries = res.entries }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func runServerSearch() async {
        let q = trimmedSearch
        guard !q.isEmpty else { return }
        loading = true; error = nil
        defer { loading = false }
        do {
            let client = OpdsClient(server: server)
            var href = activeSearchHref
            var baseFeedUrl = feed?.url ?? url
            if href == nil {
                let rootFeed = try await client.fetch(url: server.catalogUrl)
                href = rootFeed.searchHref
                baseFeedUrl = rootFeed.url
            }
            guard let resolvedSearchHref = href else {
                self.error = "이 OPDS 카탈로그에서 검색 주소(rel=\"search\")를 찾지 못했습니다."
                return
            }
            let dummyFeed = OpdsFeed(url: baseFeedUrl, title: title, entries: [], next: nil, searchHref: resolvedSearchHref, totalResults: nil)
            guard let su = try await client.searchURL(feed: dummyFeed, query: q) else {
                self.error = "검색 템플릿을 해석하지 못했습니다."
                return
            }
            let res = try await client.fetch(url: su)
            searchingServer = true
            lastSearchedQuery = q
            feed = res
            entries = res.entries
        } catch {
            self.error = "검색 실패: \(error.localizedDescription)"
        }
    }
}

// MARK: - Meta / Kavita Catalog

struct MetaCatalogView: View {
    let server: Server
    @State private var libraries: [MetaLibrary] = []
    @State private var selectedLibId: String?
    @State private var seriesList: [MetaSeries] = []
    @State private var query = ""
    @State private var sort = "mtime_desc"
    @State private var page = 1
    @State private var hasMore = false
    @State private var loading = false
    @State private var error: String?

    private var source: CatalogSource {
        server.isKavita ? KavitaApiClient(server: server) : MetaApiClient(server: server)
    }

    var body: some View {
        List {
            if !libraries.isEmpty {
                Picker("카테고리", selection: $selectedLibId) {
                    Text("전체").tag(String?.none)
                    ForEach(libraries) { lib in
                        Text(lib.name).tag(String?.some("\(lib.id)"))
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.red) }

            if seriesList.isEmpty && !loading && error == nil {
                Text(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "항목이 없습니다." : "\"\(query)\" 검색 결과가 없습니다.")
                    .foregroundStyle(.secondary)
            }

            ForEach(seriesList) { s in
                NavigationLink {
                    MetaSeriesDetailView(server: server, series: s)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(s.seriesName).font(.headline)
                        if s.bookCount > 0 {
                            Text("\(s.bookCount)권").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if hasMore {
                Button("더 보기") { Task { await load(reset: false) } }
            }
        }
        .navigationTitle(server.name)
        .searchable(text: $query, prompt: "시리즈 검색")
        .onSubmit(of: .search) { Task { await load(reset: true) } }
        .onChange(of: selectedLibId) { _, _ in Task { await load(reset: true) } }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                NavigationLink {
                    OpdsBrowseView(server: server, url: server.catalogUrl, title: "OPDS 폴더")
                } label: {
                    Image(systemName: "folder")
                }
                Menu {
                    Button("최근 업데이트순") { sort = "mtime_desc"; Task { await load(reset: true) } }
                    Button("이름순") { sort = "name_asc"; Task { await load(reset: true) } }
                    Button("추가순") { sort = "added_desc"; Task { await load(reset: true) } }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
            }
        }
        .task {
            libraries = (try? await source.libraries()) ?? []
            await load(reset: true)
        }
    }

    private func load(reset: Bool) async {
        if reset { page = 1 }
        loading = true; error = nil
        defer { loading = false }
        do {
            let p = try await source.series(libraryId: selectedLibId, query: query.isEmpty ? nil : query, sort: sort, page: page, format: nil)
            if reset { seriesList = p.items } else { seriesList.append(contentsOf: p.items) }
            hasMore = p.hasMore
            page += 1
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct MetaSeriesDetailView: View {
    let server: Server
    let series: MetaSeries
    @State private var books: [MetaBook] = []
    @State private var loading = false
    @State private var error: String?

    private var source: CatalogSource {
        server.isKavita ? KavitaApiClient(server: server) : MetaApiClient(server: server)
    }

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red) }
            if let summary = books.first?.summary, !summary.isEmpty {
                Section("줄거리") {
                    Text(summary).font(.subheadline)
                }
            }
            Section("권 / 회차 (\(books.count))") {
                ForEach(books) { b in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(b.name).font(.subheadline.weight(.medium))
                            Text((b.fileFormat ?? "").uppercased()).font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("읽기") {
                            if let url = source.downloadURL(for: b) {
                                DownloadManager.shared.enqueueBook(
                                    url: url, title: b.name, author: b.author,
                                    fileNameHint: b.fileName, opdsId: "meta:\(server.id):\(b.id)",
                                    coverUrl: source.coverURL(for: b.coverUrl),
                                    server: server, pinned: false, openWhenDone: true,
                                    origin: BookOrigin(type: "meta", serverId: server.id, title: series.seriesName, libraryId: "\(series.libraryId)", seriesId: series.seriesId)
                                )
                            }
                        }
                        .buttonStyle(.bordered)
                        Button("담기") {
                            if let url = source.downloadURL(for: b) {
                                DownloadManager.shared.enqueueBook(
                                    url: url, title: b.name, author: b.author,
                                    fileNameHint: b.fileName, opdsId: "meta:\(server.id):\(b.id)",
                                    coverUrl: source.coverURL(for: b.coverUrl),
                                    server: server, pinned: true,
                                    origin: BookOrigin(type: "meta", serverId: server.id, title: series.seriesName, libraryId: "\(series.libraryId)", seriesId: series.seriesId)
                                )
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .navigationTitle(series.seriesName)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("모두 담기") {
                    for b in books {
                        if let url = source.downloadURL(for: b) {
                            DownloadManager.shared.enqueueBook(
                                url: url, title: b.name, author: b.author,
                                fileNameHint: b.fileName, opdsId: "meta:\(server.id):\(b.id)",
                                coverUrl: source.coverURL(for: b.coverUrl),
                                server: server, pinned: true,
                                origin: BookOrigin(type: "meta", serverId: server.id, title: series.seriesName, libraryId: "\(series.libraryId)", seriesId: series.seriesId)
                            )
                        }
                    }
                }
            }
        }
        .overlay { if loading && books.isEmpty { ProgressView() } }
        .task {
            loading = true; error = nil
            defer { loading = false }
            do {
                books = try await source.seriesBooks(libraryId: "\(series.libraryId)", series: series.seriesName, seriesId: series.seriesId, format: nil)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

// MARK: - Remote File Server Browser (WebDAV / SMB / SFTP / FTP)

struct RemoteBrowseView: View {
    let server: Server
    var path: String?

    @State private var currentPath = "/"
    @State private var files: [RemoteFile] = []
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red) }
            ForEach(files) { f in
                if f.isDir {
                    NavigationLink {
                        RemoteBrowseView(server: server, path: f.path)
                    } label: {
                        Label(f.name, systemImage: "folder.fill")
                    }
                } else if f.isBook {
                    HStack {
                        Label(f.name, systemImage: "book")
                        Spacer()
                        Button("읽기") {
                            enqueue(f, pinned: false, open: true)
                        }
                        .buttonStyle(.bordered)
                        Button("담기") {
                            enqueue(f, pinned: true, open: false)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    Label(f.name, systemImage: "doc").foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(path == nil ? server.name : (currentPath as NSString).lastPathComponent)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("폴더 작업") {
                    Button("이 폴더 책 모두 담기") {
                        for f in files where f.isBook {
                            enqueue(f, pinned: true, open: false)
                        }
                    }
                    Button("등록만 (열 때 받기)") {
                        Task {
                            for f in files where f.isBook {
                                let ext = (f.name as NSString).pathExtension.lowercased()
                                let fmt = (ext == "cbz" || ext == "zip") ? BookFormat.cbz : (ext == "pdf" ? BookFormat.pdf : (ext == "txt" ? BookFormat.txt : BookFormat.epub))
                                await DownloadManager.shared.registerOnly(
                                    url: RemoteFactory.remoteURL(serverId: server.id, path: f.path),
                                    title: (f.name as NSString).deletingPathExtension,
                                    format: fmt,
                                    server: server
                                )
                            }
                        }
                    }
                }
            }
        }
        .overlay { if loading && files.isEmpty { ProgressView() } }
        .task { await load() }
    }

    private func enqueue(_ f: RemoteFile, pinned: Bool, open: Bool) {
        let u = RemoteFactory.remoteURL(serverId: server.id, path: f.path)
        let folder = (f.path as NSString).deletingLastPathComponent
        DownloadManager.shared.enqueueBook(
            url: u,
            title: (f.name as NSString).deletingPathExtension,
            fileNameHint: f.name,
            server: server,
            pinned: pinned,
            openWhenDone: open,
            origin: BookOrigin(type: "remote", serverId: server.id, url: u, title: (folder as NSString).lastPathComponent, folderPath: folder)
        )
    }

    private func load() async {
        loading = true; error = nil
        defer { loading = false }
        do {
            let fs = try RemoteFactory.open(server: server)
            let target = path ?? fs.root
            currentPath = target
            let list = try await fs.list(path: target)
            await fs.close()
            files = list.sorted { a, b in
                if a.isDir != b.isDir { return a.isDir }
                return ShelfSearch.naturalCompare(a.name, b.name) == .orderedAscending
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - 115 Cloud Web Login & Browser

struct Cloud115WebLoginSheet: View {
    let onSuccess: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var statusText = "115.com에 로그인하면 자동으로 쿠키를 가져옵니다."

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity)
                    .background(Color(.secondarySystemBackground))

                Cloud115LoginWebView { cookie in
                    onSuccess(cookie)
                    dismiss()
                }
            }
            .navigationTitle("115 로그인")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("닫기") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("쿠키 확인") {
                        Task {
                            let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
                            let target = cookies.filter { $0.domain.contains("115.com") && ["UID", "CID", "SEID", "KID"].contains($0.name) }
                            let names = Set(target.map(\.name))
                            if names.contains("UID") && names.contains("CID") && names.contains("SEID") {
                                let str = target.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                                onSuccess(str)
                                dismiss()
                            } else {
                                statusText = "아직 로그인 쿠키(UID/CID/SEID)가 없습니다. 로그인 완료 후 다시 눌러주세요."
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct Cloud115LoginWebView: UIViewRepresentable {
    let onCookiesFound: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onCookiesFound: onCookiesFound)
    }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
        wv.navigationDelegate = context.coordinator
        if let url = URL(string: "https://115.com/?mode=login") {
            wv.load(URLRequest(url: url))
        }
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onCookiesFound: (String) -> Void
        private var delivered = false

        init(onCookiesFound: @escaping (String) -> Void) {
            self.onCookiesFound = onCookiesFound
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            checkCookies(webView: webView)
        }

        private func checkCookies(webView: WKWebView) {
            guard !delivered else { return }
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self, !self.delivered else { return }
                let target = cookies.filter { $0.domain.contains("115.com") && ["UID", "CID", "SEID", "KID"].contains($0.name) }
                let names = Set(target.map(\.name))
                if names.contains("UID") && names.contains("CID") && names.contains("SEID") {
                    self.delivered = true
                    let str = target.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                    DispatchQueue.main.async {
                        self.onCookiesFound(str)
                    }
                }
            }
        }
    }
}

struct Cloud115BrowseView: View {
    let server: Server
    let cid: String
    let title: String

    @State private var items: [Cloud115Item] = []
    @State private var loading = false
    @State private var error: String?
    @State private var query = ""
    @State private var selectMode = false
    @State private var selectedIds: Set<String> = []
    @State private var statusBanner: String?
    @State private var downloadingIds: Set<String> = []
    @State private var favorites: [Cloud115Favorite] = []
    @State private var isCurrentFav = false

    var body: some View {
        List {
            if cid == "0" && query.isEmpty && !favorites.isEmpty {
                Section("즐겨찾기 폴더") {
                    ForEach(favorites) { fav in
                        NavigationLink {
                            Cloud115BrowseView(server: server, cid: fav.cid, title: fav.name)
                        } label: {
                            Label(fav.name, systemImage: "star.fill")
                                .foregroundStyle(.primary)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                Cloud115Client.shared.removeFavorite(serverId: server.id, cid: fav.cid)
                                refreshFavorites()
                            } label: {
                                Label("해제", systemImage: "star.slash")
                            }
                        }
                    }
                }
            }

            if let error {
                Text(error).foregroundStyle(.red)
            }
            if items.isEmpty && !loading && error == nil {
                ContentUnavailableView("파일이 없습니다", systemImage: "cloud")
            }
            ForEach(items) { item in
                if item.isFolder {
                    let fav = Cloud115Client.shared.isFavorite(serverId: server.id, cid: item.cid)
                    NavigationLink {
                        Cloud115BrowseView(server: server, cid: item.cid, title: item.name)
                    } label: {
                        HStack {
                            Label(item.name, systemImage: "folder.fill")
                                .foregroundStyle(.primary)
                            if fav {
                                Spacer()
                                Image(systemName: "star.fill")
                                    .font(.caption)
                                    .foregroundStyle(.yellow)
                            }
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button {
                            Cloud115Client.shared.toggleFavorite(serverId: server.id, cid: item.cid, name: item.name)
                            refreshFavorites()
                        } label: {
                            Label(fav ? "즐겨찾기 해제" : "즐겨찾기", systemImage: fav ? "star.slash" : "star")
                        }
                        .tint(.orange)
                    }
                } else {
                    Button {
                        if selectMode {
                            if selectedIds.contains(item.id) { selectedIds.remove(item.id) }
                            else { selectedIds.insert(item.id) }
                        } else {
                            Task { await downloadOne(item) }
                        }
                    } label: {
                        HStack(spacing: 10) {
                            if selectMode {
                                Image(systemName: selectedIds.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selectedIds.contains(item.id) ? Color.accentColor : Color.secondary)
                            } else {
                                Image(systemName: iconFor(item.name))
                                    .foregroundStyle(Color.accentColor)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name).lineLimit(2).foregroundStyle(.primary)
                                if item.size > 0 {
                                    Text(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if downloadingIds.contains(item.id) {
                                ProgressView()
                            } else if !selectMode {
                                Image(systemName: "arrow.down.circle")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(downloadingIds.contains(item.id))
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppSettings.shared.themeMode.readerTheme?.bgColor ?? Color(.systemGroupedBackground))
        .navigationTitle(title)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "115 파일 검색")
        .onSubmit(of: .search) {
            Task { await runSearch() }
        }
        .onChange(of: query) { _, val in
            if val.isEmpty { Task { await load() } }
        }
        .overlay { if loading && items.isEmpty { ProgressView() } }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if cid != "0" {
                    Button {
                        Cloud115Client.shared.toggleFavorite(serverId: server.id, cid: cid, name: title)
                        refreshFavorites()
                    } label: {
                        Image(systemName: isCurrentFav ? "star.fill" : "star")
                            .foregroundStyle(isCurrentFav ? .yellow : .primary)
                    }
                    .accessibilityLabel(isCurrentFav ? "즐겨찾기 해제" : "즐겨찾기 추가")
                }
                if selectMode && !selectedIds.isEmpty {
                    Button("받기 (\(selectedIds.count))") {
                        Task { await downloadSelected() }
                    }
                }
                Button(selectMode ? "완료" : "선택") {
                    selectMode.toggle()
                    if !selectMode { selectedIds.removeAll() }
                }
            }
        }
        .alert("115 클라우드", isPresented: Binding(get: { statusBanner != nil }, set: { if !$0 { statusBanner = nil } })) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(statusBanner ?? "")
        }
        .onAppear {
            refreshFavorites()
        }
        .task {
            refreshFavorites()
            if items.isEmpty { await load() }
        }
        .refreshable {
            refreshFavorites()
            await load()
        }
    }

    private func refreshFavorites() {
        favorites = Cloud115Client.shared.favorites(for: server.id)
        isCurrentFav = Cloud115Client.shared.isFavorite(serverId: server.id, cid: cid)
    }

    private func iconFor(_ name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "epub", "txt": return "book"
        case "pdf": return "doc.richtext"
        case "cbz", "cbr", "zip": return "photo.on.rectangle"
        case "mp3", "m4b", "m4a", "flac": return "headphones"
        case "ttf", "otf", "woff", "woff2": return "textformat"
        default: return "doc"
        }
    }

    private func load() async {
        loading = true; error = nil
        defer { loading = false }
        do {
            let list = try await Cloud115Client.shared.listFiles(cid: cid, cookie: server.password)
            items = list.sorted { a, b in
                if a.isFolder != b.isFolder { return a.isFolder }
                return ShelfSearch.naturalCompare(a.name, b.name) == .orderedAscending
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func runSearch() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { await load(); return }
        loading = true; error = nil
        defer { loading = false }
        do {
            items = try await Cloud115Client.shared.searchFiles(query: q, cid: cid, cookie: server.password)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func downloadOne(_ item: Cloud115Item) async {
        downloadingIds.insert(item.id)
        defer { downloadingIds.remove(item.id) }
        do {
            statusBanner = try await Cloud115Client.shared.downloadAndImport(item: item, cookie: server.password, serverId: server.id, cid: cid, folderName: title)
        } catch {
            statusBanner = "실패: \(error.localizedDescription)"
        }
    }

    private func downloadSelected() async {
        let targets = items.filter { selectedIds.contains($0.id) && !$0.isFolder }
        var ok = 0
        var fail = 0
        for item in targets {
            downloadingIds.insert(item.id)
            do {
                _ = try await Cloud115Client.shared.downloadAndImport(item: item, cookie: server.password, serverId: server.id, cid: cid, folderName: title)
                ok += 1
            } catch {
                fail += 1
            }
            downloadingIds.remove(item.id)
        }
        selectMode = false
        selectedIds.removeAll()
        statusBanner = fail == 0 ? "\(ok)개 가져오기 완료" : "\(ok)개 완료, \(fail)개 실패"
    }
}

struct CookieCameraScannerSheet: View {
    let onScan: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                CookieDataScannerView { value in
                    onScan(value)
                    dismiss()
                }
                .ignoresSafeArea()

                Text("PC 화면의 쿠키 텍스트 또는 QR 코드를 비춘 뒤 화면에서 탭하세요.")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(.black.opacity(0.72), in: Capsule())
                    .padding(.bottom, 28)
            }
            .navigationTitle("쿠키 / QR 스캔")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("닫기") { dismiss() }
                }
            }
        }
    }
}

private struct CookieDataScannerView: UIViewControllerRepresentable {
    let onScan: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onScan: onScan)
    }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(
            recognizedDataTypes: [.text(), .barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isHighlightingEnabled: true
        )
        vc.delegate = context.coordinator
        try? vc.startScanning()
        return vc
    }

    func updateUIViewController(_ uiViewController: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ uiViewController: DataScannerViewController, coordinator: Coordinator) {
        uiViewController.stopScanning()
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onScan: (String) -> Void
        init(onScan: @escaping (String) -> Void) { self.onScan = onScan }

        func dataScanner(_ dataScanner: DataScannerViewController, didTapOn item: RecognizedItem) {
            switch item {
            case .text(let t):
                onScan(t.transcript)
            case .barcode(let b):
                if let payload = b.payloadStringValue {
                    onScan(payload)
                }
            @unknown default:
                break
            }
        }
    }
}
